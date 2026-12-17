(in-package #:common-harness)

(defun thinking-guidance (level)
  (cond
    ((string= level "low")
     "Use a quick, economical reasoning pass; focus on the essential steps.")
    ((string= level "high")
     "Reason carefully before acting and check your work against evidence.")
    (t
     "Use maximum reasoning depth: examine alternatives, edge cases, and failure modes before and after acting.")))

(defun speed-mode-guidance (settings)
  (cond
    ((settings-ultrafast-mode settings)
     "Ultrafast mode is enabled: minimize deliberation and preamble; act directly and keep replies very short unless the user asks for detail.")
    ((settings-fast-mode settings)
     "Fast mode is enabled: be concise, avoid unnecessary preamble, and prioritize quick concrete progress.")
    (t "Speed mode: standard.")))

(defun make-system-prompt (settings skills)
  (multiple-value-bind (second minute hour day month year)
      (get-decoded-time)
  (let* ((agent (settings-agent settings))
         (capabilities (settings-model-capabilities settings)))
    (format nil
              "You are ~A, the ~A agent inside Common Harness, a coding agent working in a terminal.~%~
The user is ~A.~%~
Workspace: ~A~%~
Current date: ~4,'0D-~2,'0D-~2,'0D ~2,'0D:~2,'0D:~2,'0D~%~
Thinking effort: ~A — ~A~%~
Permission mode: ~A.~%~
~A~%~%~
Use the provided tools to inspect and modify the project. Read files before editing them. Prefer edit_file for small changes and write_file for new files. Use bash for builds and tests. Verify your work instead of claiming success without evidence. Tool output may be truncated, so request narrower ranges when needed. Never print secrets from environment variables or files.~%~%~
Agent role (~A): ~A~%~%~
Skills are reusable instruction packs. When a task matches a skill, call the skill tool first and follow its instructions.~%~%~
~A~%~
Built-in introduction skill0: ~A~%~
Speed mode guidance: ~A"
              (settings-identity-assistant settings)
              (agent-profile-name agent)
              (settings-identity-user settings)
              (uiop:getcwd)
              year month day hour minute second
              (settings-thinking settings)
              (thinking-guidance (settings-thinking settings))
              (settings-permissions settings)
              (if capabilities
                  (format nil "Model capabilities enabled: ~{~A~^, ~}."
                          (mapcar #'capability-keyword-name capabilities))
                  "Model capabilities enabled: none.")
              (agent-profile-name agent)
              (agent-profile-prompt agent)
              (skill-index-text skills)
              (or (let ((skill0 (find-skill skills "skill0")))
                    (and skill0 (skill-body skill0)))
                  "")
              (speed-mode-guidance settings)))))

(defun parse-tool-arguments-for-display (arguments-json)
  (handler-case
      (let ((value (parse-json (if (or (null arguments-json)
                                       (string-empty-p arguments-json))
                                  "{}"
                                  arguments-json))))
        (and (hash-table-p value) value))
    (error () nil)))

(defun summarize-tool-call (tool-name arguments-json)
  (let* ((arguments (parse-tool-arguments-for-display arguments-json))
         (field (lambda (key)
                  (let ((value (jget arguments key)))
                    (and (stringp value) value))))
         (summary
           (cond
             ((string= tool-name "bash")
              (let ((command (funcall field "command")))
                (and command (first-line command))))
             ((member tool-name '("read_file" "write_file" "edit_file")
                      :test #'string=)
              (funcall field "path"))
             ((string= tool-name "glob")
              (let ((pattern (funcall field "pattern"))
                    (path (funcall field "path")))
                (and pattern
                     (if path (format nil "~A in ~A" pattern path) pattern))))
             ((string= tool-name "grep")
              (let ((pattern (funcall field "pattern"))
                    (path (funcall field "path")))
                (and pattern
                     (format nil "~S~@[ in ~A~]" pattern path))))
             ((string= tool-name "skill")
              (funcall field "name"))
             (t
              (and arguments (encode-json arguments))))))
    (truncate-string (or summary tool-name) 120)))

;;;; Context length accounting and trimming

(defun estimate-text-tokens (string)
  (if (or (null string) (string-empty-p string))
      0
      (ceiling (length string) 4)))

(defun estimate-message-tokens (message)
  (+ 4
     (case (plist-value message :role)
       (:user
        (estimate-text-tokens (plist-value message :text)))
       (:assistant
        (+ (estimate-text-tokens (plist-value message :text))
           (estimate-text-tokens (plist-value message :reasoning))
           (loop for call in (plist-value message :tool-calls)
                 sum (+ 8
                        (estimate-text-tokens (tool-call-name call))
                        (estimate-text-tokens (tool-call-arguments call))))))
       (:tool
        (+ 4 (estimate-text-tokens (plist-value message :content))))
       (t 0))))

(defun estimate-context-tokens (system messages)
  (+ (estimate-text-tokens system)
     (loop for message in messages
           sum (estimate-message-tokens message))))

(defun group-messages-by-turn (messages)
  (let ((groups '())
        (current '()))
    (dolist (message messages)
      (when (and (eq (plist-value message :role) :user) current)
        (push (nreverse current) groups)
        (setf current nil))
      (push message current))
    (when current
      (push (nreverse current) groups))
    (nreverse groups)))

(defun trim-messages-for-context (settings system messages)
  "Drop the oldest complete user turns until the estimated prompt fits.
Returns (values kept-messages dropped-turn-count estimated-tokens)."
  (let* ((budget (- (settings-context-length settings)
                    (settings-max-tokens settings)))
         (groups (group-messages-by-turn messages))
         (dropped 0))
    (labels ((flatten (items)
               (loop for group in items append group))
             (estimated ()
               (estimate-context-tokens system (flatten groups))))
      (when (<= budget 0)
        (error 'common-harness-error
               :message "Context length must be greater than max_tokens."))
      (loop while (and (> (length groups) 1)
                       (> (estimated) budget))
            do (unless (settings-auto-compaction settings)
                 (error 'common-harness-error
                        :message "Context length exceeded and auto compaction is disabled. Use /clean or raise /context."))
               (pop groups)
               (incf dropped))
      (when (and (not (settings-auto-compaction settings))
                 (> (estimated) budget))
        (error 'common-harness-error
               :message "Context length exceeded and auto compaction is disabled. Use /clean or raise /context."))
      (let ((kept (flatten groups)))
        (values kept dropped (estimate-context-tokens system kept))))))

;;;; Permissions and tool selection

(defun mutating-tool-p (tool-name)
  (member tool-name '("bash" "write_file" "edit_file" "text_to_speech")
          :test #'string=))

(defun tool-capability-enabled-p (settings tool)
  (let ((capability (tool-capability tool)))
    (or (null capability)
        (model-capability-p settings capability))))

(defun active-tools (settings)
  (let ((agent (settings-agent settings))
        (readonly (string= (settings-permissions settings) "readonly")))
    (remove-if-not
     (lambda (tool)
       (and (agent-allows-tool-p agent (tool-name tool))
            (tool-capability-enabled-p settings tool)
            (or (not readonly)
                (not (member (tool-name tool) '("write_file" "edit_file")
                             :test #'string=)))))
     (make-tools))))

(defun find-active-tool (name tools)
  (find name tools :key #'tool-name :test #'string=))

(defun tool-permission-check (settings tool-name summary confirm-fn
                              &key arguments-json)
  "Return (values allowed-p denial-message). Basic read-only shell commands are
allowed without prompting; sensitive commands follow the permission mode."
  (let ((agent (settings-agent settings))
        (mode (settings-permissions settings)))
    (cond
      ((not (agent-allows-tool-p agent tool-name))
       (values nil (format nil "ERROR: tool ~A is not available to agent ~A."
                           tool-name (agent-profile-name agent))))
      ((string= tool-name "bash")
       (let* ((command (shell-command-from-arguments arguments-json))
              (safe-p (and command (shell-command-safe-p command))))
         (cond
           (safe-p (values t nil))
           ((string= mode "readonly")
            (values nil "ERROR: permission denied: sensitive shell command in readonly mode."))
           ((string= mode "ask")
            (let ((prompt (format nil "Allow bash~@[ · ~A~]?"
                                  (or command summary))))
              (if (and confirm-fn (funcall confirm-fn prompt))
                  (values t nil)
                  (values nil "ERROR: permission denied: permission mode is ask."))))
           (t (values t nil)))))
      ((and (string= mode "readonly") (mutating-tool-p tool-name))
       (values nil "ERROR: permission denied: permission mode is readonly."))
      ((and (string= mode "ask") (mutating-tool-p tool-name))
       (let ((prompt (format nil "Allow ~A~@[ · ~A~]?"
                            tool-name summary)))
         (if (and confirm-fn (funcall confirm-fn prompt))
             (values t nil)
             (values nil "ERROR: permission denied: permission mode is ask."))))
      (t
       (values t nil)))))

(defun run-agent-turn (settings provider system messages skills ui
                       &key confirm-fn on-usage)
  (let ((tools (active-tools settings))
        (context (make-tool-context :settings settings :skills skills))
        (steps 0)
        (last-text nil))
    (ui-begin-assistant-turn ui)
    (unwind-protect
         (loop
           (check-turn-interrupt)
           (multiple-value-bind (trimmed dropped estimated)
               (trim-messages-for-context settings system messages)
             (declare (ignore estimated))
             (when (plusp dropped)
               (setf messages trimmed)
               (ui-warning ui
                           "Context length ~D reached; trimmed ~D older conversation turn~:P."
                           (settings-context-length settings) dropped)))
           (when (>= steps (settings-max-steps settings))
             (error 'common-harness-error
                    :message (format nil
                                     "Stopped after ~D model steps without a final answer."
                                     (settings-max-steps settings))))
           (incf steps)
           (ui-begin-model-step ui)
           (let ((turn (chat provider settings system messages tools
                             (lambda (chunk)
                               (ui-assistant-text ui chunk))
                             :on-reasoning
                             (lambda (chunk)
                               (ui-assistant-reasoning ui chunk)))))
             (check-turn-interrupt)
             (when (and on-usage (chat-turn-usage turn))
               (funcall on-usage (chat-turn-usage turn) turn))
             (let ((assistant (list :role :assistant
                                    :text (chat-turn-text turn)
                                    :reasoning (chat-turn-reasoning turn)
                                    :tool-calls (chat-turn-tool-calls turn))))
               (setf messages (append messages (list assistant)))
               (when (and (stringp (chat-turn-text turn))
                          (plusp (length (chat-turn-text turn))))
                 (setf last-text (chat-turn-text turn))))
             (let ((calls (chat-turn-tool-calls turn)))
               (when (null calls)
                 (return (values messages last-text)))
               (dolist (call calls)
                 (check-turn-interrupt)
                 (let* ((name (tool-call-name call))
                        (arguments-json (tool-call-arguments call))
                        (tool (find-active-tool name tools))
                        (summary (summarize-tool-call name arguments-json))
                        (start (get-internal-real-time)))
                   (ui-tool-call ui name summary)
                   (multiple-value-bind (result success warning)
                       (multiple-value-bind (allowed denial)
                           (tool-permission-check settings name summary confirm-fn
                                                  :arguments-json arguments-json)
                         (if (not allowed)
                             (values denial nil nil)
                             (if tool
                                 (execute-tool tool arguments-json context)
                                 (values (format nil "ERROR: unknown tool ~S." name) nil nil))))
                     (check-turn-interrupt)
                     (let ((elapsed (elapsed-seconds start)))
                       (ui-tool-result ui success result elapsed)
                       (when warning
                         (ui-warning ui "~A" warning))
                       (setf messages
                             (append messages
                                     (list (list :role :tool
                                                 :id (tool-call-id call)
                                                 :name name
                                                 :content result))))))))
               (when (string= (settings-follow-up-mode settings) "manual")
                 (return (values messages last-text))))))
      (ui-assistant-end ui))))
