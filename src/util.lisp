(in-package #:common-harness)

#+(and sbcl (not win32))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (require :sb-posix))

;;;; Conditions

(define-condition common-harness-error (error)
  ((message :initarg :message :reader common-harness-error-message))
  (:report (lambda (condition stream)
             (write-string (common-harness-error-message condition) stream))))

(define-condition provider-error (common-harness-error) ())
(define-condition tool-error (common-harness-error) ())
(define-condition settings-error (common-harness-error) ())
(define-condition harness-interrupted (common-harness-error) ())

;;;; Turn control: ESC/F5 handling shared by the TUI watcher, HTTP transport,
;;;; and command runner. Flags are reset at the start of each turn.
(defvar *interrupt-requested* nil)
(defvar *retry-requested* nil)
(defvar *watcher-paused* nil)
(defvar *active-subprocess* nil)
(defvar *pending-input-chars* nil)

(defun queue-input-char (character)
  (setf *pending-input-chars*
        (append *pending-input-chars* (list character)))
  character)

(defun dequeue-input-char ()
  (pop *pending-input-chars*))

(defun clear-pending-input ()
  (setf *pending-input-chars* nil))

(defun interrupt-requested-p ()
  (not (null *interrupt-requested*)))

(defun request-turn-interrupt ()
  (setf *interrupt-requested* t))

(defun request-turn-retry ()
  (setf *retry-requested* t))

(defun reset-turn-control ()
  (setf *interrupt-requested* nil
        *retry-requested* nil))

(defun check-turn-interrupt ()
  (when *interrupt-requested*
    (error 'harness-interrupted :message "Interrupted.")))

(defun register-active-subprocess (process)
  (setf *active-subprocess* process))

(defun unregister-active-subprocess ()
  (setf *active-subprocess* nil))

(defun terminate-active-subprocess ()
  (let ((process *active-subprocess*))
    (when process
      (ignore-errors (uiop:terminate-process process :urgent t)))))

(define-condition json-error (common-harness-error)
  ((position :initarg :position :reader json-error-position)))

;;;; Strings

(defun concat (&rest strings)
  (apply #'concatenate 'string strings))

(defun string-empty-p (string)
  (or (null string) (zerop (length string))))

(defun string-prefix-p (prefix string &key (test #'char=))
  (let ((prefix-length (length prefix)))
    (and (<= prefix-length (length string))
         (loop for index below prefix-length
               always (funcall test (char prefix index) (char string index))))))

(defun string-suffix-p (suffix string &key (test #'char=))
  (let ((suffix-length (length suffix))
        (string-length (length string)))
    (and (<= suffix-length string-length)
         (loop for suffix-index below suffix-length
               for string-index from (- string-length suffix-length)
               always (funcall test (char suffix suffix-index)
                               (char string string-index))))))

(defun trim-string (string)
  (string-trim '(#\Space #\Tab #\Newline #\Return) string))

(defun split-string (string delimiter)
  (let ((parts '())
        (start 0))
    (loop for index from 0 below (length string)
          when (char= (char string index) delimiter)
            do (push (subseq string start index) parts)
               (setf start (1+ index)))
    (push (subseq string start) parts)
    (nreverse parts)))

(defun split-lines (string)
  "Split on newlines. A trailing newline yields a final empty line."
  (let ((lines '())
        (start 0))
    (loop for index from 0 below (length string)
          when (char= (char string index) #\Newline)
            do (let ((end (if (and (> index start)
                                   (char= (char string (1- index)) #\Return))
                              (1- index)
                              index)))
                 (push (subseq string start end) lines))
               (setf start (1+ index)))
    (push (subseq string start) lines)
    (nreverse lines)))

(defun join-lines (lines)
  (format nil "~{~A~^~%~}" lines))

(defun string-replace-all (string old new)
  (when (string-empty-p old)
    (error "Cannot replace an empty string."))
  (with-output-to-string (out)
    (loop with start = 0
          for position = (search old string :start2 start)
          do (write-string string out :start start :end (or position (length string)))
          while position
          do (write-string new out)
             (setf start (+ position (length old))))))

(defun first-line (string)
  (let ((position (position #\Newline string)))
    (if position (subseq string 0 position) string)))

(defun truncate-string (string limit &optional (note "... [truncated]"))
  (if (<= (length string) limit)
      string
      (concat (subseq string 0 (max 0 (- limit (length note)))) note)))

(defun strip-ansi (string)
  "Drop ESC sequences and non-printing control characters, keeping newline and tab."
  (let ((length (length string)))
    (with-output-to-string (out)
      (loop with index = 0
            while (< index length)
            for character = (char string index)
            do (cond
                 ((char= character #\Escape)
                  (incf index)
                  (when (and (< index length)
                             (char= (char string index) #\[))
                    (incf index)
                    (loop while (< index length)
                          for next = (char string index)
                          do (incf index)
                          until (<= #x40 (char-code next) #x7E))))
                 ((char= character #\Return)
                  (incf index))
                 ((or (char= character #\Newline)
                      (char= character #\Tab))
                  (write-char character out)
                  (incf index))
                 ((or (< (char-code character) 32)
                      (= (char-code character) 127))
                  (write-char #\? out)
                  (incf index))
                 (t
                  (write-char character out)
                  (incf index)))))))

(defun sanitize-label (label &key (max-length 40))
  (let* ((cleaned (strip-ansi label))
         (cleaned (substitute #\Space #\Tab cleaned))
         (cleaned (substitute #\Space #\Newline cleaned))
         (cleaned (trim-string cleaned)))
    (when (string-empty-p cleaned)
      (error 'common-harness-error :message "Identity label cannot be empty."))
    (subseq cleaned 0 (min (length cleaned) max-length))))

;;;; Environment and paths

(defun getenv-any (names)
  (loop for name in names
        for value = (uiop:getenv name)
        when (and value (not (string-empty-p value)))
          return value))

(defun expand-path (path &optional (defaults (uiop:getcwd)))
  (let* ((raw (if (pathnamep path) path (string path)))
         (parsed
           (cond
             ((pathnamep raw) raw)
             ((string= raw "~") (user-homedir-pathname))
             ((string-prefix-p "~/" raw)
              (merge-pathnames (subseq raw 2) (user-homedir-pathname)))
             ((string-prefix-p "~\\" raw)
              (merge-pathnames (subseq raw 2) (user-homedir-pathname)))
             (t (uiop:parse-native-namestring raw)))))
    (uiop:merge-pathnames* parsed defaults)))

(defun expand-directory (path)
  (uiop:ensure-directory-pathname (expand-path path)))

(defun ensure-parent-directories (path)
  (ensure-directories-exist path))

(defun protect-file (path)
  "Best effort 0600 for files that may contain prompts, headers, or settings.
On Windows, ACL inheritance is left to the OS."
  #+(and sbcl (not win32))
  (ignore-errors
    (sb-posix:chmod (uiop:native-namestring path) #o600))
  path)

(defun read-text-file (path)
  (let ((text (uiop:read-file-string path :external-format :utf-8)))
    (when (find #\Null text)
      (error 'tool-error :message (format nil "~A is binary, not UTF-8 text." path)))
    text))

(defun write-text-file (path text)
  (ensure-parent-directories path)
  (with-open-file (stream path
                          :direction :output
                          :if-exists :supersede
                          :if-does-not-exist :create
                          :external-format :utf-8)
    (write-string text stream))
  (length text))

(defun pathname-last-directory-name (path)
  (let ((directory (pathname-directory path)))
    (loop for item in (reverse directory)
          when (stringp item)
            return item)))

;;;; Time

(defun elapsed-seconds (start)
  (/ (- (get-internal-real-time) start)
     (float internal-time-units-per-second)))

(defun format-seconds (seconds)
  (format nil "~,2Fs" seconds))

(defun format-duration-short (seconds)
  (cond
    ((null seconds) "?")
    ((< seconds 1.0d0) (format nil "~Dms" (round (* 1000 seconds))))
    (t (format nil "~,1Fs" seconds))))

;;;; Misc

(defun plist-value (plist key &optional default)
  (let ((tail (member key plist :test #'eq)))
    (if tail (second tail) default)))
