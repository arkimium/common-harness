(in-package #:common-harness)

#+(and sbcl (not win32))
(eval-when (:compile-toplevel :load-toplevel :execute)
  (require :sb-posix))

;;;; Conditions

(define-condition common-harness-error (error)
  ((message :initarg :message :reader common-harness-error-message))
  (:report (lambda (condition stream)
             (write-string (common-harness-error-message condition) stream))))

(define-condition provider-error (common-harness-error)
  ((status :initarg :status :initform nil :reader provider-error-status)))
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

;;;; Currency helpers (costs are stored and calculated in USD)

(defparameter *supported-currencies* '("USD" "CNY" "EUR" "GBP"))

(defparameter *currency-rates-per-usd*
  '(("USD" . 1.0d0)
    ("CNY" . 7.25d0)
    ("EUR" . 0.92d0)
    ("GBP" . 0.79d0)))

(defun parse-currency-code (value)
  "Return the canonical uppercase currency code, or NIL when unsupported."
  (let ((code (string-upcase (trim-string (format nil "~A" (or value ""))))))
    (and (member code *supported-currencies* :test #'string=)
         code)))

(defun currency-symbol (code)
  (let ((parsed (parse-currency-code code)))
    (cond
      ((string= parsed "CNY") "¥")
      ((string= parsed "EUR") "€")
      ((string= parsed "GBP") "£")
      (t "$"))))

(defun currency-per-usd (code)
  (or (cdr (assoc (or (parse-currency-code code) "USD")
                  *currency-rates-per-usd*
                  :test #'string=))
      1.0d0))

(defun usd-to-currency (amount code)
  (* (float amount 1.0d0) (currency-per-usd code)))

(defun currency-to-usd (amount code)
  (/ (float amount 1.0d0) (currency-per-usd code)))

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

(defun normalize-command-output (text)
  "Normalize external command output for display: CRLF/CR to LF, trim trailing
spaces on each line, drop leading/trailing blank lines, and collapse runs of
blank lines to a single blank line."
  (let* ((text (or text ""))
         (text (string-replace-all text
                                   (format nil "~C~C" #\Return #\Newline)
                                   (string #\Newline)))
         (text (string-replace-all text (string #\Return) (string #\Newline)))
         (lines (mapcar (lambda (line)
                          (string-right-trim '(#\Space #\Tab) line))
                        (split-lines text)))
         (kept '())
         (previous-blank t))
    (dolist (line lines)
      (let ((blank (string-empty-p line)))
        (unless (and blank previous-blank)
          (push line kept)
          (setf previous-blank blank))))
    (setf kept (nreverse kept))
    (loop while (and kept (string-empty-p (first kept)))
          do (pop kept))
    (loop while (and kept (string-empty-p (car (last kept))))
          do (setf kept (butlast kept)))
    (join-lines kept)))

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

(defun canonical-path-key (path)
  "Return a stable comparison key for PATH, resolving symlinks and case on
Windows when the path exists."
  (let* ((expanded (expand-path path))
         (resolved (handler-case (truename expanded)
                     (error () expanded)))
         (text (uiop:native-namestring resolved)))
    (if (windows-p)
        (string-downcase
         (map 'string (lambda (c) (if (char= c #\\) #\/ c)) text))
        text)))

(defun runtime-user-home-directory ()
  "Resolve the user's home directory (~) at runtime."
  (flet ((configured-directory (value)
           (let ((trimmed (and value (trim-string value))))
             (when (and trimmed (not (string-empty-p trimmed)))
               (expand-directory trimmed)))))
    (or (configured-directory (getenv-any '("USERPROFILE" "HOME")))
        (handler-case (configured-directory "~/")
          (error () nil)))))

(defun runtime-temporary-directory ()
  "Resolve the host temporary directory at runtime.
On Windows the default is ~/AppData/Local/Temp/ under the user's home
directory. UIOP caches *temporary-directory* during a build, which can bake
the builder's temp path into a saved executable; never reuse that cached path."
  (flet ((configured-directory (value)
           (let ((trimmed (and value (trim-string value))))
             (when (and trimmed (not (string-empty-p trimmed)))
               (expand-directory trimmed)))))
    (or (configured-directory (uiop:getenv "COMMON_HARNESS_TEMP_DIR"))
        #+win32
        (let ((home (runtime-user-home-directory)))
          (when home
            (expand-directory
             (merge-pathnames "AppData/Local/Temp/" home))))
        #-win32
        (configured-directory (getenv-any '("TMPDIR" "TEMP" "TMP")))
        #-win32
        (configured-directory "/tmp")
        (let ((home (runtime-user-home-directory)))
          (when home
            (expand-directory
             (merge-pathnames ".common-harness-tmp/" home))))
        (expand-directory ".common-harness-tmp/"))))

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

;;;; Text encoding helpers for tools and capabilities

(defun url-encode (string)
  (let ((octets
          #+sbcl (sb-ext:string-to-octets (or string "") :external-format :utf-8)
          #-sbcl (map '(vector (unsigned-byte 8))
                      (lambda (character)
                        (logand (char-code character) #xFF))
                      (or string ""))))
    (with-output-to-string (out)
      (loop for byte across octets
            for character = (code-char byte)
            do (if (or (alphanumericp character)
                       (member character '(#\- #\_ #\. #\~) :test #'char=))
                   (write-char character out)
                   (format out "%~2,'0X" byte))))))

(defun url-decode (string)
  (let ((bytes (make-array 0 :element-type '(unsigned-byte 8)
                             :adjustable t :fill-pointer 0))
        (index 0)
        (length (length (or string ""))))
    (flet ((hex-value (character)
             (or (digit-char-p character 16) nil)))
      (loop while (< index length)
            for character = (char string index)
            do (cond
                 ((char= character #\%)
                  (let ((high (and (< (+ index 2) length)
                                   (hex-value (char string (1+ index)))))
                        (low (and (< (+ index 2) length)
                                  (hex-value (char string (+ index 2))))))
                    (if (and high low)
                        (progn
                          (vector-push-extend (+ (* high 16) low) bytes)
                          (incf index 3))
                        (progn
                          (vector-push-extend (char-code character) bytes)
                          (incf index)))))
                 ((char= character #\+)
                  (vector-push-extend 32 bytes)
                  (incf index))
                 (t
                  (let ((octets
                          #+sbcl (sb-ext:string-to-octets
                                  (string character) :external-format :utf-8)
                          #-sbcl (vector (logand (char-code character) #xFF))))
                    (loop for byte across octets
                          do (vector-push-extend byte bytes))
                    (incf index))))))
    #+sbcl (handler-case
               (sb-ext:octets-to-string bytes :external-format :utf-8)
             (error () (map 'string #'code-char bytes)))
    #-sbcl (map 'string #'code-char bytes)))

(defun html-unescape (string)
  (let ((text (or string ""))
        (length (length (or string ""))))
    (with-output-to-string (out)
      (loop with index = 0
            while (< index length)
            for character = (char text index)
            do (if (char= character #\&)
                   (let* ((semicolon (position #\; text :start (1+ index)
                                                     :end (min length (+ index 12)))))
                     (if semicolon
                         (let* ((entity (subseq text (1+ index) semicolon))
                                (lower (string-downcase entity))
                                (decoded
                                  (cond
                                    ((string= lower "amp") "&")
                                    ((string= lower "lt") "<")
                                    ((string= lower "gt") ">")
                                    ((string= lower "quot") "\"")
                                    ((or (string= lower "apos") (string= lower "#39")) "'")
                                    ((string= lower "nbsp") " ")
                                    ((string= lower "mdash") "—")
                                    ((string= lower "ndash") "–")
                                    ((string= lower "hellip") "…")
                                    ((string= lower "lsquo") "‘")
                                    ((string= lower "rsquo") "’")
                                    ((string= lower "ldquo") "“")
                                    ((string= lower "rdquo") "”")
                                    ((string= lower "copy") "©")
                                    ((and (> (length lower) 1)
                                          (char= (char lower 0) #\#))
                                     (let* ((hex-p (and (> (length lower) 2)
                                                        (member (char lower 1) '(#\x #\X))))
                                            (digits (subseq lower (if hex-p 2 1)))
                                            (code (ignore-errors
                                                    (parse-integer digits
                                                                   :radix (if hex-p 16 10)))))
                                       (and code (code-char code))))
                                    (t nil))))
                           (if decoded
                               (progn
                                 (write-string (if (characterp decoded)
                                                   (string decoded)
                                                   decoded)
                                               out)
                                 (setf index (1+ semicolon)))
                               (progn
                                 (write-char character out)
                                 (incf index))))
                         (progn
                           (write-char character out)
                           (incf index))))
                   (progn
                     (write-char character out)
                     (incf index)))))))

(defun html-to-text (html)
  "Convert HTML to plain text: drop script/style, strip tags, keep block breaks."
  (let ((text (or html ""))
        (out (make-string-output-stream)))
    (labels ((remove-element (source tag-name)
               (let* ((lower (string-downcase source))
                      (open (search (concat "<" tag-name) lower))
                      (close (and open (search (concat "</" tag-name)
                                               lower :start2 open))))
                 (if (and open close)
                     (let ((end (position #\> lower :start close)))
                       (if end
                           (remove-element
                            (concat (subseq source 0 open)
                                    (subseq source (1+ end)))
                            tag-name)
                           source))
                     source))))
      (setf text (remove-element (remove-element text "script") "style")))
    (loop with index = 0
          with length = (length text)
          while (< index length)
          for character = (char text index)
          do (cond
               ((char= character #\<)
                (let ((end (position #\> text :start index)))
                  (if (null end)
                      (progn (write-char character out) (incf index))
                      (let* ((tag (trim-string (subseq text (1+ index) end)))
                             (lower (string-downcase tag))
                             (closing (and (plusp (length lower))
                                           (char= (char lower 0) #\/)))
                             (name (if closing (subseq lower 1) lower))
                             (space (position-if (lambda (c)
                                                   (member c '(#\Space #\Tab #\Newline)))
                                                 name))
                             (name (if space (subseq name 0 space) name)))
                        (when (or (string= name "br")
                                  (string= name "hr")
                                  (and closing
                                       (member name
                                               '("p" "div" "li" "tr" "section"
                                                 "article" "header" "footer"
                                                 "h1" "h2" "h3" "h4" "h5" "h6"
                                                 "pre" "blockquote" "table")
                                               :test #'string=)))
                          (write-char #\Newline out))
                        (setf index (1+ end))))))
               (t
                (write-char character out)
                (incf index))))
    (let ((lines (split-lines (html-unescape (get-output-stream-string out))))
          (cleaned '()))
      (dolist (line lines)
        (let* ((spaces (with-output-to-string (line-out)
                         (loop with previous-space = nil
                               for character across (trim-string line)
                               do (cond
                                    ((member character '(#\Space #\Tab) :test #'char=)
                                     (unless previous-space
                                       (write-char #\Space line-out))
                                     (setf previous-space t))
                                    (t
                                     (write-char character line-out)
                                     (setf previous-space nil))))))
               (trimmed (trim-string spaces)))
          (unless (and (string-empty-p trimmed)
                       (or (null cleaned)
                           (string-empty-p (first cleaned))))
            (push trimmed cleaned))))
      (join-lines (nreverse cleaned)))))

(defun base64-encode-bytes (bytes)
  (let ((alphabet "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
        (length (length bytes)))
    (with-output-to-string (out)
      (loop for index from 0 below length by 3
            for b0 = (aref bytes index)
            for b1 = (if (< (+ index 1) length) (aref bytes (+ index 1)) 0)
            for b2 = (if (< (+ index 2) length) (aref bytes (+ index 2)) 0)
            do (let ((value (logior (ash b0 16) (ash b1 8) b2)))
                 (write-char (char alphabet (logand (ash value -18) #x3F)) out)
                 (write-char (char alphabet (logand (ash value -12) #x3F)) out)
                 (write-char (if (< (+ index 1) length)
                                 (char alphabet (logand (ash value -6) #x3F))
                                 #\=)
                             out)
                 (write-char (if (< (+ index 2) length)
                                 (char alphabet (logand value #x3F))
                                 #\=)
                             out))))))

(defun read-binary-file (path)
  (with-open-file (stream path :direction :input
                          :element-type '(unsigned-byte 8))
    (let* ((size (file-length stream))
           (buffer (make-array size :element-type '(unsigned-byte 8))))
      (read-sequence buffer stream)
      buffer)))

(defun base64-encode-file (path)
  (base64-encode-bytes (read-binary-file path)))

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
