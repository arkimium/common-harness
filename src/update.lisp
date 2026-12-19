(in-package #:common-harness)

;;;; Self-update support for github.com/arkimium/common-harness.
;;;; /update checks the latest GitHub release and either replaces the running
;;;; executable with the platform archive or refreshes a source checkout.

(defparameter +github-owner+ "arkimium")
(defparameter +github-repo+ "common-harness")
(defparameter +github-api-base+ "https://api.github.com")

(defvar *source-root* nil
  "Set by run.lisp when running directly from a source checkout.")
(defvar *release-fetcher* nil
  "Optional test hook returning a release plist instead of calling GitHub.")
(defvar *update-applier* nil
  "Optional test hook overriding the apply step of /update.")
(defvar *staged-update* nil
  "A downloaded update awaiting /update: plist with :release :archive :asset.")
(defvar *update-progress-callback* nil
  "Optional callback invoked during manual downloads with (bytes total).")
(defvar *update-events* nil
  "Queue of background update events consumed by the UI thread.")
(defvar *update-processing-p* nil)
(defvar *update-notified-versions* nil)
#+sb-thread
(defvar *update-events-lock*
  (sb-thread:make-mutex :name "common-harness-update-events"))

(defun github-api-base ()
  (let ((override (uiop:getenv "COMMON_HARNESS_UPDATE_API_BASE")))
    (if (and override (not (string-empty-p override)))
        (string-right-trim "/" override)
        +github-api-base+)))

(defun version-detail (version)
  "Split VERSION into numeric core components and a lowercase suffix."
  (let* ((clean (string-left-trim "vV" (trim-string (or version ""))))
         (dash (position #\- clean))
         (core (if dash (subseq clean 0 dash) clean))
         (suffix (if dash (string-downcase (subseq clean (1+ dash))) ""))
         (parts (mapcar (lambda (part)
                          (or (ignore-errors (parse-integer part)) 0))
                        (split-string core #\.))))
    (list parts suffix)))

(defun version-components (version)
  (first (version-detail version)))

(defun version-suffix-rank-and-number (suffix)
  "Return a rank and number for a version suffix.
Prerelease suffixes sort below the final release; patch releases sort above
it so legacy 0.0.2-patchN releases remain newer than 0.0.2."
  (let* ((name (string-downcase (trim-string (or suffix ""))))
         (end (loop for index below (length name)
                    for character = (char name index)
                    while (alpha-char-p character)
                    finally (return index)))
         (prefix (subseq name 0 end))
         (digits (remove-if-not #'digit-char-p (subseq name end)))
         (number (or (ignore-errors (parse-integer digits)) 0)))
    (cond
      ((string= prefix "") (values 5 0))
      ((member prefix '("dev" "snapshot" "nightly") :test #'string=)
       (values 0 number))
      ((member prefix '("alpha" "a") :test #'string=)
       (values 1 number))
      ((member prefix '("beta" "b") :test #'string=)
       (values 2 number))
      ((member prefix '("pre" "preview") :test #'string=)
       (values 3 number))
      ((member prefix '("rc" "candidate") :test #'string=)
       (values 4 number))
      ((string= prefix "patch") (values 6 number))
      (t (values 4 0)))))

(defun compare-versions (left right)
  (let* ((left-detail (version-detail left))
         (right-detail (version-detail right))
         (left-parts (first left-detail))
         (right-parts (first right-detail))
         (count (max (length left-parts) (length right-parts))))
    (loop for index below count
          for a = (or (nth index left-parts) 0)
          for b = (or (nth index right-parts) 0)
          do (cond
               ((< a b) (return-from compare-versions -1))
               ((> a b) (return-from compare-versions 1))))
    (multiple-value-bind (left-rank left-number)
        (version-suffix-rank-and-number (second left-detail))
      (multiple-value-bind (right-rank right-number)
          (version-suffix-rank-and-number (second right-detail))
        (cond
          ((< left-rank right-rank) -1)
          ((> left-rank right-rank) 1)
          ((< left-number right-number) -1)
          ((> left-number right-number) 1)
          (t 0))))))

(defun release-version-from-tag (tag)
  (string-left-trim "vV" (trim-string (or tag ""))))

(defun github-auth-headers ()
  (let ((token (getenv-any '("GITHUB_TOKEN" "GH_TOKEN"))))
    (append
     (list (cons "Accept" "application/vnd.github+json")
           (cons "User-Agent" *user-agent*)
           (cons "X-GitHub-Api-Version" "2022-11-28"))
     (when token
       (list (cons "Authorization" (concat "Bearer " token)))))))

(defun fetch-latest-release ()
  "Fetch the latest release from the upstream GitHub repository."
  (let* ((url (format nil "~A/repos/~A/~A/releases/latest"
                      (github-api-base) +github-owner+ +github-repo+))
         (value (http-get-json url (github-auth-headers) :idle-timeout 10)))
    (unless (hash-table-p value)
      (error 'common-harness-error
             :message "GitHub release response was not an object."))
    (let* ((tag (let ((value (jget value "tag_name")))
                  (if (stringp value) value "")))
           (version (release-version-from-tag tag))
           (assets-value (jget value "assets"))
           (assets
             (if (vectorp assets-value)
                 (loop for asset across assets-value
                       when (hash-table-p asset)
                         collect (list :name (or (let ((v (jget asset "name")))
                                                   (and (stringp v) v))
                                                 "")
                                       :url (or (let ((v (jget asset "browser_download_url")))
                                                  (and (stringp v) v))
                                                "")
                                       :size (let ((v (jget asset "size")))
                                               (and (integerp v) v))))
                 '())))
      (list :version version
            :tag tag
            :name (or (let ((v (jget value "name")))
                        (and (stringp v) v))
                      tag)
            :html-url (or (let ((v (jget value "html_url")))
                            (and (stringp v) v))
                          (format nil "https://github.com/~A/~A/releases"
                                  +github-owner+ +github-repo+))
            :tarball-url (let ((v (jget value "tarball_url")))
                           (and (stringp v) v))
            :zipball-url (let ((v (jget value "zipball_url")))
                           (and (stringp v) v))
            :assets assets))))

(defun latest-release ()
  (if *release-fetcher*
      (funcall *release-fetcher*)
      (fetch-latest-release)))

(defun release-asset-for-platform (release)
  (let ((platform (platform-tag)))
    (loop for asset in (getf release :assets)
          for name = (getf asset :name)
            when (and (or (string-prefix-p "common-harness-" name)
                          (string-prefix-p "cm-" name))
                    (search platform name)
                    (or (string-suffix-p ".tar.gz" name)
                        (string-suffix-p ".zip" name)))
            return asset)))

(defun current-executable-path ()
  "Best-effort path to the running executable (NIL in source/script mode)."
  (unless *source-root*
    (let ((argv0 (let ((symbol (find-symbol "ARGV0" "UIOP")))
                   (when (and symbol (fboundp symbol))
                     (ignore-errors (funcall symbol))))))
      (or (and argv0
               (not (string-empty-p (uiop:native-namestring argv0)))
               (probe-file argv0))
          #+linux
          (handler-case
              (let ((path (truename "/proc/self/exe")))
                (and path (not (uiop:directory-exists-p path)) path))
            (error () nil))
          (let* ((argv (ignore-errors
                          (symbol-value (find-symbol "*POSIX-ARGV*" "SB-EXT"))))
                 (first (first argv))
                 (name (and (stringp first)
                            (file-namestring first))))
            (and first
                 (or (let ((path (probe-file first)))
                       (and path
                            (not (uiop:directory-exists-p path))
                            path))
                     (and name (find-executable name))
                     (find-executable "cm"))))))))

(defun source-checkout-root ()
  (cond
    (*source-root* (expand-directory *source-root*))
    ((probe-file (merge-pathnames "common-harness.asd" (uiop:getcwd)))
     (uiop:ensure-directory-pathname (uiop:getcwd)))
    (t nil)))

(defun file-size (path)
  (if (and path (probe-file path))
      (handler-case
          (with-open-file (stream path
                                  :direction :input
                                  :element-type '(unsigned-byte 8))
            (file-length stream))
        (error () 0))
      0))

(defun report-download-progress (callback bytes total)
  (when callback
    (ignore-errors (funcall callback bytes total))))

(defun format-byte-count (bytes)
  (let ((value (float (or bytes 0) 1.0d0)))
    (cond
      ((>= value 1048576.0d0)
       (format nil "~,1F MB" (/ value 1048576.0d0)))
      ((>= value 1024.0d0)
       (format nil "~,1F KB" (/ value 1024.0d0)))
      (t
       (format nil "~D B" (round value))))))

(defun format-download-status (release bytes total)
  (let ((version (or (getf release :version) "new")))
    (if (and (integerp total) (plusp total))
        (format nil "Downloading Common Harness v~A... ~D% (~A / ~A)"
                version
                (min 100 (round (* 100 (or bytes 0)) total))
                (format-byte-count bytes)
                (format-byte-count total))
        (format nil "Downloading Common Harness v~A... ~A"
                version
                (format-byte-count bytes)))))

(defun download-file (url destination &key on-progress total-size)
  (let ((curl (find-executable "curl")))
    (unless curl
      (error 'common-harness-error
             :message "curl is required to download updates."))
    (ensure-directories-exist destination)
    (when (probe-file destination)
      (ignore-errors (delete-file destination)))
    (let* ((arguments
             (list (uiop:native-namestring curl)
                   "--location"
                   "--fail"
                   "--silent"
                   "--show-error"
                   "--connect-timeout" "20"
                   "--max-time" "300"
                   "--output" (uiop:native-namestring destination)
                   "--url" url))
           (process (handler-case
                        (uiop:launch-program arguments
                                             :output :stream
                                             :error-output :output)
                      (error (condition)
                        (error 'common-harness-error
                               :message (format nil "Cannot start curl: ~A"
                                                condition)))))
           (stream (uiop:process-info-output process))
           (exit-code nil)
           (output ""))
      (unwind-protect
           (progn
             (report-download-progress on-progress 0 total-size)
             (loop while (uiop:process-alive-p process)
                   do (report-download-progress
                       on-progress (file-size destination) total-size)
                      (sleep 0.1))
             (setf exit-code (uiop:wait-process process))
             (setf output
                   (handler-case
                       (with-output-to-string (out)
                         (loop for line = (read-line stream nil :eof)
                               until (eq line :eof)
                               do (write-line line out)))
                     (error () "")))
             (unless (zerop exit-code)
               (error 'common-harness-error
                      :message (format nil "Download failed (exit ~D): ~A"
                                       exit-code (trim-string output))))
             (let ((size (file-size destination)))
               (report-download-progress on-progress size (or total-size size)))
             destination)
        (unless exit-code
          (ignore-errors (uiop:terminate-process process :urgent t))
          (ignore-errors (uiop:wait-process process)))
        (ignore-errors (close stream))))))

(defun extract-archive (archive destination)
  (let ((name (string-downcase (or (file-namestring archive) ""))))
    (if (string-suffix-p ".zip" name)
        (let ((unzip (find-executable "unzip")))
          (cond
            (unzip
             (multiple-value-bind (output exit-code)
                 (run-captured-command
                  (list (uiop:native-namestring unzip) "-o"
                        (uiop:native-namestring archive) "-d"
                        (uiop:native-namestring destination))
                  :timeout 120 :output-limit 4000)
               (unless (zerop exit-code)
                 (error 'common-harness-error
                        :message (format nil "Archive extraction failed (exit ~D): ~A"
                                         exit-code (trim-string output))))))
            ((powershell-program)
             (multiple-value-bind (output exit-code)
                 (run-captured-command
                  (list (uiop:native-namestring (powershell-program))
                        "-NoLogo" "-NoProfile" "-Command"
                        (format nil "Expand-Archive -Force -LiteralPath '~A' -DestinationPath '~A'"
                                (string-replace-all
                                 (uiop:native-namestring archive) "'" "''")
                                (string-replace-all
                                 (uiop:native-namestring destination) "'" "''")))
                  :timeout 120 :output-limit 4000)
               (unless (zerop exit-code)
                 (error 'common-harness-error
                        :message (format nil "Archive extraction failed (exit ~D): ~A"
                                         exit-code (trim-string output))))))
            (t
             (error 'common-harness-error
                    :message "unzip or PowerShell is required to extract zip archives."))))
        (let ((tar (find-executable "tar")))
          (unless tar
            (error 'common-harness-error
                   :message "tar is required to extract update archives."))
          (multiple-value-bind (output exit-code)
              (run-captured-command
               (list (uiop:native-namestring tar) "-xf"
                     (uiop:native-namestring archive) "-C"
                     (uiop:native-namestring destination))
               :timeout 120 :output-limit 4000)
            (unless (zerop exit-code)
              (error 'common-harness-error
                     :message (format nil "Archive extraction failed (exit ~D): ~A"
                                      exit-code (trim-string output))))))))
  destination)

(defun find-file-recursive (directory predicate &optional (depth 0))
  (when (<= depth 8)
    (dolist (file (ignore-errors (uiop:directory-files directory)))
      (when (and file (funcall predicate file))
        (return-from find-file-recursive file)))
    (dolist (subdirectory (ignore-errors (uiop:subdirectories directory)))
      (let ((found (find-file-recursive subdirectory predicate (1+ depth))))
        (when found
          (return-from find-file-recursive found))))))

(defun first-subdirectory (directory)
  (first (sort (copy-list (ignore-errors (uiop:subdirectories directory)))
               #'string< :key #'namestring)))

(defun extracted-root (directory)
  (let ((children (ignore-errors (uiop:subdirectories directory))))
    (if (and (= (length children) 1)
             (null (ignore-errors (uiop:directory-files directory))))
        (first children)
        directory)))

(defun executable-backup-pathname (target)
  "Pick a backup path beside TARGET. Windows cannot overwrite a running
executable, but it can rename it before placing the new image in its place."
  (let* ((directory (uiop:pathname-directory-pathname target))
         (name (file-namestring target))
         (primary (merge-pathnames (format nil ".~A.old" name) directory)))
    (ignore-errors (delete-file primary))
    (if (probe-file primary)
        (merge-pathnames
         (format nil ".~A.~D.old" name (get-universal-time))
         directory)
        primary)))

(defun replace-executable (source target)
  (let* ((temporary
           (merge-pathnames
            (format nil ".~A.new" (file-namestring target))
            (uiop:pathname-directory-pathname target))))
    (copy-file-binary source temporary)
    #+(and sbcl (not win32))
    (ignore-errors (sb-posix:chmod (uiop:native-namestring temporary) #o755))
    (handler-case
        #+(and sbcl (not win32))
        (sb-posix:rename (uiop:native-namestring temporary)
                         (uiop:native-namestring target))
        #-(and sbcl (not win32))
        (let ((backup (executable-backup-pathname target))
              (moved-target nil))
          (unwind-protect
               (progn
                 ;; Rename the old image aside first so a running executable
                 ;; can be replaced on Windows.
                 (when (probe-file target)
                   (move-file-overwriting-target target backup)
                   (setf moved-target t))
                 (move-file-overwriting-target temporary target))
            (when (and moved-target
                       (not (probe-file target))
                       (probe-file backup))
              (ignore-errors (move-file-overwriting-target backup target))))
          ;; The old image stays locked until /restart on Windows; ignore
          ;; cleanup failures and let the next update remove it.
          (ignore-errors (delete-file backup)))
      (error (condition)
        (ignore-errors (delete-file temporary))
        (error 'common-harness-error
               :message (format nil "Could not replace executable ~A: ~A"
                                (uiop:native-namestring target) condition))))
    target))

(defun update-temp-directory (release)
  (let* ((name (format nil "common-harness-update-~A-~D/"
                       (or (getf release :version) "new")
                       (get-universal-time)))
         (executable (ignore-errors (current-executable-path)))
         (bases (remove-if-not
                 #'pathnamep
                 (list (runtime-temporary-directory)
                       (and executable
                            (merge-pathnames
                             ".common-harness-update/"
                             (uiop:pathname-directory-pathname executable)))
                       (merge-pathnames ".common-harness-update/"
                                        (uiop:getcwd)))))
         (last-error nil))
    (loop for base in bases
          for candidate = (merge-pathnames name base)
          do (handler-case
                 (progn
                   (ensure-directories-exist candidate)
                   (return-from update-temp-directory candidate))
               (error (condition)
                 (setf last-error condition))))
    (error last-error)))

(defun update-source-checkout (source-root tarball-url zipball-url
                               &key archive on-progress)
  (let* ((archive-url (or tarball-url zipball-url))
         (temporary (update-temp-directory (list :version "source"))))
    (unless (or archive archive-url)
      (error 'common-harness-error
             :message "Release has no source archive to apply to a source checkout."))
    (let* ((extension
             (cond
               (archive
                (if (string-suffix-p ".zip" (string-downcase
                                             (file-namestring archive))
                                     :test #'char-equal)
                    "zip"
                    "tar.gz"))
               ((and (null tarball-url) zipball-url) "zip")
               (t "tar.gz")))
           (archive-path (or archive
                             (merge-pathnames
                              (format nil "source.~A" extension) temporary)))
           (extract-directory (merge-pathnames "extract/" temporary)))
      (when (uiop:directory-exists-p extract-directory)
        (ignore-errors
          (uiop:delete-directory-tree extract-directory
                                      :validate t
                                      :if-does-not-exist :ignore)))
      (ensure-directories-exist extract-directory)
      (unless archive
        (download-file archive-url archive-path :on-progress on-progress))
      (extract-archive archive-path extract-directory)
      (let ((root (extracted-root extract-directory)))
        (dolist (name '("src" "scripts" "tests"))
          (let ((source (merge-pathnames (format nil "~A/" name) root))
                (target (merge-pathnames (format nil "~A/" name) source-root)))
            (when (uiop:directory-exists-p source)
              (copy-directory-recursive source target))))
        (dolist (name '("common-harness.asd" "run.lisp" "build.lisp" "Makefile"
                        "settings.example.json" "README.md" "LICENSE"))
          (let ((source (merge-pathnames name root))
                (target (merge-pathnames name source-root)))
            (when (probe-file source)
              (copy-file-binary source target)))))
      source-root)))

(defun find-release-binary (extract-directory)
  (let ((names (if (windows-p)
                   '("cm.exe" "common-harness.exe")
                   '("cm" "common-harness"))))
    (loop for name in names
          for found = (find-file-recursive
                       extract-directory
                       (lambda (file)
                         (string= (file-namestring file) name)))
          when found return found)))

(defun release-download-spec (release)
  (let* ((executable (current-executable-path))
         (asset (release-asset-for-platform release))
         (source-root (unless executable (source-checkout-root)))
         (source-url (or (getf release :tarball-url)
                         (getf release :zipball-url))))
    (cond
      ((and executable asset)
       (list :kind :binary
             :url (getf asset :url)
             :name (getf asset :name)
             :asset asset
             :total-size (getf asset :size)))
      ((and executable (not asset))
       (error 'common-harness-error
              :message (format nil "No release binary is available for ~A (~A)."
                               (platform-tag)
                               (or (getf release :html-url) "release page"))))
      (source-root
       (unless source-url
         (error 'common-harness-error
                :message "Release has no source archive to download."))
       (let ((zip-p (and (null (getf release :tarball-url))
                         (getf release :zipball-url))))
         (list :kind :source
               :url source-url
               :name (if zip-p "source.zip" "source.tar.gz")
               :asset nil
               :total-size nil)))
      (t
       (error 'common-harness-error
              :message "Cannot determine how to apply this update (no executable or source checkout found).")))))

(defun stage-release-update (release &key on-progress)
  "Download the release archive to a temporary file and remember it for /update."
  (let* ((spec (release-download-spec release))
         (temporary (update-temp-directory release))
         (archive (merge-pathnames (getf spec :name) temporary)))
    (download-file (getf spec :url) archive
                   :on-progress on-progress
                   :total-size (getf spec :total-size))
    (let ((staged (list :release release
                        :archive archive
                        :asset (getf spec :asset))))
      (setf *staged-update* staged)
      staged)))

(defun apply-release-update (release &key archive asset on-progress)
  (let* ((latest (getf release :version))
         (asset (or asset (release-asset-for-platform release)))
         (executable (current-executable-path))
         (source-root (unless executable (source-checkout-root)))
         (temporary (update-temp-directory release)))
    (cond
      ((and executable asset)
       (let* ((archive-path
                (or (and archive (probe-file archive))
                    (let ((path (merge-pathnames
                                 (format nil "update.~A"
                                         (if (string-suffix-p
                                              ".zip" (getf asset :name))
                                             "zip"
                                             "tar.gz"))
                                 temporary)))
                      (download-file (getf asset :url) path
                                     :on-progress on-progress
                                     :total-size (getf asset :size))
                      path)))
              (extract-directory (merge-pathnames "extract/" temporary)))
         (when (uiop:directory-exists-p extract-directory)
           (ignore-errors
             (uiop:delete-directory-tree extract-directory
                                         :validate t
                                         :if-does-not-exist :ignore)))
         (ensure-directories-exist extract-directory)
         (extract-archive archive-path extract-directory)
         (let ((new-binary (find-release-binary extract-directory)))
           (unless new-binary
             (error 'common-harness-error
                    :message "Update archive did not contain a cm executable."))
           (replace-executable new-binary executable)
           (setf *staged-update* nil)
           (format nil "Updated executable ~A to v~A. Run /restart to use it while keeping the current session."
                   (uiop:native-namestring executable) latest))))
      ((and executable (not asset))
       (error 'common-harness-error
              :message (format nil "No release binary is available for ~A (~A)."
                               (platform-tag)
                               (or (getf release :html-url) "release page"))))
      (source-root
       (update-source-checkout source-root
                               (getf release :tarball-url)
                               (getf release :zipball-url)
                               :archive archive
                               :on-progress on-progress)
       (setf *staged-update* nil)
       (format nil "Updated source checkout ~A to v~A. Run /restart (or ./scripts/build.sh to rebuild the executable) while keeping the current session."
               (uiop:native-namestring source-root) latest))
      (t
       (error 'common-harness-error
              :message "Cannot determine how to apply this update (no executable or source checkout found).")))))

(defun queue-update-event (event)
  #+sb-thread
  (sb-thread:with-mutex (*update-events-lock*)
    (push event *update-events*))
  #-sb-thread
  (push event *update-events*)
  event)

(defun pop-update-event ()
  #+sb-thread
  (sb-thread:with-mutex (*update-events-lock*)
    (pop *update-events*))
  #-sb-thread
  (pop *update-events*))

(defun update-check-enabled-p ()
  (let ((value (uiop:getenv "COMMON_HARNESS_NO_UPDATE_CHECK")))
    (not (and value (not (string-empty-p value))
              (not (member (string-downcase (trim-string value))
                           '("0" "false" "no" "off") :test #'string=))))))

(defun start-auto-update-check ()
  "Check GitHub in the background. Only queue an event when a newer release exists."
  (when (update-check-enabled-p)
    #+sb-thread
    (sb-thread:make-thread
     (lambda ()
       (handler-case
           (let ((release (latest-release)))
             (when (and (stringp (getf release :version))
                        (> (compare-versions (getf release :version) +version+) 0))
               (queue-update-event (list :update-available release))))
         (error () nil)))
     :name "common-harness-update-check"))
  nil)

(defun start-update-download (release)
  (handler-case
      (let ((staged
              (stage-release-update
               release
               :on-progress
               (lambda (bytes total)
                 (queue-update-event
                  (list :update-progress release bytes total))))))
        (queue-update-event (list :update-downloaded release staged)))
    (error (condition)
      (queue-update-event (list :update-download-failed release condition))))
  nil)

(defun apply-staged-update (ui)
  (let* ((staged *staged-update*)
         (release (getf staged :release))
         (latest (getf release :version)))
    (ui-info ui "Applying downloaded update v~A..." latest)
    (let ((message
            (if *update-applier*
                (funcall *update-applier* release)
                (apply-release-update release
                                      :archive (getf staged :archive)
                                      :asset (getf staged :asset)))))
      (setf *staged-update* nil)
      (ui-set-update-status ui nil)
      (ui-info ui "~A" message)
      :updated)))

(defun update-common-harness (ui &key check-only force)
  "Check the upstream GitHub release and update when a newer version exists.
When FORCE is true, reinstall the latest release even if it equals the
current version. Returns :current, :available, or :updated."
  (let ((staged (and (not check-only) *staged-update*)))
    (when (and staged
               (let ((version (getf (getf staged :release) :version)))
                 (and (stringp version)
                      (let ((comparison (compare-versions version +version+)))
                        (or (> comparison 0)
                            (and force (>= comparison 0)))))))
      (return-from update-common-harness (apply-staged-update ui))))
  (let* ((release (latest-release))
         (latest (getf release :version)))
    (unless (and (stringp latest) (plusp (length latest)))
      (error 'common-harness-error
             :message "GitHub release did not include a version tag."))
    (let ((comparison (compare-versions latest +version+)))
      (labels ((install-latest (reinstall-p)
                 (ui-info ui
                          (if reinstall-p
                              "Common Harness v~A · reinstalling v~A..."
                              "Common Harness v~A → v~A · updating...")
                          +version+ latest)
                 (let ((progress
                         (lambda (bytes total)
                           (when (and ui (ui-fullscreen-p ui))
                             (ui-set-update-status
                              ui (format-download-status release bytes total))))))
                   (unwind-protect
                        (let ((message
                                (if *update-applier*
                                    (funcall *update-applier* release)
                                    (apply-release-update release
                                                          :on-progress progress))))
                          (setf *staged-update* nil)
                          (when ui (ui-set-update-status ui nil))
                          (ui-info ui "~A" message)
                          :updated)
                     (when ui (ui-set-update-status ui nil))))))
        (cond
          (check-only
           (if (> comparison 0)
               (progn
                 (ui-info ui
                          "Common Harness v~A → v~A · update available — Run /update to install"
                          +version+ latest)
                 :available)
               (progn
                 (ui-info ui "Common Harness v~A · latest v~A · up to date"
                          +version+ latest)
                 :current)))
          ((> comparison 0)
           (install-latest nil))
          ((and force (zerop comparison))
           (install-latest t))
          (t
           (ui-info ui "Common Harness v~A · latest v~A · up to date"
                    +version+ latest)
           :current))))))
