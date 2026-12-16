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

(defun version-components (version)
  (let* ((clean (string-left-trim "vV" (trim-string (or version ""))))
         (core (first (split-string clean #\-)))
         (parts (split-string core #\.)))
    (mapcar (lambda (part)
              (or (ignore-errors (parse-integer part)) 0))
            parts)))

(defun compare-versions (left right)
  (let* ((left-parts (version-components left))
         (right-parts (version-components right))
         (count (max (length left-parts) (length right-parts))))
    (loop for index below count
          for a = (or (nth index left-parts) 0)
          for b = (or (nth index right-parts) 0)
          do (cond
               ((< a b) (return-from compare-versions -1))
               ((> a b) (return-from compare-versions 1))))
    0))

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
                      +github-api-base+ +github-owner+ +github-repo+))
         (value (http-get-json url (github-auth-headers) :idle-timeout 20)))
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
          when (and (string-prefix-p "common-harness-" name)
                    (search platform name)
                    (or (string-suffix-p ".tar.gz" name)
                        (string-suffix-p ".zip" name)))
            return asset)))

(defun current-executable-path ()
  "Best-effort path to the running executable (NIL in source/script mode)."
  (let ((argv0 (let ((symbol (find-symbol "ARGV0" "UIOP")))
                 (when (and symbol (fboundp symbol))
                   (ignore-errors (funcall symbol))))))
    (or (and argv0
             (not (string-empty-p (uiop:native-namestring argv0)))
             (probe-file argv0))
        (let* ((argv (ignore-errors
                        (symbol-value (find-symbol "*POSIX-ARGV*" "SB-EXT"))))
               (first (first argv)))
          (and (stringp first)
               (let ((path (probe-file first)))
                 (and path
                      (search "common-harness"
                              (string-downcase (file-namestring path)))
                      path)))))))

(defun source-checkout-root ()
  (cond
    (*source-root* (expand-directory *source-root*))
    ((probe-file (merge-pathnames "common-harness.asd" (uiop:getcwd)))
     (uiop:ensure-directory-pathname (uiop:getcwd)))
    (t nil)))

(defun download-file (url destination)
  (let* ((curl (uiop:native-namestring (find-executable "curl")))
         (arguments (list curl
                          "--location"
                          "--fail"
                          "--silent"
                          "--show-error"
                          "--connect-timeout" "20"
                          "--max-time" "300"
                          "--output" (uiop:native-namestring destination)
                          "--url" url)))
    (multiple-value-bind (output exit-code)
        (run-captured-command arguments :timeout 320 :output-limit 4000)
      (unless (zerop exit-code)
        (error 'common-harness-error
               :message (format nil "Download failed (exit ~D): ~A"
                                exit-code (trim-string output)))))
    destination))

(defun extract-archive (archive destination)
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
                                exit-code (trim-string output)))))
    destination))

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

(defun replace-executable (source target)
  (let* ((temporary
           (merge-pathnames
            (format nil ".~A.new" (file-namestring target))
            (uiop:pathname-directory-pathname target))))
    (copy-file-binary source temporary)
    #+(and sbcl (not win32))
    (ignore-errors (sb-posix:chmod (uiop:native-namestring temporary) #o755))
    (handler-case
        (uiop:rename-file-overwriting-target temporary target)
      (error (condition)
        (ignore-errors (delete-file temporary))
        (error 'common-harness-error
               :message (format nil "Could not replace executable ~A: ~A"
                                (uiop:native-namestring target) condition))))
    target))

(defun update-source-checkout (source-root tarball-url zipball-url)
  (let* ((archive-url (or tarball-url zipball-url))
         (temporary (ensure-directories-exist
                     (merge-pathnames
                      (format nil "common-harness-update-~D/"
                              (get-universal-time))
                      (uiop:temporary-directory)))))
    (unless archive-url
      (error 'common-harness-error
             :message "Release has no source archive to apply to a source checkout."))
    (let* ((extension (if (and (null tarball-url) zipball-url) "zip" "tar.gz"))
           (archive (merge-pathnames (format nil "source.~A" extension) temporary))
           (extract-directory (merge-pathnames "extract/" temporary)))
      (ensure-directories-exist extract-directory)
      (download-file archive-url archive)
      (extract-archive archive extract-directory)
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

(defun apply-release-update (release)
  (let* ((latest (getf release :version))
         (asset (release-asset-for-platform release))
         (executable (current-executable-path))
         (source-root (unless executable (source-checkout-root)))
         (temporary (ensure-directories-exist
                     (merge-pathnames
                      (format nil "common-harness-update-~D/"
                              (get-universal-time))
                      (uiop:temporary-directory)))))
    (cond
      ((and executable asset)
       (let* ((archive (merge-pathnames
                        (format nil "update.~A"
                                (if (string-suffix-p ".zip"
                                                     (getf asset :name))
                                    "zip" "tar.gz"))
                        temporary))
              (extract-directory (merge-pathnames "extract/" temporary))
              (binary-name (if (windows-p) "common-harness.exe" "common-harness")))
         (ensure-directories-exist extract-directory)
         (download-file (getf asset :url) archive)
         (extract-archive archive extract-directory)
         (let ((new-binary
                 (find-file-recursive
                  extract-directory
                  (lambda (file)
                    (string= (file-namestring file) binary-name)))))
           (unless new-binary
             (error 'common-harness-error
                    :message (format nil "Update archive did not contain ~A."
                                     binary-name)))
           (replace-executable new-binary executable)
           (format nil "Updated executable ~A to v~A. Restart Common Harness to use it."
                   (uiop:native-namestring executable) latest))))
      ((and executable (not asset))
       (error 'common-harness-error
              :message (format nil "No release binary is available for ~A (~A)."
                               (platform-tag)
                               (or (getf release :html-url) "release page"))))
      (source-root
       (update-source-checkout source-root
                               (getf release :tarball-url)
                               (getf release :zipball-url))
       (format nil "Updated source checkout ~A to v~A. Restart Common Harness (or run ./scripts/build.sh to rebuild the executable)."
               (uiop:native-namestring source-root) latest))
      (t
       (error 'common-harness-error
              :message "Cannot determine how to apply this update (no executable or source checkout found).")))))

(defun update-common-harness (ui &key check-only)
  "Check the upstream GitHub release and update when a newer version exists.
Returns the release plist when current, :updated, or :available."
  (let* ((release (latest-release))
         (latest (getf release :version)))
    (unless (and (stringp latest) (plusp (length latest)))
      (error 'common-harness-error
             :message "GitHub release did not include a version tag."))
    (ui-info ui "Common Harness current: v~A · latest: v~A"
             +version+ latest)
    (let ((comparison (compare-versions latest +version+)))
      (cond
        ((<= comparison 0)
         (ui-info ui "Common Harness is up to date (v~A)." +version+)
         :current)
        (t
         (ui-info ui "Newer release available: ~A"
                  (or (getf release :name) latest))
         (when (getf release :html-url)
           (ui-info ui "Release page: ~A" (getf release :html-url)))
         (if check-only
             (progn
               (ui-info ui "Run /update without arguments to install it.")
               :available)
             (let ((message (if *update-applier*
                                (funcall *update-applier* release)
                                (apply-release-update release))))
               (ui-info ui "~A" message)
               :updated)))))))
