(in-package #:common-harness)

;;;; A small JSON reader/writer. JSON objects become equal hash tables,
;;;; arrays become simple vectors, true is T, false is :FALSE, null is :NULL.

(defstruct (json-parser (:constructor %make-json-parser (text length)))
  (text "" :type string)
  (position 0 :type fixnum)
  (length 0 :type fixnum))

(defun make-json-parser (text)
  (%make-json-parser text (length text)))

(defun json-fail (parser message)
  (error 'json-error
         :position (json-parser-position parser)
         :message (format nil "Invalid JSON at position ~D: ~A"
                          (json-parser-position parser) message)))

(defun json-peek (parser)
  (let ((position (json-parser-position parser)))
    (when (< position (json-parser-length parser))
      (char (json-parser-text parser) position))))

(defun json-advance (parser)
  (prog1 (json-peek parser)
    (incf (json-parser-position parser))))

(defun json-expect-character (parser character)
  (unless (eql (json-peek parser) character)
    (json-fail parser (format nil "Expected '~C'." character)))
  (incf (json-parser-position parser)))

(defun json-whitespace-p (character)
  (member character '(#\Space #\Tab #\Newline #\Return) :test #'char=))

(defun skip-json-whitespace (parser)
  (loop while (and (json-peek parser)
                   (json-whitespace-p (json-peek parser)))
        do (incf (json-parser-position parser))))

(defun json-hex-digit-value (character)
  (cond
    ((null character) nil)
    ((digit-char-p character 16))
    (t nil)))

(defun parse-json-hex4 (parser)
  (let ((value 0))
    (dotimes (index 4)
      (let* ((character (json-advance parser))
             (digit (json-hex-digit-value character)))
        (unless digit
          (json-fail parser "Expected four hexadecimal digits after \\u."))
        (setf value (+ (* value 16) digit))))
    value))

(defun parse-json-string (parser)
  (json-expect-character parser #\")
  (with-output-to-string (out)
    (loop
      (let ((character (json-advance parser)))
        (cond
          ((null character)
           (json-fail parser "Unterminated string."))
          ((char= character #\")
           (return))
          ((char= character #\\)
           (let ((escaped (json-advance parser)))
             (case escaped
               (#\" (write-char #\" out))
               (#\\ (write-char #\\ out))
               (#\/ (write-char #\/ out))
               (#\b (write-char #\Backspace out))
               (#\f (write-char #\Page out))
               (#\n (write-char #\Newline out))
               (#\r (write-char #\Return out))
               (#\t (write-char #\Tab out))
               (#\u
                (let ((code (parse-json-hex4 parser)))
                  (cond
                    ((<= #xD800 code #xDBFF)
                     (unless (and (eql (json-advance parser) #\\)
                                  (eql (json-advance parser) #\u))
                       (json-fail parser "High surrogate without low surrogate."))
                     (let ((low (parse-json-hex4 parser)))
                       (unless (<= #xDC00 low #xDFFF)
                         (json-fail parser "Invalid low surrogate."))
                       (setf code (+ #x10000
                                     (ash (- code #xD800) 10)
                                     (- low #xDC00)))))
                    ((<= #xDC00 code #xDFFF)
                     (json-fail parser "Low surrogate without high surrogate.")))
                  (write-char (code-char code) out)))
               (t (json-fail parser "Unknown escape sequence.")))))
          ((< (char-code character) 32)
           (json-fail parser "Unescaped control character in string."))
          (t
           (write-char character out)))))))

(defun parse-json-number (parser)
  (let ((start (json-parser-position parser))
        (float-p nil))
    (when (eql (json-peek parser) #\-)
      (incf (json-parser-position parser)))
    (let ((first (json-peek parser)))
      (cond
        ((null first)
         (json-fail parser "Expected a number."))
        ((char= first #\0)
         (incf (json-parser-position parser))
         (when (and (json-peek parser)
                    (digit-char-p (json-peek parser)))
           (json-fail parser "Leading zero in number.")))
        ((digit-char-p first)
         (loop while (and (json-peek parser)
                          (digit-char-p (json-peek parser)))
               do (incf (json-parser-position parser))))
        (t
         (json-fail parser "Expected a number."))))
    (when (eql (json-peek parser) #\.)
      (setf float-p t)
      (incf (json-parser-position parser))
      (unless (and (json-peek parser)
                   (digit-char-p (json-peek parser)))
        (json-fail parser "Expected digits after decimal point."))
      (loop while (and (json-peek parser)
                       (digit-char-p (json-peek parser)))
            do (incf (json-parser-position parser))))
    (when (and (json-peek parser)
               (member (json-peek parser) '(#\e #\E) :test #'char=))
      (setf float-p t)
      (incf (json-parser-position parser))
      (when (and (json-peek parser)
                 (member (json-peek parser) '(#\+ #\-) :test #'char=))
        (incf (json-parser-position parser)))
      (unless (and (json-peek parser)
                   (digit-char-p (json-peek parser)))
        (json-fail parser "Expected exponent digits."))
      (loop while (and (json-peek parser)
                       (digit-char-p (json-peek parser)))
            do (incf (json-parser-position parser))))
    (let ((token (subseq (json-parser-text parser)
                         start
                         (json-parser-position parser))))
      (handler-case
          (if float-p
              (let ((*read-default-float-format* 'double-float)
                    (*read-eval* nil))
                (read-from-string token))
              (parse-integer token))
        (error ()
          (json-fail parser "Invalid number."))))))

(defun parse-json-value (parser)
  (skip-json-whitespace parser)
  (let ((character (json-peek parser)))
    (cond
      ((null character)
       (json-fail parser "Unexpected end of input."))
      ((char= character #\{)
       (parse-json-object parser))
      ((char= character #\[)
       (parse-json-array parser))
      ((char= character #\")
       (parse-json-string parser))
      ((char= character #\t)
       (unless (string= (subseq (json-parser-text parser)
                                (json-parser-position parser)
                                (min (json-parser-length parser)
                                     (+ (json-parser-position parser) 4)))
                        "true")
         (json-fail parser "Invalid token."))
       (incf (json-parser-position parser) 4)
       t)
      ((char= character #\f)
       (unless (string= (subseq (json-parser-text parser)
                                (json-parser-position parser)
                                (min (json-parser-length parser)
                                     (+ (json-parser-position parser) 5)))
                        "false")
         (json-fail parser "Invalid token."))
       (incf (json-parser-position parser) 5)
       :false)
      ((char= character #\n)
       (unless (string= (subseq (json-parser-text parser)
                                (json-parser-position parser)
                                (min (json-parser-length parser)
                                     (+ (json-parser-position parser) 4)))
                        "null")
         (json-fail parser "Invalid token."))
       (incf (json-parser-position parser) 4)
       :null)
      ((or (char= character #\-)
           (digit-char-p character))
       (parse-json-number parser))
      (t
       (json-fail parser "Unexpected character.")))))

(defun parse-json-array (parser)
  (json-expect-character parser #\[)
  (skip-json-whitespace parser)
  (let ((items (make-array 4 :adjustable t :fill-pointer 0)))
    (if (eql (json-peek parser) #\])
        (incf (json-parser-position parser))
        (loop
          (skip-json-whitespace parser)
          (vector-push-extend (parse-json-value parser) items)
          (skip-json-whitespace parser)
          (let ((character (json-peek parser)))
            (cond
              ((null character)
               (json-fail parser "Unterminated array."))
              ((char= character #\])
               (incf (json-parser-position parser))
               (return))
              ((char= character #\,)
               (incf (json-parser-position parser)))
              (t
               (json-fail parser "Expected ',' or ']'."))))))
    (coerce items 'simple-vector)))

(defun parse-json-object (parser)
  (json-expect-character parser #\{)
  (skip-json-whitespace parser)
  (let ((object (make-hash-table :test 'equal)))
    (if (eql (json-peek parser) #\})
        (incf (json-parser-position parser))
        (loop
          (skip-json-whitespace parser)
          (unless (eql (json-peek parser) #\")
            (json-fail parser "Expected an object key."))
          (let ((key (parse-json-string parser)))
            (skip-json-whitespace parser)
            (json-expect-character parser #\:)
            (skip-json-whitespace parser)
            (setf (gethash key object) (parse-json-value parser))
            (skip-json-whitespace parser)
            (let ((character (json-peek parser)))
              (cond
                ((null character)
                 (json-fail parser "Unterminated object."))
                ((char= character #\})
                 (incf (json-parser-position parser))
                 (return))
                ((char= character #\,)
                 (incf (json-parser-position parser)))
                (t
                 (json-fail parser "Expected ',' or '}'.")))))))
    object))

(defun parse-json (text)
  (check-type text string)
  (let ((parser (make-json-parser text)))
    (when (and (< 0 (json-parser-length parser))
               (char= (char text 0) #\uFEFF))
      (incf (json-parser-position parser)))
    (let ((value (parse-json-value parser)))
      (skip-json-whitespace parser)
      (unless (= (json-parser-position parser)
                 (json-parser-length parser))
        (json-fail parser "Trailing data."))
      value)))

;;;; Encoding

(defun write-json-string (string stream)
  (write-char #\" stream)
  (loop for character across string
        do (case character
             (#\" (write-string "\\\"" stream))
             (#\\ (write-string "\\\\" stream))
             (#\Backspace (write-string "\\b" stream))
             (#\Page (write-string "\\f" stream))
             (#\Newline (write-string "\\n" stream))
             (#\Return (write-string "\\r" stream))
             (#\Tab (write-string "\\t" stream))
             (t
              (if (< (char-code character) 32)
                  (format stream "\\u~4,'0X" (char-code character))
                  (write-char character stream)))))
  (write-char #\" stream))

(defun write-json-number (number stream)
  (cond
    ((integerp number)
     (format stream "~D" number))
    ((floatp number)
     #+sbcl
     (when (or (sb-ext:float-nan-p number)
               (sb-ext:float-infinity-p number))
       (error 'common-harness-error :message "Cannot encode NaN or infinity as JSON."))
     (let ((text (write-to-string number :readably nil)))
       (setf text (string-replace-all text "d" "e"))
       (setf text (string-replace-all text "D" "E"))
       (write-string text stream)))
    (t
     (error 'common-harness-error
            :message (format nil "Cannot encode ~S as a JSON number." number)))))

(defun sorted-object-keys (object)
  (sort (loop for key being the hash-keys of object collect key)
        #'string<))

(defun write-json-indent (stream depth)
  (terpri stream)
  (loop repeat (* 2 depth) do (write-char #\Space stream)))

(defun write-json-object (object stream depth)
  (let ((keys (sorted-object-keys object)))
    (write-char #\{ stream)
    (cond
      ((null keys))
      (depth
       (loop for key in keys
             for first = t then nil
             do (unless first (write-char #\, stream))
                (write-json-indent stream (1+ depth))
                (unless (stringp key)
                  (error 'common-harness-error
                         :message (format nil "JSON object keys must be strings, got ~S." key)))
                (write-json-string key stream)
                (write-string ": " stream)
                (write-json-value (gethash key object) stream (1+ depth)))
       (write-json-indent stream depth))
      (t
       (loop for key in keys
             for first = t then nil
             do (unless first (write-char #\, stream))
                (write-json-string key stream)
                (write-char #\: stream)
                (write-json-value (gethash key object) stream nil))))
    (write-char #\} stream)))

(defun write-json-array (array stream depth)
  (write-char #\[ stream)
  (cond
    ((zerop (length array)))
    (depth
     (loop for index below (length array)
           do (when (plusp index) (write-char #\, stream))
              (write-json-indent stream (1+ depth))
              (write-json-value (aref array index) stream (1+ depth)))
     (write-json-indent stream depth))
    (t
     (loop for index below (length array)
           do (when (plusp index) (write-char #\, stream))
              (write-json-value (aref array index) stream nil))))
  (write-char #\] stream))

(defun write-json-value (value stream depth)
  (cond
    ((hash-table-p value)
     (write-json-object value stream depth))
    ((stringp value)
     (write-json-string value stream))
    ((vectorp value)
     (write-json-array value stream depth))
    ((or (integerp value) (floatp value))
     (write-json-number value stream))
    ((eq value t)
     (write-string "true" stream))
    ((or (null value) (eq value :null))
     (write-string "null" stream))
    ((eq value :false)
     (write-string "false" stream))
    (t
     (error 'common-harness-error
            :message (format nil "Cannot encode ~S as JSON." value)))))

(defun encode-json (value &key pretty)
  (with-output-to-string (stream)
    (write-json-value value stream (if pretty 0 nil))))

;;;; Convenience constructors/accessors

(defun jobj (&rest keys-and-values)
  (when (oddp (length keys-and-values))
    (error "JOBJ requires an even number of arguments."))
  (let ((object (make-hash-table :test 'equal)))
    (loop for (key value) on keys-and-values by #'cddr
          do (unless (stringp key)
               (error "JSON object keys must be strings, got ~S." key))
             (setf (gethash key object) value))
    object))

(defun jarr (&rest values)
  (coerce values 'simple-vector))

(defun jget (object key &optional default)
  (if (hash-table-p object)
      (gethash key object default)
      default))

(defun jget-in (object keys &optional default)
  (let ((current object))
    (dolist (key keys current)
      (setf current (jget current key :common-harness-missing))
      (when (eq current :common-harness-missing)
        (return-from jget-in default)))))
