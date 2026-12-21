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
Use the provided tools to inspect and modify the project. Read files before editing them. Prefer edit_file for small changes and write_file for new files. Use bash for builds and tests. Verify your work instead of claiming success without evidence. Tool output may be truncated, so request narrower ranges when needed. Never print secrets from environment variables or files.~%~
When starting a task that has a plan, call update_plan first to write the plan in markdown (PLAN.md) and populate the right-hand TODO sidebar. Keep the TODO statuses current as work proceeds, marking finished items completed so the harness renders them as ~~item~~.~%~%~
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
             ((string= tool-name "update_plan")
              "plan and TODOs")
             ((string= tool-name "ask_user")
              (funcall field "question"))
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
      (when (and (eq (plist-value message :role) :user)
                 current
                 (not (plist-value message :summary)))
        (push (nreverse current) groups)
        (setf current nil))
      (push message current))
    (when current
      (push (nreverse current) groups))
    (nreverse groups)))

;;;; Conversation compression

(defun compression-threshold-tokens (settings)
  "Token usage at which automatic compression triggers."
  (max 1 (floor (* (settings-context-length settings)
                    (settings-compression-threshold settings))
                100)))

(defun compression-due-p (settings system messages)
  (let ((mode (settings-compression settings)))
    (cond
      ((string= mode "off") nil)
      ((string= mode "on") t)
      ((string= mode "auto")
       (>= (estimate-context-tokens system messages)
           (compression-threshold-tokens settings)))
      (t nil))))

(defun compression-message-line (message)
  (let ((role (plist-value message :role))
        (text (or (plist-value message :text) ""))
        (content (or (plist-value message :content) "")))
    (case role
      (:user
       (concat (if (plist-value message :summary) "Earlier summary: " "User: ")
               (truncate-string text 4000)))
      (:assistant
       (let ((line (concat "Assistant: "
                           (truncate-string (or text "") 4000)))
             (calls (plist-value message :tool-calls)))
         (dolist (call calls)
           (setf line
                 (concat line
                         (format nil "~%[tool call ~A: ~A]"
                                 (tool-call-name call)
                                 (truncate-string (tool-call-arguments call) 500)))))
         line))
      (:tool
       (format nil "Tool ~A: ~A"
               (or (plist-value message :name) "tool")
               (truncate-string content 4000)))
      (t (truncate-string (format nil "~A" (or text content)) 4000)))))

(defun compression-transcript-text (messages max-chars)
  (let ((lines '())
        (used 0)
        (limit (max 1000 max-chars)))
    (dolist (message messages)
      (let ((line (compression-message-line message)))
        (if (<= (+ used (length line) 1) limit)
            (progn
              (push line lines)
              (incf used (1+ (length line))))
            (progn
              (when (plusp (length line))
                (push "[... transcript truncated ...]" lines))
              (return)))))
    (let ((text (format nil "~{~A~^~%~}" (nreverse lines))))
      (truncate-string text limit))))

(defun summarize-transcript-with-provider (provider settings transcript
                                           &key on-usage)
  "Ask the active provider to summarize TRANSCRIPT without tools."
  (let* ((context-length (max 1024 (settings-context-length settings)))
         (summary-settings (copy-settings settings))
         (max-tokens (min (settings-compression-max-tokens settings)
                          (settings-max-tokens settings)
                          (max 1 (floor context-length 4)))))
    (setf (settings-max-tokens summary-settings) max-tokens
          (settings-thinking summary-settings) "low"
          (settings-fast-mode summary-settings) t
          (settings-ultrafast-mode summary-settings) nil)
    (let ((turn
            (chat provider summary-settings
                  "You compress coding-agent conversations into concise context summaries. Preserve user goals, decisions, constraints, file paths, code details, tool outcomes, errors, and open tasks. Do not invent facts. Return only the summary."
                  (list (list :role :user
                              :text (concat "[Conversation transcript to compress]\n"
                                            transcript)))
                  nil
                  (lambda (chunk)
                    (declare (ignore chunk))))))
      (when (and on-usage (chat-turn-usage turn))
        (funcall on-usage (chat-turn-usage turn) turn))
      (chat-turn-text turn))))

(defun compress-messages-for-context (settings system messages
                                      &key summarize-fn force)
  "Compress older complete turns into a summary, preserving recent turns.
Returns (values messages compressed-p compressed-turn-count tokens-before tokens-after)."
  (let ((before (estimate-context-tokens system messages)))
    (cond
      ((null summarize-fn)
       (values messages nil 0 before before))
      ((and (not force)
            (not (compression-due-p settings system messages)))
       (values messages nil 0 before before))
      (t
       (let* ((groups (group-messages-by-turn messages))
              (keep (max 1 (settings-compression-keep-turns settings)))
              (count (length groups)))
         (if (<= count keep)
             (values messages nil 0 before before)
             (let* ((older (subseq groups 0 (- count keep)))
                    (recent (subseq groups (- count keep)))
                    (older-messages
                      (loop for group in older append group))
                    (max-chars (max 2000
                                    (* 3 (compression-threshold-tokens settings))))
                    (transcript
                      (compression-transcript-text older-messages max-chars))
                    (summary (funcall summarize-fn transcript))
                    (summary (and (stringp summary) (trim-string summary))))
               (if (or (null summary) (string-empty-p summary))
                   (values messages nil 0 before before)
                   (let* ((summary-text
                            (format nil
                                    "[Earlier conversation summary — ~D turn~:P compressed]~%~A"
                                    (length older) summary))
                          (new-messages
                            (cons (list :role :user
                                        :text summary-text
                                        :summary t)
                                  (loop for group in recent append group)))
                          (after (estimate-context-tokens system new-messages)))
                     (values new-messages t (length older) before after))))))))))

(defun maybe-compress-messages (provider settings system messages ui on-usage)
  "Compress MESSAGES when the configured mode/threshold requires it.
Returns (values messages compressed-p)."
  (if (or (null messages)
          (string= (settings-compression settings) "off")
          (not (compression-due-p settings system messages))
          (<= (length (group-messages-by-turn messages))
              (max 1 (settings-compression-keep-turns settings))))
      (values messages nil)
      (handler-case
          (multiple-value-bind (new-messages compressed count before after)
              (compress-messages-for-context
               settings system messages
               :summarize-fn
               (lambda (transcript)
                 (summarize-transcript-with-provider
                  provider settings transcript :on-usage on-usage)))
            (when compressed
              (ui-info ui
                       "Compressed ~D older conversation turn~:P into a summary (~D → ~D tokens)."
                       count before after))
            (values new-messages compressed))
        (common-harness-error (condition)
          (ui-warning ui "Context compression skipped: ~A"
                      (common-harness-error-message condition))
          (values messages nil))
        (error (condition)
          (ui-warning ui "Context compression skipped: ~A" condition)
          (values messages nil)))))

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

(defun permission-confirm-answer (confirm-fn prompt)
  "Interpret a CONFIRM-FN answer. Returns (values allowed-p always-allow-p)."
  (let ((answer (and confirm-fn (funcall confirm-fn prompt))))
    (cond
      ((or (eq answer t) (eq answer :allow))
       (values t nil))
      ((eq answer :always-allow)
       (values t t))
      (t
       (values nil nil)))))

(defun tool-permission-check (settings tool-name summary confirm-fn
                              &key arguments-json session-allowed-fn)
  "Return (values allowed-p denial-message always-allowed-p). Basic read-only
shell commands are allowed without prompting; sensitive commands follow the
permission mode. SESSION-ALLOWED-FN reports tools already always-allowed for
the current conversation."
  (let ((agent (settings-agent settings))
        (mode (settings-permissions settings)))
    (cond
      ((not (agent-allows-tool-p agent tool-name))
       (values nil (format nil "ERROR: tool ~A is not available to agent ~A."
                           tool-name (agent-profile-name agent))))
      ((string= tool-name "bash")
       (let* ((command (shell-command-from-arguments arguments-json))
              (trimmed-command
                (string-left-trim '(#\Space #\Tab) (or command "")))
              (safe-p (and command (shell-command-safe-p command))))
         (when (and (plusp (length trimmed-command))
                    (char= (char trimmed-command 0) #\!))
           (return-from tool-permission-check
             (values nil (format nil "Syntax error: shell commands must not start with '!': ~A"
                                 command))))
         (cond
           (safe-p (values t nil))
           ((string= mode "readonly")
            (values nil "ERROR: permission denied: sensitive shell command in readonly mode."))
           ((string= mode "ask")
            (cond
              ((and session-allowed-fn (funcall session-allowed-fn tool-name))
               (values t nil))
              (t
               (let ((prompt (format nil "Allow bash~@[ · ~A~]?"
                                     (or command summary))))
                 (multiple-value-bind (allowed always)
                     (permission-confirm-answer confirm-fn prompt)
                   (if allowed
                       (values t nil always)
                       (values nil "ERROR: permission denied: permission mode is ask.")))))))
           (t (values t nil)))))
      ((and (string= mode "readonly") (mutating-tool-p tool-name))
       (values nil "ERROR: permission denied: permission mode is readonly."))
      ((and (string= mode "ask") (mutating-tool-p tool-name))
       (cond
         ((and session-allowed-fn (funcall session-allowed-fn tool-name))
          (values t nil))
         (t
          (let ((prompt (format nil "Allow ~A~@[ · ~A~]?"
                                tool-name summary)))
            (multiple-value-bind (allowed always)
                (permission-confirm-answer confirm-fn prompt)
              (if allowed
                  (values t nil always)
                  (values nil "ERROR: permission denied: permission mode is ask.")))))))
      (t
       (values t nil)))))

(defun run-agent-turn (settings provider system messages skills ui
                       &key confirm-fn on-usage session-allowed-fn
                         on-always-allow)
  (let ((tools (active-tools settings))
        (context (make-tool-context :settings settings :skills skills :ui ui))
        (steps 0)
        (last-text nil))
    (ui-begin-assistant-turn ui)
    (unwind-protect
         (loop
          (check-turn-interrupt)
          (multiple-value-bind (compressed-messages compressed-p)
              (maybe-compress-messages provider settings system messages ui on-usage)
            (declare (ignore compressed-p))
            (setf messages compressed-messages))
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
                   (ui-tool-call ui name summary :arguments arguments-json)
                   (multiple-value-bind (result success warning metadata)
                       (multiple-value-bind (allowed denial always-allowed)
                           (progn
                             (multiple-value-bind (allowed denial always)
                                 (tool-permission-check
                                  settings name summary confirm-fn
                                  :arguments-json arguments-json
                                  :session-allowed-fn session-allowed-fn)
                               (when (and always on-always-allow)
                                 (funcall on-always-allow name))
                               (values allowed denial always)))
                         (declare (ignore always-allowed))
                         (if (not allowed)
                             (values denial nil nil)
                             (if tool
                                 (execute-tool tool arguments-json context)
                                 (values (format nil "ERROR: unknown tool ~S." name) nil nil))))
                      (check-turn-interrupt)
                      (let ((elapsed (elapsed-seconds start)))
                        (ui-tool-result ui success result elapsed
                                        :metadata metadata)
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
