(in-package #:common-harness)

;;;; Cross-platform host detection and process/filesystem helpers. The app
;;;; targets SBCL, which runs on Linux, macOS, Windows, and the BSDs across
;;;; x86, x86-64, arm, arm64, ppc64, riscv64, and loongarch64.

(defun normalize-operating-system-name (value)
  (let ((name (string-downcase (string (or value :unknown)))))
    (cond
      ((member name '("darwin" "macos" "macosx" "macos-x" "osx") :test #'string=)
       "macos")
      ((member name '("win" "win32" "win64" "windows" "windows_nt"
                      "windows-nt" "msdos")
               :test #'string=)
       "windows")
      (t name))))

(defun operating-system-name ()
  (normalize-operating-system-name (uiop:operating-system)))

(defun sbcl-feature-architecture ()
  "Return the CPU architecture from SBCL *FEATURES*.
UIOP's architecture detector returns NIL on some SBCL ports (notably arm64)."
  (cond
    ((member :arm64 *features*) "arm64")
    ((member :aarch64 *features*) "arm64")
    ((member :x86-64 *features*) "x86_64")
    ((member :x86 *features*) "x86")
    ((member :arm *features*) "arm")
    ((member :ppc64 *features*)
     (if (member :little-endian *features*) "ppc64le" "ppc64"))
    ((member :ppc *features*) "ppc")
    ((member :riscv64 *features*) "riscv64")
    ((member :riscv *features*) "riscv64")
    ((member :loongarch64 *features*) "loongarch64")
    ((member :loongarch *features*) "loongarch64")
    ((member :s390x *features*) "s390x")
    ((member :mips *features*) "mips")
    ((member :sparc *features*) "sparc")
    (t nil)))

(defun normalize-architecture-name (value)
  (let ((name (string-downcase (string (or value :unknown)))))
    (cond
      ((member name '("x64" "x86-64" "x86_64" "amd64") :test #'string=)
       "x86_64")
      ((member name '("arm64" "aarch64") :test #'string=)
       "arm64")
      ((member name '("x86" "i386" "i486" "i586" "i686") :test #'string=)
       "x86")
      ((member name '("arm" "armv7" "armv7l") :test #'string=)
       "arm")
      ((member name '("ppc64le") :test #'string=)
       "ppc64le")
      ((member name '("ppc64") :test #'string=)
       "ppc64")
      ((member name '("ppc" "powerpc") :test #'string=)
       "ppc")
      ((member name '("riscv64") :test #'string=)
       "riscv64")
      ((member name '("s390x") :test #'string=)
       "s390x")
      ((member name '("loongarch64" "loongarch" "loong64" "la64") :test #'string=)
       "loongarch64")
      (t name))))

(defun architecture-name ()
  (let* ((feature-arch (sbcl-feature-architecture))
         (raw (if feature-arch feature-arch (uiop:architecture)))
         (name (normalize-architecture-name raw)))
    (if (or (string-empty-p name) (string= name "unknown"))
        (normalize-architecture-name (uiop:architecture))
        name)))

(defun platform-tag ()
  (format nil "~A-~A" (operating-system-name) (architecture-name)))

(defun windows-p ()
  (string= (operating-system-name) "windows"))

(defun unix-p ()
  (not (windows-p)))

(defun base-config-root ()
  "Per-user base directory for application config, honoring XDG on Unix and
APPDATA on Windows."
  (let ((xdg (uiop:getenv "XDG_CONFIG_HOME")))
    (cond
      ((and xdg (not (string-empty-p xdg)))
       (expand-directory xdg))
      ((and (windows-p)
            (let ((appdata (uiop:getenv "APPDATA")))
              (and appdata (not (string-empty-p appdata)))))
       (expand-directory (uiop:getenv "APPDATA")))
      (t
       (merge-pathnames ".config/" (user-homedir-pathname))))))

(defun legacy-base-config-root ()
  "The base directory used by the pre-rename lisp-agent configuration."
  (let ((xdg (uiop:getenv "XDG_CONFIG_HOME")))
    (if (and xdg (not (string-empty-p xdg)))
        (expand-directory xdg)
        (merge-pathnames ".config/" (user-homedir-pathname)))))

(defun default-config-directory ()
  "Return the Common Harness config directory. COMMON_HARNESS_CONFIG_DIR
overrides the platform default directly."
  (let ((override (uiop:getenv "COMMON_HARNESS_CONFIG_DIR")))
    (if (and override (not (string-empty-p override)))
        (expand-directory override)
        (merge-pathnames "common-harness/" (base-config-root)))))

(defun default-settings-path ()
  (merge-pathnames "settings.json" (default-config-directory)))

(defun legacy-default-settings-path ()
  (merge-pathnames "lisp-agent/settings.json" (legacy-base-config-root)))

(defun executable-name-candidates (name)
  (if (windows-p)
      (if (pathname-type name)
          (list name)
          (list name (concat name ".exe") (concat name ".cmd")
                (concat name ".bat") (concat name ".com")))
      (list name)))

(defun find-executable (name)
  "Find NAME in PATH, returning a pathname or NIL. Handles Windows PATHEXT
and PATH separators."
  (when (or (find #\/ name) (find #\\ name))
    (let ((direct (probe-file (expand-path name))))
      (when (and direct (not (uiop:directory-exists-p direct)))
        (return-from find-executable direct))))
  (let ((path (uiop:getenv "PATH")))
    (when (and path (not (string-empty-p path)))
      (dolist (entry (split-string path (if (windows-p) #\; #\:)))
        (let* ((entry (string-trim (list #\Space #\Tab #\") entry))
               (directory (if (string-empty-p entry)
                              (uiop:getcwd)
                              (expand-directory entry))))
          (dolist (candidate (executable-name-candidates name))
            (let ((file (merge-pathnames candidate directory)))
              (when (and (probe-file file)
                         (not (uiop:directory-exists-p file)))
                (return-from find-executable file)))))))
    nil))

(defun powershell-program ()
  (or (find-executable "pwsh")
      (find-executable "powershell")
      (find-executable "powershell.exe")))

(defun powershell-command-arguments (command program)
  (list (uiop:native-namestring program)
        "-NoLogo"
        "-NoProfile"
        "-Command"
        (concat "[Console]::OutputEncoding=[System.Text.Encoding]::UTF8; "
                "$OutputEncoding=[Console]::OutputEncoding; "
                command)))

(defun powershell-syntax-command-p (command)
  "True when COMMAND starts with a PowerShell-style verb-noun cmdlet."
  (let* ((trimmed (string-left-trim '(#\Space #\Tab) (or command "")))
         (end (or (position-if (lambda (c) (member c '(#\Space #\Tab)))
                               trimmed)
                  (length trimmed)))
         (first (string-downcase (subseq trimmed 0 end))))
    (some (lambda (prefix) (string-prefix-p prefix first))
          '("get-" "set-" "select-" "write-" "format-" "measure-"
            "resolve-" "test-" "join-" "split-" "convertto-" "convertfrom-"
            "compare-" "where-" "sort-" "foreach-" "out-"))))

(defun cmd-command-arguments (command)
  (let ((comspec (uiop:getenv "COMSPEC")))
    (list (if (and comspec (not (string-empty-p comspec)))
              comspec
              "cmd.exe")
          "/d" "/s" "/c" command)))

(defun posix-shell-arguments (command)
  (list "/bin/sh" "-c" command))

#-(and sbcl win32)
(defun change-process-directory (directory)
  "Change the process working directory to DIRECTORY."
  (uiop:chdir directory))

(defun shell-command-arguments (command &key transport)
  "Return argv for running COMMAND through the configured shell transport.
TRANSPORT is auto (default), posix, powershell, or cmd."
  (let* ((transport (string-downcase (or transport "auto")))
         (trimmed (string-left-trim '(#\Space #\Tab) (or command ""))))
    (when (and (plusp (length trimmed)) (char= (char trimmed 0) #\!))
      (error 'tool-error
             :message (format nil "Syntax error: shell commands must not start with '!': ~A"
                              command)))
    (cond
      ((string= transport "posix")
       (if (windows-p)
           (let ((sh (find-executable "sh")))
             (unless sh
               (error 'tool-error
                      :message "POSIX transport requested but sh was not found on PATH."))
             (list (uiop:native-namestring sh) "-c" command))
           (posix-shell-arguments command)))
      ((string= transport "powershell")
       (let ((powershell (powershell-program)))
         (unless powershell
           (error 'tool-error
                  :message "PowerShell transport requested but pwsh/powershell was not found on PATH."))
         (powershell-command-arguments command powershell)))
      ((string= transport "cmd")
       (if (windows-p)
           (cmd-command-arguments command)
           (error 'tool-error
                  :message "cmd.exe transport is only available on Windows.")))
      ((and (windows-p)
            (powershell-program))
       ;; On Windows run every auto-transport command through PowerShell so
       ;; aliases and functions behave exactly as they do in a PowerShell
       ;; terminal instead of being misrouted to cmd.exe.
       (powershell-command-arguments command (powershell-program)))
      ((windows-p)
       (cmd-command-arguments command))
      ((and (powershell-program)
            (powershell-syntax-command-p command))
       (powershell-command-arguments command (powershell-program)))
      (t
       (posix-shell-arguments command)))))

(defun direct-shell-name (&optional transport)
  (let ((transport (string-downcase (or transport "auto"))))
    (cond
      ((string= transport "posix") "POSIX shell")
      ((string= transport "powershell") "PowerShell")
      ((string= transport "cmd") "cmd.exe")
      ((windows-p) (if (powershell-program) "PowerShell" "cmd.exe"))
      (t "POSIX shell"))))

(defun direct-shell-command-arguments (command &key transport)
  "Return argv for a user-entered ! command using the selected transport."
  (shell-command-arguments command :transport transport))

(defun move-file-overwriting-target (source target)
  "Rename SOURCE over TARGET. Works around SBCL's Windows rename bug where an
extensionless destination pathname inherits SOURCE's type suffix."
  (let ((destination
          (if (and (windows-p)
                   (null (pathname-type target)))
              (make-pathname :type "" :defaults target)
              target)))
    (uiop:rename-file-overwriting-target source destination)))
