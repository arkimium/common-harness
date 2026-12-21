(in-package #:common-harness)

;;;; Conversation session files live under the configured sessions directory
;;;; (by default <settings-dir>/sessions). Messages are stored as JSON so a
;;;; session can be listed, loaded, renamed, and deleted across runs.

(defstruct session-summary
  name
  updated
  message-count
  provider
  model
  agent
  path)

(defstruct loaded-session
  name
  updated
  provider
  model
  agent
  thinking
  messages)

(defun iso-timestamp ()
  (multiple-value-bind (second minute hour day month year)
      (get-decoded-time)
    (format nil "~4,'0D-~2,'0D-~2,'0D ~2,'0D:~2,'0D:~2,'0D"
            year month day hour minute second)))

(defun validate-session-name (name)
  (let ((trimmed (trim-string (or name ""))))
    (when (string-empty-p trimmed)
      (error 'common-harness-error :message "Session name cannot be empty."))
    (when (> (length trimmed) 64)
      (error 'common-harness-error :message "Session name must be at most 64 characters."))
    (unless (and (alphanumericp (char trimmed 0))
                 (every (lambda (character)
                          (or (alphanumericp character)
                              (member character '(#\- #\_ #\.) :test #'char=)))
                        trimmed))
      (error 'common-harness-error
             :message "Session names may use letters, digits, '.', '_' and '-' and must start with a letter or digit.")))
  name)

(defun session-file-path (settings name)
  (let ((validated (validate-session-name name)))
    (merge-pathnames (format nil "~A.json" validated)
                     (uiop:ensure-directory-pathname (settings-sessions-dir settings)))))

(defun tool-call-to-json (call)
  (jobj "id" (tool-call-id call)
        "name" (tool-call-name call)
        "arguments" (tool-call-arguments call)))

(defun message-to-json (message)
  (case (plist-value message :role)
    (:user
     (jobj "role" "user"
           "text" (or (plist-value message :text) "")))
    (:assistant
     (let ((object (jobj "role" "assistant"
                         "text" (or (plist-value message :text) ""))))
       (let ((reasoning (plist-value message :reasoning)))
         (when (and (stringp reasoning) (plusp (length reasoning)))
           (setf (gethash "reasoning" object) reasoning)))
       (let ((calls (plist-value message :tool-calls)))
         (when calls
           (setf (gethash "tool_calls" object)
                 (coerce (mapcar #'tool-call-to-json calls) 'simple-vector))))
       object))
    (:tool
     (jobj "role" "tool"
           "id" (or (plist-value message :id) "")
           "name" (or (plist-value message :name) "")
           "content" (or (plist-value message :content) "")))
    (t
     (error 'common-harness-error
            :message (format nil "Cannot save message role ~S."
                             (plist-value message :role))))))

(defun session-string-field (object key)
  (let ((value (jget object key :common-harness-missing)))
    (cond
      ((or (eq value :common-harness-missing) (eq value :null)) "")
      ((stringp value) value)
      (t (error 'common-harness-error
                :message (format nil "Session field ~A must be a string." key))))))

(defun session-tool-call-from-json (value)
  (unless (hash-table-p value)
    (error 'common-harness-error :message "Session tool call must be an object."))
  (make-tool-call
   :id (session-string-field value "id")
   :name (session-string-field value "name")
   :arguments (session-string-field value "arguments")))

(defun session-message-from-json (value)
  (unless (hash-table-p value)
    (error 'common-harness-error :message "Session message must be an object."))
  (let ((role (jget value "role")))
    (cond
      ((equal role "user")
       (list :role :user :text (session-string-field value "text")))
      ((equal role "assistant")
       (let ((calls-raw (jget value "tool_calls"))
             (calls '()))
         (cond
           ((or (null calls-raw) (eq calls-raw :null)))
           ((vectorp calls-raw)
            (loop for item across calls-raw
                  do (push (session-tool-call-from-json item) calls)))
           (t
            (error 'common-harness-error :message "Session tool_calls must be an array.")))
         (let ((reasoning (session-string-field value "reasoning")))
           (list :role :assistant
                 :text (session-string-field value "text")
                 :reasoning (if (string-empty-p reasoning) nil reasoning)
                 :tool-calls (nreverse calls)))))
      ((equal role "tool")
       (list :role :tool
             :id (session-string-field value "id")
             :name (session-string-field value "name")
             :content (session-string-field value "content")))
      (t
       (error 'common-harness-error
              :message (format nil "Unknown session message role ~S." role))))))

(defun session-document-to-messages (document)
  (let ((raw (jget document "messages")))
    (cond
      ((or (null raw) (eq raw :null)) nil)
      ((vectorp raw)
       (loop for item across raw collect (session-message-from-json item)))
      (t
       (error 'common-harness-error :message "Session \"messages\" must be an array.")))))

(defun session-to-json (settings name messages)
  (jobj "name" name
        "updated" (iso-timestamp)
        "provider" (settings-provider-name settings)
        "model" (settings-model settings)
        "agent" (agent-profile-name (settings-agent settings))
        "thinking" (settings-thinking settings)
        "messages" (coerce (mapcar #'message-to-json messages) 'simple-vector)))

(defun read-session-document (path)
  (handler-case
      (let ((document (parse-json (uiop:read-file-string path :external-format :utf-8))))
        (unless (hash-table-p document)
          (error 'common-harness-error
                 :message (format nil "Session file ~A must contain a JSON object." path)))
        document)
    (json-error (condition)
      (error 'common-harness-error
             :message (format nil "Session file ~A is invalid JSON: ~A"
                              path (common-harness-error-message condition))))))

(defun save-session (settings name messages)
  (let ((path (session-file-path settings name)))
    (write-settings-file path (session-to-json settings name messages))
    path))

(defun session-exists-p (settings name)
  (let ((path (session-file-path settings name)))
    (not (null (probe-file path)))))

(defun load-session (settings name)
  (let* ((path (session-file-path settings name))
         (document (read-session-document path))
         (messages (session-document-to-messages document)))
    (make-loaded-session
     :name (let ((stored (jget document "name")))
             (if (stringp stored) stored name))
     :updated (let ((value (jget document "updated"))) (and (stringp value) value))
     :provider (let ((value (jget document "provider"))) (and (stringp value) value))
     :model (let ((value (jget document "model"))) (and (stringp value) value))
     :agent (let ((value (jget document "agent"))) (and (stringp value) value))
     :thinking (let ((value (jget document "thinking"))) (and (stringp value) value))
     :messages messages)))

(defun list-sessions (settings)
  (let* ((directory (uiop:ensure-directory-pathname (settings-sessions-dir settings)))
         (summaries '()))
    (when (uiop:directory-exists-p directory)
      (dolist (path (uiop:directory-files directory))
        (when (string-suffix-p ".json" (file-namestring path) :test #'char-equal)
          (handler-case
              (let* ((document (read-session-document path))
                     (stored-name (jget document "name"))
                     (name (if (stringp stored-name)
                               stored-name
                               (pathname-name path)))
                     (raw-messages (jget document "messages"))
                     (count (if (vectorp raw-messages) (length raw-messages) 0)))
                (push (make-session-summary
                       :name name
                       :updated (let ((value (jget document "updated")))
                                  (if (stringp value) value ""))
                       :message-count count
                       :provider (let ((value (jget document "provider")))
                                   (and (stringp value) value))
                       :model (let ((value (jget document "model")))
                                (and (stringp value) value))
                       :agent (let ((value (jget document "agent")))
                                (and (stringp value) value))
                       :path path)
                      summaries))
            (error () nil)))))
    (sort summaries
          (lambda (left right)
            (let ((left-time (session-summary-updated left))
                  (right-time (session-summary-updated right)))
              (if (string= left-time right-time)
                  (string< (session-summary-name left)
                           (session-summary-name right))
                  (string> left-time right-time)))))))

(defun delete-session (settings name)
  (let ((path (session-file-path settings name)))
    (unless (probe-file path)
      (error 'common-harness-error
             :message (format nil "Session ~A does not exist." name)))
    (delete-file path)
    path))

;;;; Session retention management

(defun parse-iso-timestamp (text)
  "Parse a YYYY-MM-DD HH:MM:SS local timestamp into a universal time, or NIL."
  (when (stringp text)
    (let ((trimmed (trim-string text)))
      (when (and (>= (length trimmed) 19)
                 (char= (char trimmed 4) #\-)
                 (char= (char trimmed 7) #\-)
                 (char= (char trimmed 10) #\Space)
                 (char= (char trimmed 13) #\:)
                 (char= (char trimmed 16) #\:))
        (handler-case
            (encode-universal-time
             (parse-integer trimmed :start 17 :end 19)
             (parse-integer trimmed :start 14 :end 16)
             (parse-integer trimmed :start 11 :end 13)
             (parse-integer trimmed :start 8 :end 10)
             (parse-integer trimmed :start 5 :end 7)
             (parse-integer trimmed :start 0 :end 4))
          (error () nil))))))

(defun session-updated-universal-time (path document)
  "Return the session document's update time, falling back to file mtime."
  (let ((stored (jget document "updated")))
    (or (and (stringp stored) (parse-iso-timestamp stored))
        (ignore-errors (file-write-date path)))))

(defun cleanup-expired-sessions (settings &key retention-days
                                              (now (get-universal-time)))
  "Delete session files older than RETENTION-DAYS (default from settings).
A retention of 0 disables automatic deletion. Returns the number deleted."
  (let* ((days (if retention-days
                   retention-days
                   (settings-session-retention-days settings)))
         (directory (uiop:ensure-directory-pathname
                     (settings-sessions-dir settings)))
         (max-age (* (max 0 days) 86400))
         (removed 0))
    (when (and (plusp days)
               (uiop:directory-exists-p directory))
      (dolist (path (uiop:directory-files directory))
        (when (string-suffix-p ".json" (file-namestring path) :test #'char-equal)
          (handler-case
              (let* ((document (read-session-document path))
                     (updated (session-updated-universal-time path document)))
                (when (and updated
                           (> (- now updated) max-age))
                  (delete-file path)
                  (incf removed)))
            (error () nil)))))
    removed))
