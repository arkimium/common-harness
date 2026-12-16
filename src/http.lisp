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

(defun post-json-stream (url body headers on-data &key (idle-timeout 120))
  "POST JSON and call ON-DATA with each decoded SSE JSON value. Curl's body
file and config stdin keep the API key and prompt out of the process list."
  (uiop:with-temporary-file (:pathname body-path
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
