(in-package #:common-harness)

;;;; HTTP transport: curl keeps TLS, proxies, and streaming simple and avoids
;;;; a Quicklisp dependency. Request bodies go through a 0600 temp file and
;;;; headers go through curl's stdin config, so secrets do not appear in ps.

(defparameter +http-status-marker+ "__COMMON_HARNESS_HTTP_STATUS__:")

(defun curl-config-escape (value)
  (with-output-to-string (out)
    (loop for character across value
          do (case character
               (#\\ (write-string "\\\\" out))
               (#\" (write-string "\\\"" out))
               ((#\Newline #\Return) (write-char #\Space out))
               (t (write-char character out))))))

(defun curl-config-text (headers)
  (with-output-to-string (out)
    (dolist (header headers)
      (format out "header = \"~A: ~A\"~%"
              (car header)
              (curl-config-escape (cdr header))))))

(defun curl-program ()
  (executable-program "curl" "curl"))

(defun temporary-file-pathname (prefix type)
  "Return a unique request temp file path resolved at runtime."
  (let* ((name (format nil "~A~D-~D.~A"
                       (or prefix "common-harness-")
                       (get-universal-time)
                       (random 1000000000)
                       (or type "tmp")))
         (bases (list (runtime-temporary-directory)
                      (merge-pathnames ".common-harness-tmp/"
                                       (uiop:getcwd))))
         (last-error nil))
    (loop for base in bases
          for path = (merge-pathnames name base)
          do (handler-case
                 (progn
                   (ensure-directories-exist path)
                   (return-from temporary-file-pathname path))
               (error (condition)
                 (setf last-error condition))))
    (error last-error)))

(defmacro with-request-body-file ((&key pathname stream prefix type)
                                  &body body)
  "Bind PATHNAME and STREAM to a private runtime temp file for BODY."
  (let ((path-variable (gensym "PATH"))
        (stream-variable (gensym "STREAM")))
    `(let* ((,path-variable (temporary-file-pathname ,prefix ,type))
            (,pathname ,path-variable)
            (,stream (open ,path-variable
                           :direction :output
                           :if-exists :supersede
                           :if-does-not-exist :create
                           :external-format :utf-8)))
       (unwind-protect
            (progn
              (protect-file ,path-variable)
              ,@body)
         (ignore-errors (close ,stream))
         (ignore-errors (delete-file ,path-variable))))))

(defun error-object-message (value)
  (when (hash-table-p value)
    (let ((error (jget value "error")))
      (cond
        ((hash-table-p error)
         (or (let ((message (jget error "message")))
               (and (stringp message) message))
             (let ((type (jget error "type")))
               (and (stringp type) type))))
        ((stringp error) error)
        (t
         (let ((message (or (jget value "message")
                            (jget value "detail"))))
           (and (stringp message) message)))))))

(defun http-error-body-message (raw)
  (let ((raw (trim-string raw)))
    (if (string-empty-p raw)
        "empty response"
        (handler-case
            (or (error-object-message (parse-json raw))
                (truncate-string raw 1000))
          (error ()
            (truncate-string raw 1000))))))

(defun http-get-json (url headers &key (idle-timeout 30))
  "GET URL with HEADERS and decode a JSON response."
  (let* ((arguments
           (append
            (list "--silent"
                  "--show-error"
                  "--fail-with-body"
                  "--connect-timeout" "10"
                  "--max-time" "900"
                  "--speed-limit" "1"
                  "--speed-time" (format nil "~D" (max 1 idle-timeout))
                  "--request" "GET"
                  "--url" url
                  "--write-out"
                  (format nil "~C~A%{http_code}~C"
                          #\Newline +http-status-marker+ #\Newline)
                  "--config" "-")))
         (process
           (handler-case
               (uiop:launch-program (cons (curl-program) arguments)
                                    :input :stream
                                    :output :stream
                                    :error-output :output
                                    :external-format '(:utf-8 :replacement #\?))
             (error (condition)
               (error 'provider-error
                      :message (format nil "Cannot start curl: ~A" condition)))))
         (input-stream (uiop:process-info-input process))
         (output-stream (uiop:process-info-output process))
         (body-lines '())
         (status nil)
         (failure nil)
         (exit-code nil))
    (register-active-subprocess process)
    (unwind-protect
         (handler-case
             (progn
               (write-string (curl-config-text headers) input-stream)
               (finish-output input-stream)
               (close input-stream)
               (loop for line = (read-line output-stream nil :eof)
                     until (eq line :eof)
                     do (when (and (plusp (length line))
                                   (char= (char line (1- (length line))) #\Return))
                          (setf line (subseq line 0 (1- (length line)))))
                        (cond
                          ((string-prefix-p +http-status-marker+ line)
                           (setf status
                                 (parse-integer
                                  (subseq line (length +http-status-marker+))
                                  :junk-allowed t)))
                          (t
                           (push line body-lines))))
               (setf exit-code (uiop:wait-process process)))
           (error (condition)
             (setf failure condition)))
      (ignore-errors (close input-stream))
      (unless exit-code
        (ignore-errors (uiop:terminate-process process :urgent t))
        (ignore-errors (setf exit-code (uiop:wait-process process))))
      (ignore-errors (close output-stream))
      (unregister-active-subprocess))
    (check-turn-interrupt)
    (when failure
      (error failure))
    (let ((raw (format nil "~{~A~^~%~}" (nreverse body-lines))))
      (cond
        ((or (null status) (not (<= 200 status 299)))
         (error 'provider-error
                :status status
                :message (format nil "HTTP ~A from ~A (~A): ~A"
                                 (or status "?")
                                 url
                                 (if exit-code
                                     (format nil "curl exit ~D" exit-code)
                                     "no status")
                                 (http-error-body-message raw))))
        ((and exit-code
              (not (member exit-code '(0 22))))
         (error 'provider-error
                :message (format nil "curl failed with exit ~D for ~A: ~A"
                                 exit-code url (http-error-body-message raw))))
        (t
         (handler-case
             (parse-json (trim-string raw))
           (json-error (condition)
             (error 'provider-error
                    :message (format nil "GET ~A returned invalid JSON: ~A"
                                     url condition)))))))))

(defun http-get-text (url headers &key (idle-timeout 30) (max-time 60)
                                     (max-bytes 2000000))
  "GET URL with HEADERS and return the response body text."
  (let* ((arguments
           (list "--silent"
                 "--show-error"
                 "--fail-with-body"
                 "--location"
                 "--compressed"
                 "--connect-timeout" "10"
                 "--max-time" (format nil "~D" max-time)
                 "--speed-limit" "1"
                 "--speed-time" (format nil "~D" (max 1 idle-timeout))
                 "--request" "GET"
                 "--url" url
                 "--write-out"
                 (format nil "~C~A%{http_code}~C"
                         #\Newline +http-status-marker+ #\Newline)
                 "--config" "-"))
         (process
           (handler-case
               (uiop:launch-program (cons (curl-program) arguments)
                                    :input :stream
                                    :output :stream
                                    :error-output :output
                                    :external-format '(:utf-8 :replacement #\?))
             (error (condition)
               (error 'provider-error
                      :message (format nil "Cannot start curl: ~A" condition)))))
         (input-stream (uiop:process-info-input process))
         (output-stream (uiop:process-info-output process))
         (body (make-string-output-stream))
         (total 0)
         (too-large nil)
         (status nil)
         (failure nil)
         (exit-code nil))
    (register-active-subprocess process)
    (unwind-protect
         (handler-case
             (progn
               (write-string (curl-config-text headers) input-stream)
               (finish-output input-stream)
               (close input-stream)
               (loop for line = (read-line output-stream nil :eof)
                     until (eq line :eof)
                     do (when (and (plusp (length line))
                                   (char= (char line (1- (length line))) #\Return))
                          (setf line (subseq line 0 (1- (length line)))))
                        (cond
                          ((string-prefix-p +http-status-marker+ line)
                           (setf status
                                 (parse-integer
                                  (subseq line (length +http-status-marker+))
                                  :junk-allowed t)))
                          ((>= total max-bytes)
                           (setf too-large t)
                           (ignore-errors (uiop:terminate-process process :urgent t)))
                          (t
                           (incf total (1+ (length line)))
                           (write-string line body)
                           (write-char #\Newline body))))
               (setf exit-code (uiop:wait-process process)))
           (error (condition)
             (setf failure condition)))
      (ignore-errors (close input-stream))
      (unless exit-code
        (ignore-errors (uiop:terminate-process process :urgent t))
        (ignore-errors (setf exit-code (uiop:wait-process process))))
      (ignore-errors (close output-stream))
      (unregister-active-subprocess))
    (check-turn-interrupt)
    (when failure
      (error failure))
    (let ((raw (get-output-stream-string body)))
      (cond
        ((or (null status) (not (<= 200 status 299)))
         (error 'provider-error
                :status status
                :message (format nil "HTTP ~A from ~A (~A): ~A"
                                 (or status "?")
                                 url
                                 (if exit-code
                                     (format nil "curl exit ~D" exit-code)
                                     "no status")
                                 (http-error-body-message raw))))
        ((and exit-code (not (member exit-code '(0 22))))
         (error 'provider-error
                :message (format nil "curl failed with exit ~D for ~A: ~A"
                                 exit-code url (http-error-body-message raw))))
        (t raw)))))

(defun post-json-value (url body headers &key (idle-timeout 120))
  "POST JSON BODY and return the decoded JSON response value."
  (let ((result nil)
        (received nil))
    (post-json-stream
     url body headers
     (lambda (value)
       (unless received
         (setf result value
               received t)))
     :idle-timeout idle-timeout)
    result))

(defun curl-form-file-value (path)
  (let ((native (uiop:native-namestring path)))
    (if (find-if (lambda (character)
                   (member character '(#\, #\; #\' #\" #\Newline #\Return)))
                 native)
        (format nil "\"~A\"" (string-replace-all native "\"" "\\\""))
        native)))

(defun post-multipart-json (url fields files headers &key (idle-timeout 120))
  "POST multipart/form-data (FIELDS alist, FILES alist of name . path) and
return the decoded JSON response."
  (let* ((form-arguments
           (append
            (loop for (name . value) in fields
                  append (list "--form-string" (format nil "~A=~A" name value)))
            (loop for (name . path) in files
                  append (list "--form"
                               (format nil "~A=@~A" name
                                       (curl-form-file-value path))))))
         (arguments
           (append
            (list "--silent"
                  "--show-error"
                  "--fail-with-body"
                  "--connect-timeout" "20"
                  "--max-time" "900"
                  "--speed-limit" "1"
                  "--speed-time" (format nil "~D" (max 1 idle-timeout))
                  "--request" "POST"
                  "--url" url)
            form-arguments
            (list "--write-out"
                  (format nil "~C~A%{http_code}~C"
                          #\Newline +http-status-marker+ #\Newline)
                  "--config" "-")))
         (process
           (handler-case
               (uiop:launch-program (cons (curl-program) arguments)
                                    :input :stream
                                    :output :stream
                                    :error-output :output
                                    :external-format '(:utf-8 :replacement #\?))
             (error (condition)
               (error 'provider-error
                      :message (format nil "Cannot start curl: ~A" condition)))))
         (input-stream (uiop:process-info-input process))
         (output-stream (uiop:process-info-output process))
         (body-lines '())
         (status nil)
         (failure nil)
         (exit-code nil))
    (register-active-subprocess process)
    (unwind-protect
         (handler-case
             (progn
               (write-string (curl-config-text headers) input-stream)
               (finish-output input-stream)
               (close input-stream)
               (loop for line = (read-line output-stream nil :eof)
                     until (eq line :eof)
                     do (when (and (plusp (length line))
                                   (char= (char line (1- (length line))) #\Return))
                          (setf line (subseq line 0 (1- (length line)))))
                        (cond
                          ((string-prefix-p +http-status-marker+ line)
                           (setf status
                                 (parse-integer
                                  (subseq line (length +http-status-marker+))
                                  :junk-allowed t)))
                          (t (push line body-lines))))
               (setf exit-code (uiop:wait-process process)))
           (error (condition)
             (setf failure condition)))
      (ignore-errors (close input-stream))
      (unless exit-code
        (ignore-errors (uiop:terminate-process process :urgent t))
        (ignore-errors (setf exit-code (uiop:wait-process process))))
      (ignore-errors (close output-stream))
      (unregister-active-subprocess))
    (check-turn-interrupt)
    (when failure
      (error failure))
    (let ((raw (format nil "~{~A~^~%~}" (nreverse body-lines))))
      (cond
        ((or (null status) (not (<= 200 status 299)))
         (error 'provider-error
                :status status
                :message (format nil "HTTP ~A from ~A (~A): ~A"
                                 (or status "?") url
                                 (if exit-code
                                     (format nil "curl exit ~D" exit-code)
                                     "no status")
                                 (http-error-body-message raw))))
        ((and exit-code (not (member exit-code '(0 22))))
         (error 'provider-error
                :message (format nil "curl failed with exit ~D for ~A: ~A"
                                 exit-code url (http-error-body-message raw))))
        (t
         (handler-case
             (parse-json (trim-string raw))
           (json-error (condition)
             (error 'provider-error
                    :message (format nil "POST ~A returned invalid JSON: ~A"
                                     url condition)))))))))

(defun post-json-to-file (url body headers destination &key (idle-timeout 120))
  "POST JSON BODY and write the binary response to DESTINATION."
  (ensure-parent-directories destination)
  (with-request-body-file (:pathname body-path
                           :stream body-stream
                           :prefix "common-harness-body-"
                           :type "json")
    (protect-file body-path)
    (write-string body body-stream)
    (finish-output body-stream)
    (close body-stream)
    (let* ((arguments
             (list "--silent"
                   "--show-error"
                   "--fail-with-body"
                   "--connect-timeout" "20"
                   "--max-time" "900"
                   "--speed-limit" "1"
                   "--speed-time" (format nil "~D" (max 1 idle-timeout))
                   "--request" "POST"
                   "--url" url
                   "--data-binary"
                   (format nil "@~A" (uiop:native-namestring body-path))
                   "--output" (uiop:native-namestring destination)
                   "--write-out"
                   (format nil "~C~A%{http_code}~C"
                           #\Newline +http-status-marker+ #\Newline)
                   "--config" "-"))
           (process
             (handler-case
                 (uiop:launch-program (cons (curl-program) arguments)
                                      :input :stream
                                      :output :stream
                                      :error-output :output
                                      :external-format '(:utf-8 :replacement #\?))
               (error (condition)
                 (error 'provider-error
                        :message (format nil "Cannot start curl: ~A" condition)))))
           (input-stream (uiop:process-info-input process))
           (output-stream (uiop:process-info-output process))
           (output-lines '())
           (status nil)
           (exit-code nil))
      (register-active-subprocess process)
      (unwind-protect
           (handler-case
               (progn
                 (write-string (curl-config-text headers) input-stream)
                 (finish-output input-stream)
                 (close input-stream)
                 (loop for line = (read-line output-stream nil :eof)
                       until (eq line :eof)
                       do (when (and (plusp (length line))
                                     (char= (char line (1- (length line))) #\Return))
                            (setf line (subseq line 0 (1- (length line)))))
                          (if (string-prefix-p +http-status-marker+ line)
                              (setf status
                                    (parse-integer
                                     (subseq line (length +http-status-marker+))
                                     :junk-allowed t))
                              (push line output-lines)))
                 (setf exit-code (uiop:wait-process process)))
             (error () nil))
        (ignore-errors (close input-stream))
        (unless exit-code
          (ignore-errors (uiop:terminate-process process :urgent t))
          (ignore-errors (setf exit-code (uiop:wait-process process))))
        (ignore-errors (close output-stream))
        (unregister-active-subprocess))
      (check-turn-interrupt)
      (cond
        ((or (null status) (not (<= 200 status 299)))
         (let ((error-text
                 (handler-case
                     (if (and (probe-file destination)
                              (< (with-open-file (stream destination
                                                         :element-type '(unsigned-byte 8))
                                   (file-length stream))
                                 200000))
                         (uiop:read-file-string destination :external-format :utf-8)
                         (format nil "~{~A~^~%~}" (nreverse output-lines)))
                   (error () ""))))
           (ignore-errors (delete-file destination))
           (error 'provider-error
                  :status status
                  :message (format nil "HTTP ~A from ~A (~A): ~A"
                                   (or status "?") url
                                   (if exit-code
                                       (format nil "curl exit ~D" exit-code)
                                       "no status")
                                   (http-error-body-message error-text)))))
        ((and exit-code (not (member exit-code '(0 22))))
         (ignore-errors (delete-file destination))
         (error 'provider-error
                :message (format nil "curl failed with exit ~D for ~A" exit-code url)))
        (t destination)))))

(defun post-json-stream (url body headers on-data &key (idle-timeout 120))
  "POST JSON and call ON-DATA with each decoded SSE JSON value. Curl's body
file and config stdin keep the API key and prompt out of the process list."
  (with-request-body-file (:pathname body-path
                          :stream body-stream
                          :prefix "common-harness-body-"
                          :type "json")
    (protect-file body-path)
    (write-string body body-stream)
    (finish-output body-stream)
    (close body-stream)
    (let* ((arguments
             (list "--silent"
                   "--show-error"
                   "--no-buffer"
                   "--fail-with-body"
                   "--connect-timeout" "20"
                   "--max-time" "900"
                   "--speed-limit" "1"
                   "--speed-time" (format nil "~D" (max 1 idle-timeout))
                   "--request" "POST"
                   "--url" url
                   "--data-binary"
                   (format nil "@~A" (uiop:native-namestring body-path))
                   "--write-out"
                   (format nil "~C~A%{http_code}~C"
                           #\Newline +http-status-marker+ #\Newline)
                   "--config" "-"))
           (process
             (handler-case
                 (uiop:launch-program (cons (curl-program) arguments)
                                      :input :stream
                                      :output :stream
                                      :error-output :output
                                      :external-format '(:utf-8 :replacement #\?))
               (error (condition)
                 (error 'provider-error
                        :message (format nil "Cannot start curl: ~A" condition)))))
           (input-stream (uiop:process-info-input process))
           (output-stream (uiop:process-info-output process))
           (data-lines '())
           (raw-lines '())
           (status nil)
           (decoded-events 0)
           (failure nil)
           (exit-code nil))
      (register-active-subprocess process)
      (labels ((dispatch-event ()
                 (when data-lines
                   (let ((data (format nil "~{~A~^~%~}" (nreverse data-lines))))
                     (setf data-lines nil)
                     (unless (string= (trim-string data) "[DONE]")
                       (let ((value
                               (handler-case
                                   (parse-json data)
                                 (json-error (condition)
                                   (error 'provider-error
                                          :message (format nil "Malformed SSE JSON: ~A"
                                                           condition))))))
                         (incf decoded-events)
                         (funcall on-data value))))))
               (read-events ()
                 (loop for line = (read-line output-stream nil :eof)
                       until (eq line :eof)
                       do (when (and (plusp (length line))
                                     (char= (char line (1- (length line))) #\Return))
                            (setf line (subseq line 0 (1- (length line)))))
                          (cond
                            ((string-prefix-p +http-status-marker+ line)
                             (setf status
                                   (parse-integer
                                    (subseq line (length +http-status-marker+))
                                    :junk-allowed t)))
                            ((string= line "")
                             (dispatch-event))
                            ((string-prefix-p "data:" line)
                             (let ((data (subseq line 5)))
                               (when (string-prefix-p " " data)
                                 (setf data (subseq data 1)))
                               (push data data-lines)))
                            ((or (string-prefix-p "event:" line)
                                 (string-prefix-p "id:" line)
                                 (string-prefix-p "retry:" line)
                                 (string-prefix-p ":" line))
                             nil)
                            (t
                             (push line raw-lines))))
                 (dispatch-event)))
        (unwind-protect
             (handler-case
                 (progn
                   (write-string (curl-config-text headers) input-stream)
                   (finish-output input-stream)
                   (close input-stream)
                   (read-events)
                   (setf exit-code (uiop:wait-process process)))
               (error (condition)
                 (setf failure condition)))
          (ignore-errors (close input-stream))
          (unless exit-code
            (ignore-errors (uiop:terminate-process process :urgent t))
            (ignore-errors (setf exit-code (uiop:wait-process process))))
          (ignore-errors (close output-stream))
          (unregister-active-subprocess))
        (check-turn-interrupt)
        (when failure
          (error failure))
        (let ((raw (format nil "~{~A~^~%~}" (nreverse raw-lines))))
          (cond
            ((or (null status) (not (<= 200 status 299)))
             (error 'provider-error
                    :status status
                    :message (format nil "HTTP ~A from ~A (~A): ~A"
                                     (or status "?")
                                     url
                                     (if exit-code
                                         (format nil "curl exit ~D" exit-code)
                                         "no status")
                                     (http-error-body-message raw))))
            ((and (zerop decoded-events)
                  (not (string-empty-p (trim-string raw))))
             (let ((value
                     (handler-case
                         (parse-json raw)
                       (error (condition)
                         (error 'provider-error
                                :message (format nil "Non-stream response from ~A is not JSON: ~A"
                                                 url condition))))))
               (funcall on-data value)))
            ((and (plusp decoded-events)
                  exit-code
                  (not (member exit-code '(0 22))))
             (error 'provider-error
                    :message (format nil "curl failed with exit ~D for ~A: ~A"
                                     exit-code url (http-error-body-message raw))))))))))
