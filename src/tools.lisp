(in-package #:common-harness)

(defstruct tool
  name
  description
  parameters
  handler)

(defstruct tool-context
  settings
  skills)

;;;; Argument helpers

(defun argument-object (arguments)
  (unless (hash-table-p arguments)
    (error 'tool-error :message "Tool arguments must be a JSON object."))
  arguments)

(defun string-argument (arguments key &key (required t) (allow-empty nil))
  (let ((value (gethash key (argument-object arguments))))
    (cond
      ((null value)
       (when required
         (error 'tool-error :message (format nil "Missing string argument ~S." key)))
       nil)
      ((not (stringp value))
       (error 'tool-error :message (format nil "Argument ~S must be a string." key)))
      ((and (not allow-empty) (string-empty-p value))
       (error 'tool-error :message (format nil "Argument ~S cannot be empty." key)))
      (t value))))

(defun integer-argument (arguments key default minimum maximum)
  (let ((value (gethash key (argument-object arguments))))
    (cond
      ((or (null value) (eq value :null))
       (min maximum (max minimum default)))
      ((not (integerp value))
       (error 'tool-error :message (format nil "Argument ~S must be an integer." key)))
      (t (min maximum (max minimum value))))))

(defun boolean-argument (arguments key default)
  (let ((value (gethash key (argument-object arguments))))
    (cond
      ((or (null value) (eq value :null)) default)
      ((eq value t) t)
      ((eq value :false) nil)
      (t
       (error 'tool-error :message (format nil "Argument ~S must be a boolean." key))))))

(defun object-schema (properties required)
  (jobj "type" "object"
        "properties" properties
        "required" (coerce required 'simple-vector)))

;;;; Process execution

(defvar *use-external-timeout* t)

(defun timeout-program ()
  (when *use-external-timeout*
    (or (find-executable "timeout")
        (find-executable "gtimeout"))))

(defun executable-program (name fallback)
  (let ((path (find-executable name)))
    (if path (uiop:native-namestring path) fallback)))

(defun start-command-watchdog (process timeout timed-out-cell)
  #+sb-thread
  (sb-thread:make-thread
   (lambda ()
     (sleep timeout)
     (when (uiop:process-alive-p process)
       (setf (car timed-out-cell) t)
       (ignore-errors (uiop:terminate-process process :urgent t))))
   :name "common-harness-command-timeout")
  #-sb-thread
  (progn
    (declare (ignore process timeout timed-out-cell))
    nil))

(defun stop-command-watchdog (watchdog)
  (when watchdog
    #+sb-thread (ignore-errors (sb-thread:terminate-thread watchdog))
    nil))

;;;; Shell safety classification. Read-only/basic commands can run without a
;;;; permission prompt; anything mutating or shell-expanding requires consent.

(defparameter *safe-posix-commands*
  '("ls" "pwd" "echo" "printf" "cat" "head" "tail" "wc" "grep" "rg" "find"
    "fd" "file" "stat" "du" "df" "date" "uname" "whoami" "id" "printenv"
    "which" "command" "type" "test" "[" "true" "false" "sleep" "dirname"
    "basename" "realpath" "readlink" "sort" "uniq" "cut" "tr" "nl" "od"
    "hexdump" "strings" "seq" "expr" "yes" "cd" "git" "sed"))

(defparameter *safe-git-subcommands*
  '("status" "diff" "log" "show" "ls-files" "ls-tree" "rev-parse" "blame"
    "describe" "show-ref" "grep" "cat-file" "name-rev" "shortlog"))

(defparameter *safe-powershell-commands*
  '("get-childitem" "gci" "ls" "dir" "get-location" "gl" "pwd"
    "get-content" "gc" "cat" "type" "get-item" "gi" "test-path"
    "resolve-path" "get-date" "get-process" "gps" "get-service" "gsv"
    "get-command" "gcm" "get-help" "man" "select-string" "sls"
    "write-output" "echo" "write-host" "measure-object" "format-table"
    "ft" "format-list" "fl" "format-wide" "fw" "out-string"
    "sort-object" "sort" "where-object" "where" "select-object" "select"
    "foreach-object" "foreach" "out-host" "write-progress" "get-filehash"
    "get-acl" "join-path" "split-path" "convertto-json" "convertfrom-json"
    "get-variable" "get-member" "gm" "compare-object" "diff"))

(defparameter *unsafe-command-fragments*
  '("$(" "`" "${" "> " ">>" " >" " <" "2>" "&>" "$env:" "$ENV:"))

(defun shell-tokenize (segment)
  "Split a shell segment into simple tokens, respecting single and double quotes."
  (let ((tokens '())
        (current (make-string-output-stream))
        (has-token nil)
        (quote nil)
        (escaped nil))
    (loop for character across segment
          do (cond
               (escaped
                (write-char character current)
                (setf escaped nil has-token t))
               ((and quote (char= character quote))
                (setf quote nil has-token t))
               (quote
                (write-char character current))
               ((and (or (char= character #\') (char= character #\")))
                (setf quote character has-token t))
               ((char= character #\\)
                (setf escaped t))
               ((member character '(#\Space #\Tab))
                (when has-token
                  (push (get-output-stream-string current) tokens)
                  (setf current (make-string-output-stream)
                        has-token nil)))
               (t
                (write-char character current)
                (setf has-token t))))
    (when has-token
      (push (get-output-stream-string current) tokens))
    (nreverse tokens)))

(defun shell-command-segments (command)
  "Split COMMAND on shell separators outside quotes. Returns NIL when unsafe
metacharacters (command substitution or redirection) are present."
  (let ((segments '())
        (current (make-string-output-stream))
        (quote nil)
        (escaped nil)
        (index 0)
        (length (length command)))
    (flet ((emit ()
             (let ((segment (trim-string (get-output-stream-string current))))
               (setf current (make-string-output-stream))
               (when (plusp (length segment))
                 (push segment segments)))))
      (loop while (< index length)
            for character = (char command index)
            do (cond
                 (escaped
                  (write-char character current)
                  (setf escaped nil)
                  (incf index))
                 ((and quote (char= character quote))
                  (write-char character current)
                  (setf quote nil)
                  (incf index))
                 (quote
                  (write-char character current)
                  (incf index))
                 ((or (char= character #\') (char= character #\"))
                  (write-char character current)
                  (setf quote character)
                  (incf index))
                 ((char= character #\\)
                  (write-char character current)
                  (setf escaped t)
                  (incf index))
                 ((or (char= character #\>) (char= character #\<)
                      (char= character #\`))
                  (return-from shell-command-segments nil))
                 ((char= character #\$)
                  (let ((next (and (< (1+ index) length)
                                   (char command (1+ index)))))
                    (when (or (and next (char= next #\())
                              (and (< (+ index 2) length)
                                   (char= next #\{)))
                      (return-from shell-command-segments nil)))
                  (write-char character current)
                  (incf index))
                 ((or (char= character #\;) (char= character #\Newline))
                  (emit)
                  (incf index))
                 ((char= character #\|)
                  (emit)
                  (when (and (< (1+ index) length)
                             (char= (char command (1+ index)) #\|))
                    (incf index))
                  (incf index))
                 ((char= character #\&)
                  (if (and (< (1+ index) length)
                           (char= (char command (1+ index)) #\&))
                      (progn
                        (emit)
                        (incf index 2))
                      (return-from shell-command-segments nil)))
                 (t
                  (write-char character current)
                  (incf index))))
      (emit)
      (nreverse segments))))

(defun shell-basename (token)
  (let* ((separator (position-if (lambda (c) (member c '(#\/ #\\))) token :from-end t))
         (name (if separator (subseq token (1+ separator)) token)))
    (string-downcase name)))

(defun safe-segment-p (segment)
  (let* ((tokens (shell-tokenize segment))
         (first (first tokens)))
    (when (and first (plusp (length first))
               (not (find #\= first)) ; reject environment assignments
               (not (member (shell-basename first) '("sudo" "su" "doas") :test #'string=)))
      (let* ((name (shell-basename first))
             (arguments (rest tokens))
             (lower-arguments (mapcar #'string-downcase arguments)))
        (cond
          ((string= name "git")
           (let ((subcommand (first lower-arguments)))
             (and subcommand
                  (member subcommand *safe-git-subcommands* :test #'string=)
                  (not (member subcommand '("branch" "tag") :test #'string=)))))
          ((string= name "find")
           (not (some (lambda (arg)
                        (member arg '("-exec" "-execdir" "-ok" "-okdir"
                                     "-delete" "-fprint" "-fprint0" "-fls")
                                :test #'string=))
                      lower-arguments)))
          ((string= name "sed")
           (not (some (lambda (arg)
                        (or (string= arg "-i")
                            (string-prefix-p "-i" arg)
                            (string= arg "--in-place")))
                      lower-arguments)))
          ((string= name "rg")
           (not (some (lambda (arg)
                        (or (string= arg "--pre")
                            (string-prefix-p "--pre=" arg)))
                      lower-arguments)))
          ((member name *safe-powershell-commands* :test #'string=)
           (not (some (lambda (arg)
                        (or (string= arg "-exec")
                            (string-prefix-p "http://" arg)
                            (string-prefix-p "https://" arg)))
                      lower-arguments)))
          (t
           (member name *safe-posix-commands* :test #'string=)))))))

(defun shell-command-safe-p (command)
  "True when COMMAND is a basic read-only/non-mutating shell command."
  (and (stringp command)
       (not (string-empty-p (trim-string command)))
       (let ((lower (string-downcase command)))
         (not (some (lambda (fragment)
                      (search fragment lower))
                    '("$(" "`" "$env:" "${"))))
       (let ((segments (shell-command-segments command)))
         (and segments
              (every #'safe-segment-p segments)))))

(defun shell-command-from-arguments (arguments-json)
  (handler-case
      (let ((arguments (parse-json (if (or (null arguments-json)
                                           (string-empty-p arguments-json))
                                      "{}"
                                      arguments-json))))
        (and (hash-table-p arguments)
             (let ((command (jget arguments "command")))
               (and (stringp command) command))))
    (error () nil)))

(defun run-captured-command (arguments &key timeout (output-limit 30000))
  "Run ARGUMENTS, returning (values output exit-code truncated-p timed-out-p).
Uses GNU timeout/gtimeout when available and falls back to an SBCL watchdog
thread so timeouts also work on macOS and Windows."
  (let* ((timeout-binary (and timeout (timeout-program)))
         (command
           (if timeout-binary
               (append (list (uiop:native-namestring timeout-binary)
                             "-k" "5"
                             (format nil "~Ds" timeout))
                       arguments)
               arguments))
         (process
           (handler-case
               (uiop:launch-program command
                                    :input :stream
                                    :output :stream
                                    :error-output :output
                                    :external-format '(:utf-8 :replacement #\?))
             (error (condition)
               (error 'tool-error
                      :message (format nil "Cannot start command: ~A" condition))))))
    (let* ((input-stream (uiop:process-info-input process))
           (output-stream (uiop:process-info-output process))
           (buffer (make-string 8192))
           (chunks '())
           (kept 0)
           (truncated-p nil)
           (timed-out-cell (list nil))
           (watchdog (when (and timeout (null timeout-binary))
                       (start-command-watchdog process timeout timed-out-cell)))
           (exit-code nil)
           (result nil))
      (register-active-subprocess process)
      (unwind-protect
           (setf result
                 (multiple-value-list
                  (progn
                    (close input-stream)
                    (loop for count = (read-sequence buffer output-stream)
                          while (plusp count)
                          do (let ((remaining (- output-limit kept)))
                               (cond
                                 ((<= count remaining)
                                  (push (subseq buffer 0 count) chunks)
                                  (incf kept count))
                                 ((plusp remaining)
                                  (push (subseq buffer 0 remaining) chunks)
                                  (incf kept remaining)
                                  (setf truncated-p t))
                                 (t
                                  (setf truncated-p t)))))
                    (setf exit-code (uiop:wait-process process))
                    (ignore-errors (close output-stream))
                    (let ((timed-out (or (car timed-out-cell)
                                         (and exit-code
                                              (member exit-code '(124 137))
                                              t))))
                      (values (apply #'concat (nreverse chunks))
                              exit-code truncated-p timed-out)))))
        (stop-command-watchdog watchdog)
        (unless exit-code
          (ignore-errors (uiop:terminate-process process :urgent t))
          (ignore-errors (setf exit-code (uiop:wait-process process)))
          (ignore-errors (close output-stream)))
        (unregister-active-subprocess))
      (check-turn-interrupt)
      (values-list result))))

(defun command-available-p (name)
  (not (null (find-executable name))))

(defvar *rg-checked-p* nil)
(defvar *rg-available-p* nil)

(defun rg-available-p ()
  (unless *rg-checked-p*
    (setf *rg-available-p* (command-available-p "rg")
          *rg-checked-p* t))
  *rg-available-p*)

;;;; Paths

(defun resolve-tool-path (path)
  (expand-path path))

(defun display-path (path)
  (handler-case
      (enough-namestring path (uiop:getcwd))
    (error () (uiop:native-namestring path))))

(defun check-readable-text-path (path)
  (unless (probe-file path)
    (error 'tool-error :message (format nil "File does not exist: ~A" path)))
  (when (uiop:directory-exists-p path)
    (error 'tool-error :message (format nil "Expected a file, got a directory: ~A" path)))
  (let ((size (with-open-file (stream path :element-type '(unsigned-byte 8))
                (file-length stream))))
    (when (> size (* 5 1024 1024))
      (error 'tool-error
             :message (format nil "File is larger than 5 MiB: ~A" path)))))

;;;; bash

(defun tool-bash (arguments context)
  (let* ((command (string-argument arguments "command"))
         (settings (tool-context-settings context))
         (timeout (integer-argument arguments "timeout_seconds"
                                    (settings-timeout settings)
                                    1 600)))
    (multiple-value-bind (output exit-code truncated-p timed-out-p)
        (run-captured-command
         (shell-command-arguments command :transport (settings-transport settings))
         :timeout timeout
         :output-limit (settings-max-output-chars settings))
      (let ((text (format nil "exit_code: ~D~:[~; (timed out)~]~%~A"
                          exit-code
                          timed-out-p
                          (if (string-empty-p output) "(no output)" output))))
        (when truncated-p
          (setf text (concat text
                             (string #\Newline)
                             "[output truncated by the harness]"
                             (string #\Newline))))
        (values text (zerop exit-code))))))

;;;; read_file

(defun tool-read-file (arguments context)
  (declare (ignore context))
  (let* ((path (resolve-tool-path (string-argument arguments "path")))
         (offset (integer-argument arguments "offset" 1 1 1000000))
         (limit (integer-argument arguments "limit" 2000 1 5000)))
    (check-readable-text-path path)
    (let ((content (read-text-file path)))
      (when (string-empty-p content)
        (return-from tool-read-file
          (values (format nil "~A is empty." (display-path path)) t)))
      (let* ((lines (split-lines content))
             (total (length lines)))
      (when (> offset total)
        (error 'tool-error
               :message (format nil "Offset ~D is past end of file (~D lines)."
                                offset total)))
      (let* ((end (min total (+ (1- offset) limit)))
             (selected (join-lines (subseq lines (1- offset) end)))
             (header (format nil "~A (lines ~D-~D of ~D)~%~%"
                             (display-path path) offset end total))
             (text (concat header selected)))
        (values text t))))))

;;;; write_file

(defun tool-write-file (arguments context)
  (declare (ignore context))
  (let* ((path (resolve-tool-path (string-argument arguments "path")))
         (content (string-argument arguments "content" :allow-empty t)))
    (when (uiop:directory-exists-p path)
      (error 'tool-error :message (format nil "Expected a file path, got a directory: ~A"
                                          (display-path path))))
    (let ((characters (write-text-file path content)))
      (values (format nil "Wrote ~D characters to ~A."
                      characters (display-path path))
              t))))

;;;; edit_file

(defun count-substring (needle haystack)
  (loop with count = 0
        with start = 0
        for position = (search needle haystack :start2 start)
        while position
        do (incf count)
           (setf start (+ position (length needle)))
        finally (return count)))

(defun tool-edit-file (arguments context)
  (declare (ignore context))
  (let* ((path (resolve-tool-path (string-argument arguments "path")))
         (old-string (string-argument arguments "old_string"))
         (new-string (string-argument arguments "new_string" :allow-empty t))
         (replace-all (boolean-argument arguments "replace_all" nil)))
    (check-readable-text-path path)
    (let* ((content (read-text-file path))
           (occurrences (count-substring old-string content)))
      (cond
        ((zerop occurrences)
         (error 'tool-error
                :message (format nil "old_string was not found in ~A."
                                 (display-path path))))
        ((and (> occurrences 1) (not replace-all))
         (error 'tool-error
                :message (format nil "old_string occurs ~D times in ~A; add context or set replace_all=true."
                                 occurrences (display-path path))))
        (t
         (let ((updated (string-replace-all content old-string new-string)))
           (write-text-file path updated)
           (values (format nil "Replaced ~D occurrence~:P in ~A."
                           occurrences (display-path path))
                   t)))))))

;;;; glob

(defun glob-segment-match-p (pattern name)
  (labels ((match (pattern-index name-index)
             (cond
               ((= pattern-index (length pattern))
                (= name-index (length name)))
               ((char= (char pattern pattern-index) #\*)
                (or (match (1+ pattern-index) name-index)
                    (and (< name-index (length name))
                         (match pattern-index (1+ name-index)))))
               ((= name-index (length name))
                nil)
               ((char= (char pattern pattern-index) #\?)
                (match (1+ pattern-index) (1+ name-index)))
               (t
                (and (char= (char pattern pattern-index)
                            (char name name-index))
                     (match (1+ pattern-index) (1+ name-index)))))))
    (match 0 0)))

(defun glob-path-match-p (pattern path)
  (let ((pattern-segments
          (remove "" (split-string pattern #\/) :test #'string=))
        (path-segments
          (remove "" (split-string path #\/) :test #'string=)))
    (labels ((match (patterns names)
               (cond
                 ((null patterns)
                  (null names))
                 ((string= (first patterns) "**")
                  (or (match (rest patterns) names)
                      (and names (match patterns (rest names)))))
                 ((and names (glob-segment-match-p (first patterns)
                                                   (first names)))
                  (match (rest patterns) (rest names)))
                 (t nil))))
      (match pattern-segments path-segments))))

(defun normalize-glob-pattern (pattern)
  (let ((pattern (trim-string pattern)))
    (when (string-empty-p pattern)
      (error 'tool-error :message "Glob pattern cannot be empty."))
    (loop while (string-prefix-p "./" pattern)
          do (setf pattern (subseq pattern 2)))
    pattern))

(defun tool-glob (arguments context)
  (declare (ignore context))
  (let* ((pattern (normalize-glob-pattern (string-argument arguments "pattern")))
         (root (resolve-tool-path
                (or (string-argument arguments "path" :required nil) ".")))
         (limit (integer-argument arguments "limit" 200 1 2000)))
    (unless (uiop:directory-exists-p root)
      (error 'tool-error :message (format nil "Directory does not exist: ~A"
                                          (display-path root))))
    (let ((results '())
          (seen (make-hash-table :test 'equal))
          (cutoff nil))
      (labels ((walk (directory relative depth)
                 (when (or cutoff (> depth 32))
                   (return-from walk nil))
                 (let ((truename (handler-case (truename directory)
                                   (error () nil))))
                   (when (and truename (gethash (namestring truename) seen))
                     (return-from walk nil))
                   (when truename
                     (setf (gethash (namestring truename) seen) t)))
                 (handler-case
                     (dolist (file (uiop:directory-files directory))
                       (let* ((name (file-namestring file))
                              (relative-file (if (string-empty-p relative)
                                                 name
                                                 (concat relative "/" name))))
                         (when (glob-path-match-p pattern relative-file)
                           (push relative-file results)
                           (when (> (length results) 5000)
                             (setf cutoff t)
                             (return)))))
                   (error () nil))
                 (unless cutoff
                   (handler-case
                       (dolist (subdirectory (uiop:subdirectories directory))
                         (let ((name (pathname-last-directory-name subdirectory)))
                           (when (and name
                                      (not (member name '(".git" ".hg" ".svn")
                                                   :test #'string=)))
                             (walk subdirectory
                                   (if (string-empty-p relative)
                                       name
                                       (concat relative "/" name))
                                   (1+ depth)))))
                     (error () nil)))))
        (walk root "" 0))
      (let* ((sorted (sort results #'string<))
             (count (length sorted))
             (shown (subseq sorted 0 (min count limit)))
             (text (if shown
                       (join-lines shown)
                       "No files matched.")))
        (when (> count (length shown))
          (setf text (format nil "~A~%~%[showing ~D of ~D matches]"
                             text (length shown) count)))
        (values text t)))))

;;;; grep

(defun tool-grep (arguments context)
  (let* ((pattern (string-argument arguments "pattern"))
         (root-string (or (string-argument arguments "path" :required nil) "."))
         (root (resolve-tool-path root-string))
         (glob (string-argument arguments "glob" :required nil))
         (settings (tool-context-settings context))
         (output-limit (settings-max-output-chars settings)))
    (unless (probe-file root)
      (error 'tool-error :message (format nil "Path does not exist: ~A"
                                          (display-path root))))
    (let ((command
            (cond
              ((rg-available-p)
               (append (list (executable-program "rg" "rg")
                             "--line-number"
                             "--no-heading"
                             "--color" "never"
                             "--hidden"
                             "--glob" "!**/.git/**"
                             "--max-count" "20"
                             "--max-columns" "300")
                       (when glob
                         (list "--glob" glob))
                       (list "-e" pattern "--" (uiop:native-namestring root))))
              ((and (windows-p) (find-executable "findstr"))
               (let* ((findstr (uiop:native-namestring (find-executable "findstr")))
                      (target (if (uiop:directory-exists-p root)
                                  (merge-pathnames (or glob "*")
                                                   (uiop:ensure-directory-pathname root))
                                  root)))
                 (list findstr "/S" "/N" "/R"
                       (concat "/C:" pattern)
                       (uiop:native-namestring target))))
              (t
               (append (list (executable-program "grep" "grep")
                             "-R" "-n" "-I" "-E"
                             "--exclude-dir=.git"
                             "--exclude-dir=.hg"
                             "--exclude-dir=.svn")
                       (when glob
                         (list (format nil "--include=~A" glob)))
                       (list "-e" pattern "--" (uiop:native-namestring root)))))))
      (multiple-value-bind (output exit-code truncated-p)
          (run-captured-command command :timeout 20 :output-limit output-limit)
        (cond
          ((and (string-empty-p (trim-string output))
                (member exit-code '(0 1)))
           (values "No matches." t))
          ((member exit-code '(0 1))
           (values (if truncated-p
                       (concat output
                               (string #\Newline)
                               "[output truncated by the harness]")
                       output)
                   t))
          (t
           (values (format nil "grep exited with code ~D~%~A"
                           exit-code output)
                   nil)))))))

;;;; skill

(defun tool-skill (arguments context)
  (let* ((name (string-argument arguments "name"))
         (skill (find-skill (tool-context-skills context) name)))
    (unless skill
      (let ((names (mapcar #'skill-name (tool-context-skills context))))
        (error 'tool-error
               :message (format nil "Unknown skill ~S. Available skills: ~{~A~^, ~}."
                                name (or names '("none"))))))
    (values (skill-tool-result skill) t)))

;;;; Tool catalog

(defun make-tools ()
  (list
   (make-tool
    :name "bash"
    :description "Run a shell command in the current project directory. Returns the exit code and combined stdout/stderr. Output is capped."
    :parameters
    (object-schema
     (jobj "command" (jobj "type" "string"
                           "description" "Shell command to run.")
           "timeout_seconds" (jobj "type" "integer"
                                   "minimum" 1
                                   "maximum" 600
                                   "description" "Optional timeout in seconds."))
     '("command"))
    :handler #'tool-bash)
   (make-tool
    :name "read_file"
    :description "Read a UTF-8 text file. Use offset and limit for large files. Returns at most 5000 lines."
    :parameters
    (object-schema
     (jobj "path" (jobj "type" "string"
                        "description" "File path, relative to the project or absolute.")
           "offset" (jobj "type" "integer"
                          "minimum" 1
                          "description" "First line to read (1-based).")
           "limit" (jobj "type" "integer"
                         "minimum" 1
                         "maximum" 5000
                         "description" "Maximum number of lines."))
     '("path"))
    :handler #'tool-read-file)
   (make-tool
    :name "write_file"
    :description "Create or overwrite a UTF-8 text file, creating parent directories as needed."
    :parameters
    (object-schema
     (jobj "path" (jobj "type" "string"
                        "description" "File path, relative to the project or absolute.")
           "content" (jobj "type" "string"
                           "description" "Complete file contents."))
     '("path" "content"))
    :handler #'tool-write-file)
   (make-tool
    :name "edit_file"
    :description "Replace an exact string in a UTF-8 text file. old_string must occur exactly once unless replace_all is true."
    :parameters
    (object-schema
     (jobj "path" (jobj "type" "string"
                        "description" "File path, relative to the project or absolute.")
           "old_string" (jobj "type" "string"
                              "description" "Exact text to replace.")
           "new_string" (jobj "type" "string"
                              "description" "Replacement text. May be empty.")
           "replace_all" (jobj "type" "boolean"
                               "description" "Replace every occurrence."))
     '("path" "old_string" "new_string"))
    :handler #'tool-edit-file)
   (make-tool
    :name "glob"
    :description "Find files by relative glob pattern. Supports * and ** path segments. Skips .git, .hg, and .svn."
    :parameters
    (object-schema
     (jobj "pattern" (jobj "type" "string"
                           "description" "Glob pattern, for example **/*.lisp.")
           "path" (jobj "type" "string"
                        "description" "Directory to search, default the project root.")
           "limit" (jobj "type" "integer"
                         "minimum" 1
                         "maximum" 2000
                         "description" "Maximum files to return."))
     '("pattern"))
    :handler #'tool-glob)
   (make-tool
    :name "grep"
    :description "Search file contents with a regular expression, returning file:line:text matches. Uses ripgrep when available."
    :parameters
    (object-schema
     (jobj "pattern" (jobj "type" "string"
                           "description" "Regular expression to search for.")
           "path" (jobj "type" "string"
                        "description" "File or directory to search, default the project root.")
           "glob" (jobj "type" "string"
                        "description" "Optional file glob, for example *.lisp."))
     '("pattern"))
    :handler #'tool-grep)
   (make-tool
    :name "skill"
    :description "Load a skill's complete SKILL.md instructions by name. Use this when a task matches one of the available skills."
    :parameters
    (object-schema
     (jobj "name" (jobj "type" "string"
                        "description" "Skill name from the available-skills list."))
     '("name"))
    :handler #'tool-skill)))

(defparameter *tools* (make-tools))

(defun find-tool (name)
  (find name *tools* :key #'tool-name :test #'string=))

(defun execute-tool (tool arguments-json context)
  (let ((arguments
          (handler-case
              (parse-json (if (or (null arguments-json)
                                  (string-empty-p arguments-json))
                              "{}"
                              arguments-json))
            (error (condition)
              (return-from execute-tool
                (values (format nil "ERROR: invalid tool arguments JSON: ~A" condition)
                        nil))))))
    (unless (hash-table-p arguments)
      (return-from execute-tool
        (values "ERROR: tool arguments must be a JSON object." nil)))
    (handler-case
        (multiple-value-bind (output success)
            (funcall (tool-handler tool) arguments context)
          (let* ((limit (settings-max-output-chars
                         (tool-context-settings context)))
                 (text (if (stringp output)
                           output
                           (format nil "~A" output)))
                 (truncated (truncate-string text limit
                                             "... [tool output truncated]")))
            (values truncated success)))
      (harness-interrupted (condition)
        (error condition))
      (tool-error (condition)
        (values (format nil "ERROR: ~A" (common-harness-error-message condition)) nil))
      (error (condition)
        (values (format nil "ERROR: ~A" condition) nil)))))
