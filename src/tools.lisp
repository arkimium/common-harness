(in-package #:common-harness)

(defstruct tool
  name
  description
  parameters
  handler
  capability)

(defstruct tool-context
  settings
  skills
  ui)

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
  "Return GNU timeout/gtimeout when available. Windows' built-in timeout.exe
is an input-delay utility with incompatible arguments, so never use it."
  (when (and *use-external-timeout* (not (windows-p)))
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
    (values process timeout timed-out-cell)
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
    "get-command" "gcm" "get-help" "man" "help" "select-string" "sls"
    "write-output" "echo" "write" "write-host" "measure-object" "measure"
    "format-table" "ft" "format-list" "fl" "format-wide" "fw"
    "format-custom" "fc" "out-string" "out-host" "oh"
    "sort-object" "sort" "where-object" "where" "select-object" "select"
    "foreach-object" "foreach" "group-object" "group" "write-progress"
    "get-filehash" "get-acl" "join-path" "split-path" "convertto-json"
    "convertfrom-json" "compare-object" "diff" "compare" "get-variable"
    "gv" "get-member" "gm" "get-alias" "gal" "get-history" "history"
    "ghy" "get-module" "gmo" "get-itemproperty" "gp" "get-psdrive" "gdr"
    "get-job" "gjb" "get-unique" "gu" "convert-path" "cvpa" "tee-object"
    "tee" "import-csv" "ipcsv" "export-csv" "epcsv"))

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
        (values text (zerop exit-code)
                (when truncated-p "Tool output truncated."))))))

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

;;;; git-style diff helpers for write_file/edit_file

(defun diff-text-lines (text)
  (when (and (stringp text) (plusp (length text)))
    (let ((lines (split-lines text)))
      (if (and (cdr lines) (string-empty-p (car (last lines))))
          (butlast lines)
          lines))))

(defun diff-lcs-mid (old-lines new-lines)
  (let* ((n (length old-lines))
         (m (length new-lines))
         (old-vector (coerce old-lines 'vector))
         (new-vector (coerce new-lines 'vector)))
    (if (or (zerop n) (zerop m) (> (* n m) 250000))
        (append (loop for index below n
                      collect (concat "-" (aref old-vector index)))
                (loop for index below m
                      collect (concat "+" (aref new-vector index))))
        (let ((table (make-array (list (1+ n) (1+ m))
                                 :initial-element 0)))
          (loop for i from (1- n) downto 0
                do (loop for j from (1- m) downto 0
                         do (setf (aref table i j)
                                  (if (string= (aref old-vector i)
                                               (aref new-vector j))
                                      (1+ (aref table (1+ i) (1+ j)))
                                      (max (aref table (1+ i) j)
                                           (aref table i (1+ j)))))))
          (let ((operations '())
                (i 0)
                (j 0))
            (loop while (or (< i n) (< j m))
                  do (cond
                       ((and (< i n) (< j m)
                             (string= (aref old-vector i)
                                      (aref new-vector j)))
                        (push (concat " " (aref old-vector i)) operations)
                        (incf i)
                        (incf j))
                       ((and (< i n)
                             (or (>= j m)
                                 (>= (aref table (1+ i) j)
                                     (aref table i (1+ j)))))
                        (push (concat "-" (aref old-vector i)) operations)
                        (incf i))
                       (t
                        (push (concat "+" (aref new-vector j)) operations)
                        (incf j))))
            (nreverse operations))))))

(defun diff-line-operations (old-lines new-lines)
  (let* ((old-vector (coerce old-lines 'vector))
         (new-vector (coerce new-lines 'vector))
         (n (length old-vector))
         (m (length new-vector))
         (prefix 0)
         (suffix 0))
    (loop while (and (< prefix n) (< prefix m)
                     (string= (aref old-vector prefix)
                              (aref new-vector prefix)))
          do (incf prefix))
    (loop while (and (< suffix (- n prefix)) (< suffix (- m prefix))
                     (string= (aref old-vector (- n suffix 1))
                              (aref new-vector (- m suffix 1))))
          do (incf suffix))
    (append
     (loop for index below prefix
           collect (concat " " (aref old-vector index)))
     (diff-lcs-mid (loop for index from prefix below (- n suffix)
                         collect (aref old-vector index))
                   (loop for index from prefix below (- m suffix)
                         collect (aref new-vector index)))
     (loop for index from (- n suffix) below n
           collect (concat " " (aref old-vector index))))))

(defun diff-normalized-path (name)
  (string-left-trim "/"
                    (string-replace-all (or name "") (string #\\) "/")))

(defun make-file-diff (old-content new-content display-name
                       &key existed action (max-lines 200))
  "Build a git-style unified diff plist for a file change."
  (let* ((display-name (diff-normalized-path display-name))
         (old-lines (if existed (diff-text-lines old-content) nil))
         (new-lines (diff-text-lines new-content))
         (operations (if existed
                         (diff-line-operations old-lines new-lines)
                         (mapcar (lambda (line) (concat "+" line))
                                 new-lines)))
         (insertions (count-if (lambda (line)
                                 (and (plusp (length line))
                                      (char= (char line 0) #\+)))
                               operations))
         (deletions (count-if (lambda (line)
                                (and (plusp (length line))
                                     (char= (char line 0) #\-)))
                              operations)))
    (when (or (not existed) (plusp insertions) (plusp deletions))
      (let* ((operation-vector (coerce operations 'vector))
             (count (length operation-vector))
             (changed-indices
               (loop for index below count
                     for line = (aref operation-vector index)
                     when (and (plusp (length line))
                               (member (char line 0) '(#\+ #\-)))
                       collect index))
             (old-before (make-array (1+ count) :initial-element 0))
             (new-before (make-array (1+ count) :initial-element 0))
             (header '())
             (body '())
             (emitted 0)
             (truncated nil))
        (loop for index below count
              for line = (aref operation-vector index)
              do (setf (aref old-before (1+ index))
                       (+ (aref old-before index)
                          (if (and (plusp (length line))
                                   (char= (char line 0) #\+))
                              0
                              1)))
                 (setf (aref new-before (1+ index))
                       (+ (aref new-before index)
                          (if (and (plusp (length line))
                                   (char= (char line 0) #\-))
                              0
                              1))))
        (push (if existed (format nil "--- a/~A" display-name) "--- /dev/null")
              header)
        (push (format nil "+++ b/~A" display-name) header)
        (when (null changed-indices)
          (push (format nil "@@ -~D,~D +~D,~D @@"
                        0 0
                        (if (plusp (length new-lines)) 1 0)
                        (length new-lines))
                body))
        (let ((index 0)
              (change-count (length changed-indices)))
          (loop while (< index change-count)
                do (let* ((first-change (nth index changed-indices))
                          (start (max 0 (- first-change 3)))
                          (end (min (1- count) (+ first-change 3))))
                     (incf index)
                     (loop while (< index change-count)
                           for next-change = (nth index changed-indices)
                           while (<= (- next-change 3) (1+ end))
                           do (setf end (min (1- count) (+ next-change 3)))
                              (incf index))
                     (let* ((hunk-old-start (aref old-before start))
                            (hunk-new-start (aref new-before start))
                            (old-count (- (aref old-before (1+ end))
                                          hunk-old-start))
                            (new-count (- (aref new-before (1+ end))
                                          hunk-new-start)))
                       (push (format nil "@@ -~D,~D +~D,~D @@"
                                     (if existed (1+ hunk-old-start) 0)
                                     old-count
                                     (if existed
                                         (1+ hunk-new-start)
                                         (if (zerop new-count) 0 1))
                                     new-count)
                             body))
                     (loop for op-index from start to end
                           for line = (aref operation-vector op-index)
                           do (if (>= emitted max-lines)
                                  (setf truncated t)
                                  (progn
                                    (push line body)
                                    (incf emitted)))))))
        (when truncated
          (push (format nil "... (~D more diff line~:P)"
                        (max 0 (- count emitted)))
                body))
        (list :path display-name
              :action (or action (if existed "updated" "created"))
              :insertions insertions
              :deletions deletions
              :stats (format nil "+~D -~D" insertions deletions)
              :lines (append (nreverse header) (nreverse body)))))))

;;;; write_file

(defun tool-write-file (arguments context)
  (declare (ignore context))
  (let* ((path (resolve-tool-path (string-argument arguments "path")))
         (content (string-argument arguments "content" :allow-empty t))
         (display-name (display-path path))
         (existed (not (null (probe-file path))))
         (old-content (when existed
                        (handler-case (read-text-file path)
                          (error () nil)))))
    (when (uiop:directory-exists-p path)
      (error 'tool-error :message (format nil "Expected a file path, got a directory: ~A"
                                          display-name)))
    (let* ((characters (write-text-file path content))
           (diff (make-file-diff old-content content display-name
                                 :existed (and existed old-content t)
                                 :action (if existed "updated" "created"))))
      (values (format nil "Wrote ~D characters to ~A."
                      characters display-name)
              t
              nil
              (list :diff diff)))))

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
         (let* ((updated (string-replace-all content old-string new-string))
                (display-name (display-path path))
                (diff (make-file-diff content updated display-name
                                      :existed t :action "edited")))
           (write-text-file path updated)
           (values (format nil "Replaced ~D occurrence~:P in ~A."
                           occurrences display-name)
                   t
                   nil
                   (list :diff diff))))))))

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
        (values text t
                (when (> count (length shown))
                  (format nil "Showing ~D of ~D matches." (length shown) count)))))))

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
           (values output t
                   (when truncated-p "Tool output truncated.")))
          (t
           (values (format nil "grep exited with code ~D~%~A"
                           exit-code output)
                   nil)))))))

;;;; plan / TODO tracking

(defun normalize-plan-status (value)
  (let ((status (string-downcase (trim-string (or value "pending")))))
    (cond
      ((member status '("completed" "complete" "done" "finished") :test #'string=)
       "completed")
      ((member status '("in_progress" "in-progress" "in progress" "active" "doing")
               :test #'string=)
       "in_progress")
      ((member status '("pending" "todo" "not_started" "not-started" "open")
               :test #'string=)
       "pending")
      (t
       (error 'tool-error
              :message (format nil "Unknown TODO status ~S; use pending, in_progress, or completed."
                               value))))))

(defun plan-todos-from-markdown (text)
  "Extract `- [ ] task`, `- [x] task`, and `- [~] task` lines from markdown."
  (loop for line in (split-lines (or text ""))
        for trimmed = (trim-string line)
        for marker = (and (>= (length trimmed) 5)
                          (member (char trimmed 0) '(#\- #\*) :test #'char=)
                          (member (char trimmed 1) '(#\Space #\Tab) :test #'char=)
                          (char= (char trimmed 2) #\[)
                          (char= (char trimmed 4) #\])
                          (char trimmed 3))
        when marker
          collect (let* ((status (cond
                                   ((member marker '(#\x #\X)) "completed")
                                   ((char= marker #\~) "in_progress")
                                   (t "pending")))
                         (content (trim-string (subseq trimmed 5)))
                         (content (if (and (string-prefix-p "~" content)
                                           (string-suffix-p "~" content)
                                           (> (length content) 1))
                                      (subseq content 1 (1- (length content)))
                                      content)))
                    (list :content content :status status))))

(defun parse-plan-todos (raw)
  (let ((items (cond
                 ((or (null raw) (eq raw :null)) nil)
                 ((vectorp raw) (coerce raw 'list))
                 ((listp raw) raw)
                 (t
                  (error 'tool-error
                         :message "argument \"todos\" must be an array.")))))
    (loop for item in items
          do (unless (hash-table-p item)
               (error 'tool-error
                      :message "Each TODO must be an object with content and status."))
          collect (let ((content (gethash "content" item))
                        (status (gethash "status" item)))
                    (unless (and (stringp content)
                                 (not (string-empty-p (trim-string content))))
                      (error 'tool-error
                             :message "Each TODO content must be a non-empty string."))
                    (list :content (trim-string content)
                          :status (normalize-plan-status
                                   (if (stringp status) status "pending")))))))

(defun plan-todos-markdown (todos)
  (with-output-to-string (out)
    (format out "## TODOs~%~%")
    (dolist (todo todos)
      (let ((status (getf todo :status))
            (content (getf todo :content)))
        (format out "- [~A] ~A~%"
                (cond
                  ((string= status "completed") "x")
                  ((string= status "in_progress") "~")
                  (t " "))
                (if (string= status "completed")
                    (concat "~" content "~")
                    content))))))

(defun plan-markdown-document (plan todos)
  (let* ((plan (and (stringp plan) (trim-string plan)))
         (has-plan (and plan (not (string-empty-p plan)))))
    (cond
      ((and has-plan todos)
       (concat plan
               (string #\Newline) (string #\Newline)
               (plan-todos-markdown todos)))
      (has-plan plan)
      (todos (concat "# Plan" (string #\Newline) (string #\Newline)
                     (plan-todos-markdown todos)))
      (t
       (error 'tool-error
              :message "update_plan needs a markdown plan or a todos array.")))))

(defun tool-update-plan (arguments context)
  (let* ((raw-plan (gethash "plan" arguments))
         (raw-todos (gethash "todos" arguments))
         (plan-text (cond
                      ((stringp raw-plan) raw-plan)
                      ((or (null raw-plan) (eq raw-plan :null)) nil)
                      (t
                       (error 'tool-error
                              :message "argument \"plan\" must be a string."))))
         (todos (if (or (null raw-todos) (eq raw-todos :null))
                    (if plan-text
                        (plan-todos-from-markdown plan-text)
                        nil)
                    (parse-plan-todos raw-todos)))
         (path-value (gethash "path" arguments))
         (path-string (cond
                        ((or (null path-value) (eq path-value :null)) "PLAN.md")
                        ((stringp path-value)
                         (unless (string-empty-p (trim-string path-value))
                           (trim-string path-value)))
                        (t
                         (error 'tool-error
                                :message "argument \"path\" must be a string."))))
         (document (plan-markdown-document plan-text todos))
         (path (resolve-tool-path (or path-string "PLAN.md"))))
    (write-text-file path document)
    (let ((ui (tool-context-ui context)))
      (when ui
        (ui-set-plan ui document todos :path (or path-string "PLAN.md"))))
    (let* ((completed (count-if (lambda (todo)
                                  (string= (getf todo :status) "completed"))
                                todos))
           (active (count-if (lambda (todo)
                               (string= (getf todo :status) "in_progress"))
                             todos))
           (pending (- (length todos) completed active)))
      (values
       (format nil "Plan written to ~A. TODOs: ~D completed, ~D in progress, ~D pending.~%~%~A"
               (or path-string "PLAN.md") completed active pending document)
       t))))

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

;;;; ask_user

(defun tool-ask-user (arguments context)
  (let* ((question (string-argument arguments "question"))
         (raw-options (gethash "options" arguments))
         (options
           (cond
             ((or (null raw-options) (eq raw-options :null))
              nil)
             ((vectorp raw-options)
              (loop for item across raw-options
                    do (unless (and (stringp item)
                                    (not (string-empty-p item)))
                         (error 'tool-error
                                :message "argument \"options\" entries must be non-empty strings."))
                    collect item))
             (t
              (error 'tool-error
                     :message "argument \"options\" must be an array of strings."))))
         (allow-custom (boolean-argument arguments "allow_custom" t))
         (secret (boolean-argument arguments "secret" nil))
         (ui (tool-context-ui context)))
    (cond
      ((null ui)
       (error 'tool-error :message "ask_user requires an interactive UI."))
      ((and (ui-fullscreen-p ui) (ui-raw-mode-p ui))
       (let ((answer (ui-ask-user ui question
                                  :options options
                                  :allow-custom allow-custom
                                  :secret secret)))
         (if (stringp answer)
             (values answer t)
             (values "User cancelled the question." nil))))
      ((interactive-stream-p *standard-input*)
       (let ((line (ui-read-line ui :prompt (format nil "~A: " question))))
         (if (or (null line) (eq line :eof))
             (values "User cancelled the question." nil)
             (values line t))))
      (t
       (error 'tool-error
              :message "ask_user requires an interactive terminal.")))))

;;;; Search and fetch

(defun search-endpoint ()
  (let ((override (uiop:getenv "COMMON_HARNESS_SEARCH_URL")))
    (if (and override (not (string-empty-p override)))
        override
        "https://html.duckduckgo.com/html/")))

(defun search-request-url (query)
  (let* ((endpoint (search-endpoint))
         (encoded (url-encode query)))
    (cond
      ((search "{query}" endpoint)
       (string-replace-all endpoint "{query}" encoded))
      ((search "?" endpoint)
       (concat endpoint "&q=" encoded))
      (t (concat endpoint "?q=" encoded)))))

(defun decode-search-url (href)
  (let ((url (html-unescape (trim-string href))))
    (cond
      ((search "uddg=" url)
       (let* ((start (+ (search "uddg=" url) 5))
              (end (or (position #\& url :start start) (length url))))
         (url-decode (subseq url start end))))
      ((string-prefix-p "//" url) (concat "https:" url))
      (t url))))

(defun extract-attribute (tag name)
  (let* ((lower (string-downcase tag))
         (needle (concat name "=\""))
         (position (search needle lower)))
    (when position
      (let* ((start (+ position (length needle)))
             (end (position #\" tag :start start)))
        (and end (subseq tag start end))))))

(defun html-search-results (html limit)
  (let ((results '())
        (seen (make-hash-table :test 'equal))
        (position 0)
        (length (length html)))
    (loop while (and (< (length results) limit) (< position length))
          do (let ((marker (search "result__a" html :start2 position :test #'char-equal)))
               (unless marker (return))
               (let* ((anchor-start (or (search "<a" html :end2 marker :from-end t) 0))
                      (tag-end (position #\> html :start marker))
                      (tag (and tag-end (subseq html anchor-start tag-end)))
                      (href (and tag (extract-attribute tag "href")))
                      (title-end (and tag-end (search "</a>" html :start2 (1+ tag-end))))
                      (title (if (and tag-end title-end)
                                 (trim-string
                                  (html-to-text (subseq html (1+ tag-end) title-end)))
                                 ""))
                      (snippet-marker (search "result__snippet" html
                                               :start2 (or title-end (1+ marker))
                                               :end2 (min length (+ (or title-end 0) 3000))
                                               :test #'char-equal))
                      (snippet-tag-end (and snippet-marker
                                            (position #\> html :start snippet-marker)))
                      (snippet-end (and snippet-tag-end
                                        (or (search "</a>" html :start2 snippet-tag-end)
                                            (search "</div>" html :start2 snippet-tag-end)
                                            (min length (+ snippet-tag-end 600)))))
                      (snippet (if (and snippet-tag-end snippet-end)
                                   (trim-string
                                    (html-to-text (subseq html (1+ snippet-tag-end)
                                                          snippet-end)))
                                   ""))
                      (url (and href (decode-search-url href))))
                 (when (and url (not (string-empty-p url))
                            (not (string-prefix-p "javascript:" url))
                            (not (gethash url seen)))
                   (setf (gethash url seen) t)
                   (push (list :title (if (string-empty-p title) url title)
                               :url url
                               :snippet snippet)
                         results))
                 (setf position (if title-end (1+ title-end) (1+ marker)))
                 (when (> (length results) (* limit 4))
                   (return)))))
    (nreverse (if (> (length results) limit)
                  (subseq results 0 limit)
                  results))))

(defun json-search-results (value limit)
  (let ((items (cond
                 ((vectorp value) value)
                 ((hash-table-p value)
                  (or (let ((v (jget value "results")))
                        (and (vectorp v) v))
                      (let ((v (jget value "items")))
                        (and (vectorp v) v))
                      (let ((v (jget value "data")))
                        (and (vectorp v) v))))
                 (t nil))))
    (loop for item across (or items #())
          for index from 0
          while (< index limit)
          when (hash-table-p item)
            collect (list :title (or (let ((v (jget item "title"))) (and (stringp v) v)) "")
                          :url (or (let ((v (or (jget item "url")
                                                (jget item "link")
                                                (jget item "href"))))
                                     (and (stringp v) v))
                                   "")
                          :snippet (or (let ((v (or (jget item "snippet")
                                                    (jget item "description")
                                                    (jget item "summary"))))
                                         (and (stringp v) v))
                                       "")))))

(defun format-search-results (results)
  (if (null results)
      "No search results."
      (with-output-to-string (out)
        (loop for result in results
              for index from 1
              do (format out "~D. ~A~%~@[   ~A~%~]~@[   ~A~%~]"
                         index
                         (or (getf result :title) "")
                         (let ((url (getf result :url)))
                           (and url (not (string-empty-p url)) url))
                         (let ((snippet (getf result :snippet)))
                           (and snippet (not (string-empty-p snippet)) snippet)))))))

(defun tool-web-search (arguments context)
  (declare (ignore context))
  (let* ((query (string-argument arguments "query"))
         (limit (integer-argument arguments "limit" 5 1 10))
         (url (search-request-url query))
         (text (http-get-text url
                              (list (cons "User-Agent" *user-agent*)
                                    (cons "Accept"
                                          "text/html,application/json;q=0.9,*/*;q=0.8"))
                              :idle-timeout 30 :max-time 45)))
    (let* ((trimmed (trim-string text))
           (results
             (if (and (plusp (length trimmed))
                      (or (char= (char trimmed 0) #\{)
                          (char= (char trimmed 0) #\[)))
                 (handler-case
                     (let* ((value (parse-json trimmed))
                            (formatted (if (hash-table-p value)
                                           (or (jget value "results")
                                               (jget value "items")
                                               (jget value "data")
                                               value)
                                           value)))
                       (if (and (vectorp formatted)
                                (plusp (length formatted)))
                           (json-search-results formatted limit)
                           (json-search-results value limit)))
                   (json-error () (html-search-results text limit)))
                 (html-search-results text limit))))
      (values (format-search-results results) t))))

(defun tool-web-fetch (arguments context)
  (declare (ignore context))
  (let* ((url (trim-string (string-argument arguments "url")))
         (max-chars (integer-argument arguments "max_chars" 12000 500 200000)))
    (unless (or (string-prefix-p "http://" url :test #'char-equal)
                (string-prefix-p "https://" url :test #'char-equal))
      (error 'tool-error :message "URL must start with http:// or https://."))
    (let* ((text (http-get-text
                  url
                  (list (cons "User-Agent" *user-agent*)
                        (cons "Accept" "text/html,application/xhtml+xml,text/plain,application/json,*/*"))
                  :idle-timeout 30 :max-time 45 :max-bytes 3000000))
           (trimmed (trim-string text))
           (lower (string-downcase (subseq trimmed 0 (min 512 (length trimmed)))))
           (content (if (or (search "<html" lower)
                            (search "<!doctype" lower)
                            (search "<body" lower)
                            (and (plusp (length trimmed))
                                 (char= (char trimmed 0) #\<)))
                        (html-to-text trimmed)
                        trimmed))
           (overflow (> (length content) max-chars))
           (clipped (if overflow (subseq content 0 max-chars) content)))
      (values (if (string-empty-p (trim-string clipped))
                  "(empty response)"
                  clipped)
              t
              (when overflow "Fetched page truncated.")))))

;;;; File parsing, PDF extraction, and OCR

(defun lower-extension (path)
  (string-downcase (or (pathname-type path) "")))

(defun file-magic-prefix-p (path prefix-length predicate)
  (with-open-file (stream path :direction :input
                          :element-type '(unsigned-byte 8)
                          :if-does-not-exist nil)
    (when stream
      (let ((buffer (make-array prefix-length :element-type '(unsigned-byte 8)
                                :initial-element 0))
            (count 0))
        (setf count (read-sequence buffer stream))
        (funcall predicate buffer count)))))

(defun file-starts-with-bytes (path bytes)
  (file-magic-prefix-p
   path (length bytes)
   (lambda (buffer count)
     (and (>= count (length bytes))
          (loop for index below (length bytes)
                always (= (aref buffer index) (aref bytes index)))))))

(defun image-extension-p (extension)
  (member extension '("png" "jpg" "jpeg" "gif" "bmp" "tif" "tiff" "webp")
          :test #'string=))

(defun image-mime-type (path)
  (let ((extension (lower-extension path)))
    (cond
      ((member extension '("jpg" "jpeg") :test #'string=) "image/jpeg")
      ((string= extension "png") "image/png")
      ((string= extension "gif") "image/gif")
      ((string= extension "bmp") "image/bmp")
      ((member extension '("tif" "tiff") :test #'string=) "image/tiff")
      ((string= extension "webp") "image/webp")
      (t "application/octet-stream"))))

(defun ocr-with-provider (context path &key prompt)
  (let* ((settings (tool-context-settings context))
         (provider (settings-provider settings))
         (model (or (provider-ocr-model provider) (settings-model settings)))
         (image-data (base64-encode-file path))
         (mime (image-mime-type path))
         (request-prompt (or prompt
                             "Extract all text from this image (OCR). Return only the extracted text."))
         (api (provider-api provider))
         (headers (provider-auth-headers provider
                                         :accept "application/json"
                                         :content-type "application/json")))
    (cond
      ((string= api "openai")
       (let* ((body (jobj "model" model
                          "stream" :false
                          "messages"
                          (jarr
                           (jobj "role" "user"
                                 "content"
                                 (jarr
                                  (jobj "type" "text" "text" request-prompt)
                                  (jobj "type" "image_url"
                                        "image_url"
                                        (jobj "url"
                                              (concat "data:" mime ";base64,"
                                                      image-data))))))))
              (response (post-json-value
                         (request-url provider)
                         (encode-json body)
                         headers
                         :idle-timeout (settings-http-idle-timeout settings)))
              (choices (and (hash-table-p response) (jget response "choices"))))
         (when (and (hash-table-p response) (error-object-message response))
           (error 'provider-error :message (error-object-message response)))
         (unless (and (vectorp choices) (plusp (length choices)))
           (error 'provider-error :message "OCR response did not include choices."))
         (let* ((message (jget (aref choices 0) "message"))
                (content (and (hash-table-p message) (jget message "content"))))
           (cond
             ((stringp content) content)
             ((vectorp content)
              (with-output-to-string (out)
                (loop for part across content
                      for text = (and (hash-table-p part)
                                      (let ((value (jget part "text")))
                                        (and (stringp value) value)))
                      do (when text (write-string text out)))))
             (t (error 'provider-error :message "OCR response did not include text."))))))
      ((string= api "anthropic")
       (let* ((body (jobj "model" model
                          "max_tokens" (min 4096 (max 512 (settings-max-tokens settings)))
                          "messages"
                          (jarr
                           (jobj "role" "user"
                                 "content"
                                 (jarr
                                  (jobj "type" "image"
                                        "source"
                                        (jobj "type" "base64"
                                              "media_type" mime
                                              "data" image-data))
                                  (jobj "type" "text" "text" request-prompt))))))
              (response (post-json-value
                         (request-url provider)
                         (encode-json body)
                         headers
                         :idle-timeout (settings-http-idle-timeout settings)))
              (content (and (hash-table-p response) (jget response "content"))))
         (when (and (hash-table-p response) (error-object-message response))
           (error 'provider-error :message (error-object-message response)))
         (unless (vectorp content)
           (error 'provider-error :message "OCR response did not include content."))
         (with-output-to-string (out)
           (loop for block across content
                 when (and (hash-table-p block)
                           (equal (jget block "type") "text"))
                   do (let ((text (jget block "text")))
                        (when (stringp text) (write-string text out)))))))
      (t
       (error 'provider-error
              :message (format nil "Provider ~A does not support OCR requests."
                               (provider-label provider)))))))

(defun tesseract-output (path)
  (let ((tesseract (find-executable "tesseract")))
    (unless tesseract
      (error 'tool-error
             :message "OCR requires a model with the ocr capability or the tesseract executable."))
    (multiple-value-bind (output exit-code)
        (run-captured-command
         (list (uiop:native-namestring tesseract) (uiop:native-namestring path) "stdout")
         :timeout 90 :output-limit 200000)
      (unless (zerop exit-code)
        (error 'tool-error
               :message (format nil "tesseract failed (exit ~D): ~A"
                                exit-code (trim-string output))))
      (trim-string output))))

(defun ocr-image-text (context path &key prompt)
  (let ((settings (tool-context-settings context)))
    (cond
      ((model-capability-p settings :ocr)
       (handler-case
           (ocr-with-provider context path :prompt prompt)
         (provider-error (condition)
           (if (find-executable "tesseract")
               (tesseract-output path)
               (error condition)))))
      ((find-executable "tesseract")
       (tesseract-output path))
      (t
       (error 'tool-error
              :message "OCR is not available for this model; enable the ocr capability or install tesseract.")))))

(defun tool-ocr-image (arguments context)
  (let* ((path (resolve-tool-path (string-argument arguments "path")))
         (prompt (string-argument arguments "prompt" :required nil)))
    (unless (probe-file path)
      (error 'tool-error :message (format nil "Image does not exist: ~A" path)))
    (when (uiop:directory-exists-p path)
      (error 'tool-error :message (format nil "Expected an image file, got a directory: ~A" path)))
    (unless (image-extension-p (lower-extension path))
      (error 'tool-error
             :message (format nil "Unsupported image type: ~A" (display-path path))))
    (values (trim-string (ocr-image-text context path :prompt prompt)) t)))

(defun strip-simple-tags (text)
  (html-to-text text))

(defun xml-to-text (xml)
  (let ((text (or xml "")))
    (setf text (string-replace-all text "</w:p>" (string #\Newline))
          text (string-replace-all text "<w:tab/>" (string #\Tab))
          text (string-replace-all text "<w:br/>" (string #\Newline))
          text (string-replace-all text "</a:p>" (string #\Newline))
          text (string-replace-all text "</text:p>" (string #\Newline))
          text (string-replace-all text "</row>" (string #\Newline))
          text (string-replace-all text "</c>" (string #\Tab)))
    (html-to-text text)))

(defun extract-xml-element-values (xml tag)
  (let* ((open (concat "<" tag))
         (close (concat "</" tag ">"))
         (position 0)
         (values '()))
    (loop
      (let ((start (search open xml :start2 position :test #'char-equal)))
        (unless start (return))
        (let* ((tag-end (position #\> xml :start start))
               (end (and tag-end (search close xml :start2 (1+ tag-end)
                                         :test #'char-equal))))
          (unless (and tag-end end) (return))
          (push (html-unescape (subseq xml (1+ tag-end) end)) values)
          (setf position (+ end (length close))))))
    (nreverse values)))

(defun parse-pdf-text (path)
  (let ((pdftotext (find-executable "pdftotext")))
    (when pdftotext
      (multiple-value-bind (output exit-code)
          (run-captured-command
           (list (uiop:native-namestring pdftotext) "-q" "-layout"
                 (uiop:native-namestring path) "-")
           :timeout 45 :output-limit 500000)
        (when (and (zerop exit-code)
                   (not (string-empty-p (trim-string output))))
          (return-from parse-pdf-text (trim-string output)))))
    ;; Fallback for simple uncompressed PDFs: extract literal strings in text objects.
    (let* ((raw (with-open-file (stream path :direction :input
                                        :element-type 'character
                                        :external-format :latin-1)
                  (let ((buffer (make-string (file-length stream))))
                    (read-sequence buffer stream)
                    buffer)))
           (length (length raw))
           (texts '()))
      (loop with index = 0
            while (< index length)
            for character = (char raw index)
            do (cond
                 ((char= character #\()
                  (let ((depth 1)
                        (out (make-string-output-stream))
                        (cursor (1+ index))
                        (escaped nil))
                    (loop while (and (< cursor length) (plusp depth))
                          for next = (char raw cursor)
                          do (cond
                               (escaped
                                (write-char
                                 (case next
                                   (#\n #\Newline)
                                   (#\r #\Return)
                                   (#\t #\Tab)
                                   (#\b #\Backspace)
                                   (#\f #\Page)
                                   (#\( #\()
                                   (#\) #\))
                                   (#\\ #\\)
                                   (t next))
                                 out)
                                (setf escaped nil))
                               ((char= next #\\)
                                (setf escaped t))
                               ((char= next #\()
                                (incf depth)
                                (write-char next out))
                               ((char= next #\))
                                (decf depth)
                                (unless (zerop depth) (write-char next out)))
                               (t (write-char next out)))
                             (incf cursor))
                    (let ((piece (trim-string (get-output-stream-string out))))
                      (when (and (> (length piece) 1)
                                 (every (lambda (c)
                                          (or (graphic-char-p c) (member c '(#\Space #\Tab #\Newline))))
                                        piece))
                        (push piece texts)))
                    (setf index cursor)))
                 (t (incf index))))
      (if texts
          (format nil "~{~A~^ ~}" (nreverse texts))
          (error 'tool-error
                 :message "Could not extract text from PDF; install pdftotext for full support.")))))

(defun extract-zip-archive (archive destination)
  (let ((archive-name (uiop:native-namestring archive))
        (destination-name (uiop:native-namestring destination)))
    (labels ((run (argv)
               (multiple-value-bind (output exit-code)
                   (run-captured-command argv :timeout 120 :output-limit 8000)
                 (when (zerop exit-code)
                   (return-from extract-zip-archive t))
                 (error 'tool-error
                        :message (format nil "Archive extraction failed (exit ~D): ~A"
                                         exit-code (trim-string output))))))
      (let ((unzip (find-executable "unzip")))
        (when unzip
          (run (list (uiop:native-namestring unzip) "-o" archive-name
                     "-d" destination-name))))
      (let ((powershell (powershell-program)))
        (when powershell
          (run (list (uiop:native-namestring powershell)
                     "-NoLogo" "-NoProfile" "-Command"
                     (format nil "Expand-Archive -Force -LiteralPath '~A' -DestinationPath '~A'"
                             (string-replace-all archive-name "'" "''")
                             (string-replace-all destination-name "'" "''"))))))
      (error 'tool-error
             :message "unzip or PowerShell is required to extract office documents."))))

(defun call-with-extracted-archive (archive function)
  (let ((directory
          (merge-pathnames
           (format nil "common-harness-doc-~D-~D/"
                   (get-universal-time) (random 1000000))
           (runtime-temporary-directory))))
    (ensure-directories-exist directory)
    (unwind-protect
         (progn
           (extract-zip-archive archive directory)
           (funcall function directory))
      (ignore-errors
        (uiop:delete-directory-tree directory :validate t :if-does-not-exist :ignore)))))

(defun read-file-if-exists (path)
  (when (probe-file path)
    (uiop:read-file-string path :external-format :utf-8)))

(defun sorted-directory-files (directory)
  (sort (copy-list (ignore-errors (uiop:directory-files directory)))
        #'string< :key #'namestring))

(defun docx-text (path)
  (call-with-extracted-archive
   path
   (lambda (directory)
     (let ((xml (read-file-if-exists
                 (merge-pathnames "word/document.xml" directory))))
       (unless xml
         (error 'tool-error :message "DOCX archive does not contain word/document.xml."))
       (xml-to-text xml)))))

(defun xlsx-text (path)
  (call-with-extracted-archive
   path
   (lambda (directory)
     (let* ((shared-xml (read-file-if-exists
                         (merge-pathnames "xl/sharedStrings.xml" directory)))
            (shared (if shared-xml
                        (coerce (extract-xml-element-values shared-xml "t") 'vector)
                        #()))
            (sheet-files (sorted-directory-files
                          (merge-pathnames "xl/worksheets/" directory)))
            (rows '()))
       (dolist (sheet sheet-files)
         (let ((xml (read-file-if-exists sheet)))
           (when xml
             (loop with position = 0
                   for row-start = (search "<row" xml :start2 position :test #'char-equal)
                   while row-start
                   do (let* ((row-end-tag (search "</row>" xml :start2 row-start
                                                  :test #'char-equal))
                             (row-end (or row-end-tag (length xml)))
                             (row-xml (subseq xml row-start row-end))
                             (cells '()))
                        (loop with cell-position = 0
                              for cell-start = (search "<c" row-xml :start2 cell-position
                                                       :test #'char-equal)
                              while cell-start
                              do (let* ((cell-tag-end (position #\> row-xml :start cell-start))
                                        (cell-tag (and cell-tag-end (subseq row-xml cell-start cell-tag-end)))
                                        (cell-end (and cell-tag-end
                                                       (or (search "</c>" row-xml :start2 cell-tag-end
                                                                   :test #'char-equal)
                                                           (length row-xml))))
                                        (cell-body (and cell-tag-end cell-end
                                                        (subseq row-xml (1+ cell-tag-end) cell-end)))
                                        (cell-type (and cell-tag (extract-attribute cell-tag "t")))
                                        (value (cond
                                                 ((and cell-body (search "<v>" cell-body))
                                                  (let* ((start (+ (search "<v>" cell-body) 3))
                                                         (end (or (search "</v>" cell-body :start2 start)
                                                                  (length cell-body))))
                                                    (html-unescape (subseq cell-body start end))))
                                                 ((and cell-body (search "<is>" cell-body))
                                                  (let ((values (extract-xml-element-values cell-body "t")))
                                                    (apply #'concat values)))
                                                 (t "")))
                                        (formatted
                                          (if (and cell-type (string= cell-type "s")
                                                   (plusp (length value)))
                                              (let ((index (ignore-errors (parse-integer (trim-string value)))))
                                                (if (and index (< index (length shared)))
                                                    (aref shared index)
                                                    value))
                                              value)))
                                   (push formatted cells)
                                   (setf cell-position (or cell-end (1+ cell-start)))))
                        (push (format nil "~{~A~^~C~}" (nreverse cells) #\Tab) rows)
                        (setf position (or row-end-tag (length xml))))))))
       (if rows
           (format nil "~{~A~^~%~}" (nreverse rows))
           "")))))

(defun pptx-text (path)
  (call-with-extracted-archive
   path
   (lambda (directory)
     (let ((slides (sorted-directory-files
                    (merge-pathnames "ppt/slides/" directory)))
           (texts '()))
       (dolist (slide slides)
         (when (search "slide" (file-namestring slide) :test #'char-equal)
           (let ((xml (read-file-if-exists slide)))
             (when xml
               (push (join-lines (extract-xml-element-values xml "a:t")) texts)))))
       (join-lines (nreverse texts))))))

(defun rtf-text (path)
  (let* ((raw (uiop:read-file-string path :external-format :latin-1))
         (length (length raw))
         (out (make-string-output-stream)))
    (loop with index = 0
          while (< index length)
          for character = (char raw index)
          do (cond
               ((char= character #\\)
                (let ((next (and (< (1+ index) length) (char raw (1+ index)))))
                  (cond
                    ((null next) (incf index))
                    ((char= next #\')
                     (let* ((hex (and (< (+ index 3) length)
                                      (subseq raw (+ index 2) (+ index 4))))
                            (code (and hex (ignore-errors (parse-integer hex :radix 16)))))
                       (when code (write-char (code-char code) out))
                       (incf index 4)))
                    ((alpha-char-p next)
                     (let* ((end (loop for cursor from (1+ index)
                                       while (and (< cursor length)
                                                  (alpha-char-p (char raw cursor)))
                                       finally (return cursor)))
                            (word (subseq raw (1+ index) end)))
                       (cond
                         ((string= word "par") (write-char #\Newline out))
                         ((string= word "tab") (write-char #\Tab out))
                         ((member word '("fonttbl" "colortbl" "stylesheet" "info" "pict")
                                  :test #'string=)
                          (setf end (length raw))))
                       (setf index end)))
                    (t (incf index 2)))))
               ((or (char= character #\{) (char= character #\}))
                (incf index))
               (t
                (write-char character out)
                (incf index))))
    (trim-string (get-output-stream-string out))))

(defun binary-file-p (path)
  (with-open-file (stream path :direction :input
                          :element-type '(unsigned-byte 8)
                          :if-does-not-exist nil)
    (when stream
      (let* ((buffer (make-array 4096 :element-type '(unsigned-byte 8)))
             (count (read-sequence buffer stream)))
        (loop for index below count
              when (zerop (aref buffer index))
                return t)))))

(defun parse-file-text (context path)
  (let* ((extension (lower-extension path))
         (size (with-open-file (stream path :element-type '(unsigned-byte 8))
                 (file-length stream))))
    (when (> size (* 50 1024 1024))
      (error 'tool-error :message (format nil "File is larger than 50 MiB: ~A" path)))
    (cond
      ((image-extension-p extension)
       (ocr-image-text context path))
      ((string= extension "pdf")
       (parse-pdf-text path))
      ((string= extension "docx")
       (docx-text path))
      ((string= extension "xlsx")
       (xlsx-text path))
      ((string= extension "pptx")
       (pptx-text path))
      ((string= extension "rtf")
       (rtf-text path))
      ((member extension '("html" "htm" "xhtml") :test #'string=)
       (html-to-text (uiop:read-file-string path :external-format :utf-8)))
      ((member extension '("xml" "svg") :test #'string=)
       (xml-to-text (uiop:read-file-string path :external-format :utf-8)))
      ((string= extension "epub")
       (call-with-extracted-archive
        path
        (lambda (directory)
          (let ((files '()))
            (labels ((walk (dir)
                       (dolist (file (sorted-directory-files dir))
                         (when (member (lower-extension file) '("xhtml" "html" "htm")
                                       :test #'string=)
                           (push file files)))
                       (dolist (sub (sort (copy-list (ignore-errors (uiop:subdirectories dir)))
                                          #'string< :key #'namestring))
                         (walk sub))))
              (walk directory))
            (join-lines
             (loop for file in (nreverse files)
                   collect (html-to-text
                            (uiop:read-file-string file :external-format :utf-8))))))))
      (t
       (let* ((pdf-magic (file-starts-with-bytes path (vector #x25 #x50 #x44 #x46 #x2D)))
              (png-magic (file-starts-with-bytes path (vector #x89 #x50 #x4E #x47)))
              (jpg-magic (file-starts-with-bytes path (vector #xFF #xD8 #xFF))))
         (cond
           (pdf-magic (parse-pdf-text path))
           ((or png-magic jpg-magic)
            (ocr-image-text context path))
           ((binary-file-p path)
            (error 'tool-error
                   :message (format nil "Unsupported binary file format: ~A" (display-path path))))
           (t
            (uiop:read-file-string path :external-format :utf-8))))))))

(defun tool-parse-file (arguments context)
  (let* ((path (resolve-tool-path (string-argument arguments "path")))
         (max-chars (integer-argument arguments "max_chars" 30000 500 200000)))
    (unless (probe-file path)
      (error 'tool-error :message (format nil "File does not exist: ~A" path)))
    (when (uiop:directory-exists-p path)
      (error 'tool-error :message (format nil "Expected a file, got a directory: ~A" path)))
    (let* ((content (parse-file-text context path))
           (trimmed (string-right-trim (list #\Newline #\Return) content))
           (overflow (> (length trimmed) max-chars))
           (clipped (if overflow (subseq trimmed 0 max-chars) trimmed)))
      (values (if (string-empty-p clipped)
                  (format nil "(no extractable text in ~A)" (display-path path))
                  clipped)
              t
              (when overflow "Parsed file output truncated.")))))

;;;; ASR and TTS

(defun provider-audio-url (provider endpoint)
  (unless (string= (provider-api provider) "openai")
    (error 'tool-error
           :message (format nil "Provider ~A does not expose an OpenAI-compatible audio endpoint."
                            (provider-label provider))))
  (let ((base (string-right-trim "/" (provider-base-url provider))))
    (when (string-suffix-p "/chat/completions" base)
      (setf base (subseq base 0 (- (length base) (length "/chat/completions")))))
    (concat base "/audio/" endpoint)))

(defun tool-transcribe-audio (arguments context)
  (let* ((settings (tool-context-settings context))
         (provider (settings-provider settings))
         (path (resolve-tool-path (string-argument arguments "path")))
         (language (string-argument arguments "language" :required nil))
         (prompt (string-argument arguments "prompt" :required nil))
         (model (or (provider-asr-model provider) "whisper-1")))
    (unless (probe-file path)
      (error 'tool-error :message (format nil "Audio file does not exist: ~A" path)))
    (when (uiop:directory-exists-p path)
      (error 'tool-error :message (format nil "Expected an audio file, got a directory: ~A" path)))
    (let* ((fields (append (list (cons "model" model)
                                 (cons "response_format" "json"))
                           (when language (list (cons "language" language)))
                           (when prompt (list (cons "prompt" prompt)))))
           (response
             (post-multipart-json
              (provider-audio-url provider "transcriptions")
              fields
              (list (cons "file" path))
              (provider-auth-headers provider :accept "application/json")
              :idle-timeout (settings-http-idle-timeout settings)))
           (text (and (hash-table-p response) (jget response "text"))))
      (if (stringp text)
          (values text t)
          (error 'tool-error
                 :message "Transcription response did not include text.")))))

(defun tool-text-to-speech (arguments context)
  (let* ((settings (tool-context-settings context))
         (provider (settings-provider settings))
         (text (string-argument arguments "text"))
         (voice (or (string-argument arguments "voice" :required nil) "alloy"))
         (format-name (string-downcase
                       (or (string-argument arguments "format" :required nil) "mp3")))
         (path-argument (string-argument arguments "path" :required nil))
         (model (or (provider-tts-model provider) "tts-1")))
    (unless (member format-name '("mp3" "wav" "opus" "aac" "flac" "pcm")
                    :test #'string=)
      (error 'tool-error
             :message "Audio format must be mp3, wav, opus, aac, flac, or pcm."))
    (let* ((destination
             (if path-argument
                 (expand-path path-argument)
                 (merge-pathnames (format nil "speech.~A" format-name)
                                  (uiop:getcwd))))
           (body (jobj "model" model
                       "input" text
                       "voice" voice
                       "response_format" format-name)))
      (post-json-to-file
       (provider-audio-url provider "speech")
       (encode-json body)
       (provider-auth-headers provider
                              :accept "audio/*"
                              :content-type "application/json")
       destination
       :idle-timeout (settings-http-idle-timeout settings))
      (let ((size (with-open-file (stream destination :element-type '(unsigned-byte 8))
                    (file-length stream))))
        (values (format nil "Wrote ~D bytes of ~A audio to ~A."
                        size format-name (display-path destination))
                t)))))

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
    :name "update_plan"
    :description "Write a markdown plan file and update the right-hand TODO sidebar. Use this first when starting a task with a plan; mark finished TODOs completed so they render as ~done~."
    :parameters
    (object-schema
     (jobj "plan"
           (jobj "type" "string"
                 "description" "Markdown plan text. Written to PLAN.md together with the TODO checklist.")
           "todos"
           (jobj "type" "array"
                 "description" "Ordered task list shown in the TODO sidebar."
                 "items" (jobj "type" "object"
                               "properties"
                               (jobj "content" (jobj "type" "string"
                                                     "description" "Task description.")
                               "status" (jobj "type" "string"
                                              "enum" (jarr "pending" "in_progress" "completed")
                                              "description" "Task status."))
                               "required" (jarr "content" "status")))
           "path"
           (jobj "type" "string"
                 "description" "Plan markdown path (default PLAN.md)."))
     '())
    :handler #'tool-update-plan)
   (make-tool
    :name "skill"
    :description "Load a skill's complete SKILL.md instructions by name. Use this when a task matches one of the available skills."
    :parameters
    (object-schema
     (jobj "name" (jobj "type" "string"
                        "description" "Skill name from the available-skills list."))
     '("name"))
    :handler #'tool-skill)
   (make-tool
    :name "ask_user"
    :description "Ask the user a question and wait for their answer. Provide options for decisions; the user selects with Up/Down and may write their own answer. Set secret true for passwords or other hidden input."
    :parameters
    (object-schema
     (jobj "question" (jobj "type" "string"
                            "description" "Question shown to the user.")
           "options" (jobj "type" "array"
                           "description" "Optional selectable choices."
                           "items" (jobj "type" "string"))
           "allow_custom" (jobj "type" "boolean"
                                "description" "Allow writing a custom answer (default true).")
           "secret" (jobj "type" "boolean"
                          "description" "Mask typed input for passwords (default false)."))
     '("question"))
    :handler #'tool-ask-user)
   (make-tool
    :name "web_search"
    :capability :search
    :description "Search the web and return numbered result titles, URLs, and snippets."
    :parameters
    (object-schema
     (jobj "query" (jobj "type" "string"
                         "description" "Search query.")
           "limit" (jobj "type" "integer"
                         "minimum" 1
                         "maximum" 10
                         "description" "Maximum results to return (default 5)."))
     '("query"))
    :handler #'tool-web-search)
   (make-tool
    :name "web_fetch"
    :capability :fetch
    :description "Fetch a URL over HTTP(S) and return its extracted text, capped to max_chars."
    :parameters
    (object-schema
     (jobj "url" (jobj "type" "string"
                       "description" "http:// or https:// URL to fetch.")
           "max_chars" (jobj "type" "integer"
                             "minimum" 500
                             "maximum" 200000
                             "description" "Maximum characters to return (default 12000)."))
     '("url"))
    :handler #'tool-web-fetch)
   (make-tool
    :name "parse_file"
    :capability :file-parse
    :description "Extract text from text, HTML, XML, PDF, DOCX, XLSX, PPTX, EPUB, or RTF files. Images are OCR'd when supported."
    :parameters
    (object-schema
     (jobj "path" (jobj "type" "string"
                        "description" "File path, relative to the project or absolute.")
           "max_chars" (jobj "type" "integer"
                             "minimum" 500
                             "maximum" 200000
                             "description" "Maximum characters to return (default 30000)."))
     '("path"))
    :handler #'tool-parse-file)
   (make-tool
    :name "ocr_image"
    :capability :ocr
    :description "Extract text from an image using the active model's vision/OCR capability or tesseract when installed."
    :parameters
    (object-schema
     (jobj "path" (jobj "type" "string"
                        "description" "Image path, relative to the project or absolute.")
           "prompt" (jobj "type" "string"
                          "description" "Optional OCR instruction."))
     '("path"))
    :handler #'tool-ocr-image)
   (make-tool
    :name "transcribe_audio"
    :capability :asr
    :description "Transcribe an audio file to text using the provider's audio transcription endpoint."
    :parameters
    (object-schema
     (jobj "path" (jobj "type" "string"
                        "description" "Audio file path, relative to the project or absolute.")
           "language" (jobj "type" "string"
                            "description" "Optional language hint.")
           "prompt" (jobj "type" "string"
                          "description" "Optional transcription prompt."))
     '("path"))
    :handler #'tool-transcribe-audio)
   (make-tool
    :name "text_to_speech"
    :capability :tts
    :description "Synthesize speech from text using the provider's text-to-speech endpoint and save the audio file."
    :parameters
    (object-schema
     (jobj "text" (jobj "type" "string"
                        "description" "Text to speak.")
           "path" (jobj "type" "string"
                        "description" "Output audio path (default speech.<format>).")
           "voice" (jobj "type" "string"
                         "description" "Voice name (default alloy).")
           "format" (jobj "type" "string"
                          "enum" (jarr "mp3" "wav" "opus" "aac" "flac" "pcm")
                          "description" "Output audio format (default mp3)."))
     '("text"))
    :handler #'tool-text-to-speech)))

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
        (multiple-value-bind (output success warning metadata)
            (funcall (tool-handler tool) arguments context)
          (let* ((limit (settings-max-output-chars
                         (tool-context-settings context)))
                 (text (if (stringp output)
                           output
                           (format nil "~A" output)))
                 (overflow (> (length text) limit))
                 (clipped (if overflow (subseq text 0 limit) text))
                 (notice (or warning
                             (and overflow
                                  "Tool output truncated; warning kept out of model context."))))
            (values clipped success notice metadata)))
      (harness-interrupted (condition)
        (error condition))
      (tool-error (condition)
        (values (format nil "ERROR: ~A" (common-harness-error-message condition)) nil nil))
      (error (condition)
        (values (format nil "ERROR: ~A" condition) nil nil)))))
