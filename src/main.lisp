(in-package #:common-harness)

(defstruct cli
  settings-path
  provider
  model
  agent
  thinking
  context-length
  permissions
  prompt
  skills-dirs
  no-color
  resume-file
  help
  version)

(defun parse-cli-integer (value option)
  (handler-case
      (parse-integer (trim-string value))
    (error ()
      (error 'common-harness-error
             :message (format nil "~A needs an integer value." option)))))

(defun parse-command-line (arguments)
  (let ((cli (make-cli :skills-dirs '())))
    (loop while arguments
          for argument = (pop arguments)
          do (cond
               ((string= argument "--")
                nil)
               ((member argument '("--help" "-h") :test #'string=)
                (setf (cli-help cli) t))
               ((member argument '("--version" "-v") :test #'string=)
                (setf (cli-version cli) t))
               ((string= argument "--provider")
                (let ((value (pop arguments)))
                  (unless value
                    (error 'common-harness-error :message "--provider needs a value."))
                  (setf (cli-provider cli) value)))
               ((string= argument "--model")
                (let ((value (pop arguments)))
                  (unless value
                    (error 'common-harness-error :message "--model needs a value."))
                  (setf (cli-model cli) value)))
               ((string= argument "--agent")
                (let ((value (pop arguments)))
                  (unless value
                    (error 'common-harness-error :message "--agent needs a value."))
                  (setf (cli-agent cli) value)))
               ((string= argument "--thinking")
                (let ((value (pop arguments)))
                  (unless value
                    (error 'common-harness-error :message "--thinking needs a value."))
                  (setf (cli-thinking cli) value)))
               ((string= argument "--permissions")
                (let ((value (pop arguments)))
                  (unless value
                    (error 'common-harness-error :message "--permissions needs a value."))
                  (setf (cli-permissions cli) value)))
               ((string= argument "--context-length")
                (let ((value (pop arguments)))
                  (unless value
                    (error 'common-harness-error :message "--context-length needs a value."))
                  (setf (cli-context-length cli)
                        (parse-cli-integer value "--context-length"))))
               ((string= argument "--settings")
                (let ((value (pop arguments)))
                  (unless value
                    (error 'common-harness-error :message "--settings needs a path."))
                  (setf (cli-settings-path cli) value)))
               ((string= argument "--skills-dir")
                (let ((value (pop arguments)))
                  (unless value
                    (error 'common-harness-error :message "--skills-dir needs a path."))
                  (setf (cli-skills-dirs cli)
                        (append (cli-skills-dirs cli) (list value)))))
               ((member argument '("--prompt" "-p") :test #'string=)
                (let ((value (pop arguments)))
                  (unless value
                    (error 'common-harness-error :message "--prompt needs a value."))
                  (setf (cli-prompt cli) value)))
               ((string= argument "--no-color")
                (setf (cli-no-color cli) t))
               ((string= argument "--resume-file")
                (let ((value (pop arguments)))
                  (unless value
                    (error 'common-harness-error :message "--resume-file needs a path."))
                  (setf (cli-resume-file cli) value)))
               (t
                (error 'common-harness-error
                       :message (format nil "Unknown option ~S. Try --help." argument)))))
    cli))

(defun print-provider-table (&optional (stream *standard-output*))
  (dolist (provider (default-provider-catalog))
    (let ((envs (provider-api-key-envs provider)))
      (format stream "  ~12A ~A · ~A~%"
              (provider-name provider)
              (cond
                ((null envs) "(no API key required)")
                ((provider-api-key-required provider)
                 (format nil "~{~A~^ or ~}" envs))
                (t (format nil "optional: ~{~A~^ or ~}" envs)))
              (provider-base-url provider)))))

(defun print-help (&optional (stream *standard-output*))
  (format stream "~A — a coding agent in Common Lisp~%~%" +release-name+)
  (format stream "Usage: cm [options]~%~%")
  (format stream "Options:~%")
  (format stream "  --provider NAME       Provider to use (default: settings or deepseek)~%")
  (format stream "  --model ID            Override the provider model~%")
  (format stream "  --agent NAME          Built-in agent (expert, planner, general, explorer, toolmaker, teacher)~%")
  (format stream "  --thinking LEVEL      Thinking effort: low, high, or max~%")
  (format stream "  --context-length N    Custom context window in tokens~%")
  (format stream "  --permissions MODE    allow, ask, or readonly~%")
  (format stream "  --settings PATH       Settings JSON path~%")
  (format stream "  --skills-dir PATH     Add a skills directory (repeatable)~%")
  (format stream "  --prompt TEXT, -p     Run one prompt non-interactively and exit~%")
  (format stream "  --no-color            Disable ANSI colors~%")
  (format stream "  --resume-file PATH    Resume a conversation snapshot (internal)~%")
  (format stream "  --help, -h            Show this help~%")
  (format stream "  --version, -v         Show version~%~%")
  (format stream "Providers and API key environment variables:~%")
  (print-provider-table stream)
  (format stream "~%Settings resolve from --settings, COMMON_HARNESS_SETTINGS, ./settings.json,~%")
  (format stream "then ~~/.config/common-harness/settings.json. A default file is created.~%")
  (format stream "API keys can be supplied with /login or the listed environment variables.~%~%")
  (format stream "Interactive commands (case-insensitive): /settings, /provider, /model,~%")
  (format stream "/switch, /thinking, /capabilities, /context, /permissions, /login, /logout,~%")
  (format stream "/identity, /skills, /skill, /session, /sessions, /reload, /new,~%")
  (format stream "/clean, /clear, /copyright, /update, /restart, /help, /wq.~%")
  (format stream "Prefix !command runs a local shell command; @TEXT sends TEXT to the model.~%"))

(defun print-version (&optional (stream *standard-output*))
  (format stream "~A~%" +release-name+))

(defstruct dialog
  name
  messages
  session-name)

(defstruct runtime
  settings
  skills
  ui
  messages
  system
  cli
  session-name
  logged-in-provider
  interactive-p
  cost-total
  cost-available-p
  total-input-tokens
  total-output-tokens
  usage-reset-p
  last-prompt
  dialogs
  current-dialog-index
  history
  restart-requested-p
  restart-file
  always-allowed)

(defun runtime-session-title (runtime)
  "Return the display title for the current session/dialog."
  (let ((name (runtime-session-name runtime)))
    (if (and (stringp name) (not (string-empty-p name)))
        name
        (let* ((index (or (runtime-current-dialog-index runtime) 0))
               (dialog (nth index (runtime-dialogs runtime))))
          (or (and dialog (dialog-name dialog)) "dialog 1")))))

(defun runtime-display-cost (runtime)
  (let ((tokens (+ (or (runtime-total-input-tokens runtime) 0)
                   (or (runtime-total-output-tokens runtime) 0))))
    (if (plusp tokens)
        (when (runtime-cost-available-p runtime)
          (or (runtime-cost-total runtime) 0.0d0))
        0.0d0)))

(defun runtime-usage-visible-p (runtime)
  "True when the current provider has a completed login for usage display."
  (let* ((settings (runtime-settings runtime))
         (provider (settings-provider settings))
         (provider-name (settings-provider-name settings)))
    (and provider
         (or (member (provider-credential-source provider) '(:stored :env))
             (and (stringp (runtime-logged-in-provider runtime))
                  (string= (runtime-logged-in-provider runtime)
                           provider-name))))))

(defun reset-runtime-usage (runtime)
  "Reset displayed session usage counters to zero."
  (setf (runtime-total-input-tokens runtime) 0
        (runtime-total-output-tokens runtime) 0
        (runtime-cost-total runtime) 0.0d0
        (runtime-cost-available-p runtime) nil
        (runtime-usage-reset-p runtime) t)
  (let ((ui (runtime-ui runtime)))
    (when ui
      (setf (ui-context-used ui) 0
            (ui-session-cost ui) 0.0d0)))
  runtime)

(defun refresh-ui-status (runtime)
  (let ((ui (runtime-ui runtime)))
    (when ui
      (setf (ui-session-title ui) (runtime-session-title runtime)
            (ui-context-used ui)
            (if (runtime-usage-reset-p runtime)
                0
                (estimate-context-tokens (runtime-system runtime)
                                         (runtime-messages runtime)))
            (ui-session-cost ui)
            (runtime-display-cost runtime)
            (ui-usage-visible-p ui)
            (runtime-usage-visible-p runtime))
      (ui-render ui))))

(defun record-usage (runtime usage)
  (let* ((settings (runtime-settings runtime))
         (provider (settings-provider settings))
         (model (settings-model settings))
         (cost (usage-cost provider model usage)))
    (setf (runtime-usage-reset-p runtime) nil)
    (incf (runtime-total-input-tokens runtime) (usage-input-tokens usage))
    (incf (runtime-total-output-tokens runtime) (usage-output-tokens usage))
    (when cost
      (incf (runtime-cost-total runtime) cost)
      (setf (runtime-cost-available-p runtime) t))
    (refresh-ui-status runtime)))

(defun refresh-system-prompt (runtime)
  (setf (runtime-system runtime)
        (make-system-prompt (runtime-settings runtime)
                            (runtime-skills runtime))))

;;;; Prompt history

(defun load-prompt-history (settings)
  (when (settings-prompt-history settings)
    (let ((path (settings-history-path settings)))
      (when (probe-file path)
        (handler-case
            (let ((value (parse-json (uiop:read-file-string path :external-format :utf-8))))
              (if (vectorp value)
                  (loop for item across value
                        when (stringp item)
                          collect item)
                  nil))
          (error () nil))))))

(defun save-prompt-history (settings history)
  (when (settings-prompt-history settings)
    (handler-case
        (let* ((limited (last history (min 200 (length history))))
               (raw (coerce limited 'simple-vector)))
          (write-settings-file (settings-history-path settings) raw))
      (error () nil))))

(defun record-prompt-history (runtime prompt)
  (when (and (settings-prompt-history (runtime-settings runtime))
             (stringp prompt)
             (not (string-empty-p (trim-string prompt))))
    (let ((history (runtime-history runtime)))
      (unless (and history
                   (string= (car (last history)) prompt))
        (setf history (append history (list prompt))))
      (setf (runtime-history runtime) history)
      (save-prompt-history (runtime-settings runtime) history)
      (ui-set-history (runtime-ui runtime) history))))

;;;; Dialogs

(defun new-dialog (name)
  (make-dialog :name name :messages nil :session-name nil))

(defun dialog-name-for-index (index)
  (format nil "dialog ~D" (1+ index)))

(defun sync-current-dialog (runtime)
  (let ((dialog (nth (runtime-current-dialog-index runtime)
                     (runtime-dialogs runtime))))
    (when dialog
      (setf (dialog-messages dialog) (runtime-messages runtime)
            (dialog-session-name dialog) (runtime-session-name runtime))))
  runtime)

(defun load-dialog-into-runtime (runtime index)
  (let ((dialog (nth index (runtime-dialogs runtime))))
    (when dialog
      (setf (runtime-current-dialog-index runtime) index
            (runtime-messages runtime) (dialog-messages dialog)
            (runtime-session-name runtime) (dialog-session-name dialog))))
  runtime)

(defun reset-dialog-view (runtime)
  (let ((ui (runtime-ui runtime)))
    (when ui
      (ui-clear-plan ui))
    (when (ui-fullscreen-p ui)
      (ui-clear-transcript ui)
      (ui-banner ui (runtime-skills runtime)))))

(defun maybe-cleanup-expired-sessions (settings)
  "Delete saved sessions past the configured retention window, if enabled."
  (when (plusp (settings-session-retention-days settings))
    (ignore-errors (cleanup-expired-sessions settings))))

(defun runtime-session-sidebar-entries (runtime)
  "Build the Session column entries: active/current session first, then saved
conversations ordered by most recently updated."
  (let* ((settings (runtime-settings runtime))
         (session-name (runtime-session-name runtime))
         (entries
           (list (list :name (runtime-session-title runtime)
                       :active t
                       :message-count (length (runtime-messages runtime)))))
         (saved (progn
                  (maybe-cleanup-expired-sessions settings)
                  (handler-case (list-sessions settings) (error () nil)))))
    (dolist (summary saved)
      (unless (and session-name
                   (string= session-name (session-summary-name summary)))
        (push (list :name (session-summary-name summary)
                    :active nil
                    :message-count (session-summary-message-count summary)
                    :updated (session-summary-updated summary))
              entries)))
    (nreverse entries)))

(defun refresh-session-sidebar (runtime)
  "Update the header session title and cached Session column entries."
  (let ((ui (runtime-ui runtime)))
    (when ui
      (setf (ui-session-title ui) (runtime-session-title runtime)
            (ui-session-sidebar-entries ui)
            (runtime-session-sidebar-entries runtime)))))

;;;; Turn watcher for ESC interrupt and F5 retry

(defun watcher-read-char (seconds)
  (read-stdin-char (or seconds 0)))

(defun watcher-handle-escape (settings)
  (let ((next (watcher-read-char 0.02)))
    (cond
      ((null next)
       (request-turn-interrupt)
       (when (string= (settings-steering-mode settings) "interrupt")
         (terminate-active-subprocess)))
      ((char= next #\[)
       (let ((sequence
               (let ((characters '()))
                 (loop for character = (watcher-read-char 0.05)
                       while character
                       do (push character characters)
                          when (or (<= #x40 (char-code character) #x7E))
                            return (coerce (nreverse characters) 'string)))))
         (cond
           ((string= sequence "15~")
            (request-turn-retry)
            (request-turn-interrupt)
            (terminate-active-subprocess))
           (t
            (queue-input-char #\Escape)
            (queue-input-char #\[)
            (loop for character across sequence
                  do (queue-input-char character))))))
      (t
       (queue-input-char #\Escape)
       (queue-input-char next)))))

(defun start-turn-watcher (settings ui)
  (when (and (ui-fullscreen-p ui)
             (ui-raw-mode-p ui))
    (clear-pending-input)
    (setf *watcher-paused* nil)
    #+sb-thread
    (let* ((stop-cell (list nil))
           (next-title-frame (get-internal-real-time))
           (thread
             (sb-thread:make-thread
              (lambda ()
                (loop while (not (car stop-cell))
                      do (let ((now (get-internal-real-time)))
                           (unless *watcher-paused*
                             (let ((character (read-stdin-char 0)))
                               (when character
                                 (cond
                                   ((char= character #\Escape)
                                    (watcher-handle-escape settings))
                                   ((= (char-code character) 5)
                                    (ui-toggle-thinking-expanded ui))
                                   (t
                                    (queue-input-char character))))))
                           (when (and (eq (ui-title-state ui) :running)
                                      (>= now next-title-frame))
                             (setf next-title-frame
                                   (+ now (round (* 0.14
                                                    internal-time-units-per-second))))
                             (ui-animate-title ui)
                             (when (ui-session-sidebar-visible-p ui)
                               (ui-render ui))))
                         (sleep 0.02)))
              :name "common-harness-input-watcher")))
      (list :thread thread :stop-cell stop-cell))
    #-sb-thread nil))

(defun stop-turn-watcher (watcher)
  (when watcher
    (let ((stop-cell (getf watcher :stop-cell)))
      (when stop-cell
        (setf (car stop-cell) t)))
    #+sb-thread
    (let ((thread (getf watcher :thread)))
      (when thread
        (loop repeat 30 while (sb-thread:thread-alive-p thread)
              do (sleep 0.01))
        (when (sb-thread:thread-alive-p thread)
          (ignore-errors (sb-thread:terminate-thread thread)))))))

(defun load-runtime (cli)
  (let* ((settings
           (load-settings
            :settings-path (cli-settings-path cli)
            :provider (cli-provider cli)
            :model (cli-model cli)
            :agent (cli-agent cli)
            :thinking (cli-thinking cli)
            :context-length (cli-context-length cli)
            :permissions (cli-permissions cli)
            :skills-dirs (cli-skills-dirs cli)
            :no-color (cli-no-color cli)))
         (skills-and-warnings (multiple-value-list
                               (load-skills (settings-skills-dirs settings))))
         (skills (first skills-and-warnings))
         (warnings (second skills-and-warnings))
         (ui (make-ui settings))
         (system (make-system-prompt settings skills))
         (history (load-prompt-history settings))
         (initial-provider (settings-provider settings))
         (initial-login
           (when (and initial-provider
                      (member (provider-credential-source initial-provider)
                              '(:stored :env)))
             (settings-provider-name settings)))
         (runtime (make-runtime :settings settings
                                :skills skills
                                :ui ui
                                :messages nil
                                :system system
                                :cli cli
                                :session-name nil
                                :logged-in-provider initial-login
                                :interactive-p nil
                                :cost-total 0.0d0
                                :cost-available-p nil
                                :total-input-tokens 0
                                :total-output-tokens 0
                                :usage-reset-p t
                                :last-prompt nil
                                :dialogs (list (new-dialog "dialog 1"))
                                :current-dialog-index 0
                                :history history)))
    (maybe-cleanup-expired-sessions settings)
    (setf (ui-session-refresh-fn ui)
          (lambda () (refresh-session-sidebar runtime)))
    (when (cli-resume-file cli)
      (let ((path (expand-path (cli-resume-file cli))))
        (when (probe-file path)
          (let* ((document (read-session-document path))
                 (messages (session-document-to-messages document))
                 (stored-name (jget document "name")))
            (setf (runtime-messages runtime) messages
                  (runtime-session-name runtime)
                  (and (stringp stored-name)
                       (not (string-empty-p stored-name))
                       stored-name))
             (sync-current-dialog runtime)
             (ignore-errors (delete-file path))))))
    (ui-set-history ui history)
    (refresh-session-sidebar runtime)
    (dolist (warning warnings)
      (ui-warning ui "~A" warning))
    (refresh-ui-status runtime)
    runtime))

(defun reload-skills (runtime)
  (multiple-value-bind (skills warnings)
      (load-skills (settings-skills-dirs (runtime-settings runtime)))
    (setf (runtime-skills runtime) skills)
    (refresh-system-prompt runtime)
    (dolist (warning warnings)
      (ui-warning (runtime-ui runtime) "~A" warning))
    skills))

(defun send-user-message (runtime text &key confirm-fn session-allowed-fn
                                             on-always-allow)
  (let* ((ui (runtime-ui runtime))
         (settings (runtime-settings runtime))
         (previous-messages (runtime-messages runtime)))
    (setf (runtime-messages runtime)
          (append (runtime-messages runtime)
                  (list (list :role :user :text text)))
          (runtime-usage-reset-p runtime) nil)
    (refresh-ui-status runtime)
    (ui-set-title-state ui :running)
    (unwind-protect
         (handler-case
             (multiple-value-bind (messages last-text)
                 (run-agent-turn settings
                                 (settings-provider settings)
                                 (runtime-system runtime)
                                 (runtime-messages runtime)
                                 (runtime-skills runtime)
                                 ui
                                 :confirm-fn confirm-fn
                                 :session-allowed-fn session-allowed-fn
                                 :on-always-allow on-always-allow
                                 :on-usage (lambda (usage turn)
                                             (declare (ignore turn))
                                             (record-usage runtime usage)))
               (setf (runtime-messages runtime) messages)
               (sync-current-dialog runtime)
               (when (runtime-session-name runtime)
                 (handler-case
                     (save-session settings (runtime-session-name runtime) messages)
                   (error (condition)
                     (ui-warning ui "Could not auto-save session ~A: ~A"
                                 (runtime-session-name runtime) condition))))
               (refresh-session-sidebar runtime)
               (refresh-ui-status runtime)
               (when (and (stringp last-text)
                          (string= (agent-profile-name (settings-agent settings))
                                   "planner"))
                 (ui-info ui "If you need to execute this plan, switch to the expert agent (/switch expert or Shift+Tab)."))
               last-text)
           (harness-interrupted (condition)
             (setf (runtime-messages runtime) previous-messages)
             (sync-current-dialog runtime)
             (refresh-ui-status runtime)
             (error condition)))
      (ui-set-title-state ui :done))))

(defun interactive-send (runtime text)
  (handler-case
      (send-user-message
       runtime text
       :confirm-fn (when (runtime-interactive-p runtime)
                     (lambda (prompt)
                       (ui-confirm (runtime-ui runtime) prompt
                                   :title "Permissions Required"
                                   :dock t
                                   :return-always t)))
       :session-allowed-fn
       (when (runtime-interactive-p runtime)
         (lambda (tool-name)
           (member tool-name (runtime-always-allowed runtime)
                   :test #'string=)))
       :on-always-allow
       (when (runtime-interactive-p runtime)
         (lambda (tool-name)
           (setf (runtime-always-allowed runtime)
                 (adjoin tool-name (runtime-always-allowed runtime)
                         :test #'string=)))))
    (harness-interrupted ()
      (ui-warning (runtime-ui runtime) "Interrupted.")
      nil)
    (common-harness-error (condition)
      (ui-error (runtime-ui runtime) "~A"
                (common-harness-error-message condition))
      nil)
    (error (condition)
      (ui-error (runtime-ui runtime) "Unexpected error: ~A" condition)
      nil)))

(defun command-parts (line)
  (let* ((body (subseq line 1))
         (space (position-if (lambda (character)
                               (member character '(#\Space #\Tab)))
                             body)))
    (if space
        (values (subseq body 0 space)
                (trim-string (subseq body (1+ space))))
        (values body ""))))

(defun split-first-word (text)
  (let ((trimmed (trim-string text)))
    (let ((space (position-if (lambda (character)
                                (member character '(#\Space #\Tab)))
                              trimmed)))
      (if space
          (values (subseq trimmed 0 space)
                  (trim-string (subseq trimmed (1+ space))))
          (values trimmed "")))))

(defun parse-command-integer (text label &key (minimum 1))
  (let ((value (handler-case
                   (parse-integer (trim-string text))
                 (error ()
                   (error 'common-harness-error
                          :message (format nil "~A must be an integer." label))))))
    (when (< value minimum)
      (error 'common-harness-error
             :message (format nil "~A must be at least ~D." label minimum)))
    value))

(defun provider-auth-label (provider)
  (case (provider-credential-source provider)
    (:stored "key:stored")
    (:env "key:env")
    (:missing "key:missing")
    (t "key:none")))

(defun provider-auth-color (provider)
  (case (provider-credential-source provider)
    (:stored "32")
    (:env "32")
    (:missing "33")
    (t "2")))

(defun show-provider-list (ui settings)
  (ui-info ui "Providers (current: ~A):" (settings-provider-name settings))
  (dolist (name (settings-provider-names settings))
    (let* ((provider (lookup-provider (settings-providers settings) name))
           (current-p (string= name (settings-provider-name settings)))
           (authorized-p (provider-authorized-p provider)))
      (ui-write ui "  ~A~12A ~12A ~A~%"
                (if current-p ">" " ")
                name
                (paint ui (provider-auth-label provider)
                       (provider-auth-color provider))
                (if authorized-p
                    (or (and current-p (settings-model settings))
                        (provider-default-model provider)
                        "(set a model)")
                    (paint ui "(not logged in)" "2"))))))

(defun show-login-provider-list (ui settings)
  (ui-info ui "Providers and login status (current: ~A):"
           (settings-provider-name settings))
  (dolist (name (settings-provider-names settings))
    (let* ((provider (lookup-provider (settings-providers settings) name))
           (current-p (string= name (settings-provider-name settings)))
           (status
             (case (provider-credential-source provider)
               (:stored "logged in (stored key)")
               (:env "logged in (environment key)")
               (:missing "not logged in")
               (t "no API key required"))))
      (ui-write ui "  ~A ~16A ~A~%"
                (if current-p ">" " ")
                name
                (paint ui status
                       (if (provider-authorized-p provider) "32" "2"))))))

(defun show-model-index-list (ui provider settings)
  (let ((models (provider-models provider))
        (current (settings-model settings)))
    (ui-info ui "Models for ~A (~A):"
             (provider-label provider) (provider-name provider))
    (loop for model in models
          for index from 1
          do (let ((current-p (and current (string= model current))))
               (ui-write ui "  ~3D. ~A~A~%"
                         index
                         (if current-p
                             (paint ui (strip-ansi model) "1")
                             (strip-ansi model))
                         (if current-p "  (current)" ""))))))

(defun parse-model-index (text model-count)
  (let ((trimmed (trim-string text)))
    (when (and (plusp (length trimmed))
               (every #'digit-char-p trimmed))
      (let ((index (parse-integer trimmed)))
        (when (<= 1 index model-count)
          index)))))

(defun select-provider-model-by-index (settings provider index)
  (let ((models (provider-models provider)))
    (unless models
      (error 'common-harness-error
             :message (format nil "No model list loaded for ~A; log in first."
                              (provider-name provider))))
    (unless (and (integerp index) (<= 1 index (length models)))
      (error 'common-harness-error
             :message (format nil "Model index must be between 1 and ~D."
                              (length models))))
    (let ((model (nth (1- index) models)))
      (select-settings-model settings model)
      model)))

(defun refresh-provider-models (provider &key (idle-timeout 30))
  (handler-case
      (let ((models (funcall (or *provider-model-fetcher* #'fetch-provider-models)
                             provider :idle-timeout idle-timeout)))
        (setf (provider-models provider) models)
        models)
    (error (condition)
      (setf (provider-models provider) nil)
      (error condition))))

(defun show-agent-list (ui settings)
  (ui-info ui "Agents (current: ~A):" (agent-profile-name (settings-agent settings)))
  (dolist (name (agent-name-list (settings-agents settings)))
    (let ((agent (lookup-agent (settings-agents settings) name)))
      (ui-write ui "  ~A~10A ~A~@[ · tools: ~A~]~%"
                (if (string= name (agent-profile-name (settings-agent settings)))
                    ">"
                    " ")
                name
                (agent-profile-description agent)
                (let ((tools (agent-profile-tools agent)))
                  (and tools (format nil "~{~A~^, ~}" tools)))))))

(defun show-session-list (ui settings current-name)
  (maybe-cleanup-expired-sessions settings)
  (let ((sessions (list-sessions settings)))
    (if sessions
        (progn
          (ui-info ui "Sessions (~A):"
                   (uiop:native-namestring (settings-sessions-dir settings)))
          (dolist (session sessions)
            (ui-write ui "  ~A~16A ~4D msgs  ~A~@[ · ~A/~A~]~@[ · agent ~A~]~%"
                      (if (and current-name
                               (string= current-name (session-summary-name session)))
                          ">"
                          " ")
                      (session-summary-name session)
                      (session-summary-message-count session)
                      (session-summary-updated session)
                      (session-summary-provider session)
                      (session-summary-model session)
                      (session-summary-agent session))))
        (ui-info ui "No saved sessions."))))

(defun recompute-ui-color (ui settings)
  (setf (ui-color ui)
        (and (settings-color settings)
             (interactive-stream-p (ui-stream ui))
             (not (uiop:getenv "NO_COLOR")))))

(defun apply-setting-value (runtime key-text value)
  (let* ((settings (runtime-settings runtime))
         (ui (runtime-ui runtime))
         (key (normalize-setting-key key-text)))
    (cond
      ((string= key "provider")
       (let* ((provider (select-settings-provider settings value)))
         (setf (ui-settings ui) settings)
         (if (settings-model settings)
             (format nil "Provider: ~A · model: ~A~%~A"
                     (provider-name provider)
                     (settings-model settings)
                     (settings-model-line settings))
             (format nil "Provider: ~A (no default model; use /model ID)"
                     (provider-name provider)))))
      ((string= key "model")
       (select-settings-model settings value)
       (setf (ui-settings ui) settings)
       (settings-model-line settings))
      ((string= key "agent")
       (let ((agent (select-settings-agent settings value)))
         (refresh-system-prompt runtime)
         (format nil "Switched agent to ~A.~%~A"
                 (agent-profile-name agent)
                 (settings-model-line settings))))
      ((string= key "thinking")
       (let ((level (set-settings-thinking settings value)))
         (refresh-system-prompt runtime)
         (format nil "~A~%Thinking: ~A" (settings-model-line settings) level)))
      ((string= key "context_length")
       (let ((length (parse-command-integer value "Context length" :minimum 1024)))
         (set-settings-context-length settings length)
         (format nil "Context length: ~D tokens" length)))
      ((member key '("permissions" "permission_mode") :test #'string=)
       (let ((mode (set-settings-option settings "permission_mode" value)))
         (refresh-system-prompt runtime)
         (format nil "Permissions: ~A" mode)))
      ((string= key "max_steps")
       (let ((value (set-settings-max-steps settings value)))
         (format nil "Max steps: ~D" value)))
      ((string= key "max_tokens")
       (let ((value (set-settings-max-tokens settings value)))
         (format nil "Max tokens: ~D" value)))
      ((string= key "temperature")
       (set-settings-temperature settings value)
       (format nil "Temperature: ~A"
               (if (settings-temperature settings)
                   (settings-temperature settings)
                   "unset")))
      ((member key '("identity.user" "user") :test #'string=)
       (update-identity settings value (settings-identity-assistant settings))
       (refresh-system-prompt runtime)
       (format nil "Updated identity: ~A (user) · ~A (assistant)"
               (settings-identity-user settings)
               (settings-identity-assistant settings)))
      ((member key '("identity.assistant" "assistant") :test #'string=)
       (update-identity settings (settings-identity-user settings) value)
       (refresh-system-prompt runtime)
       (format nil "Updated identity: ~A (user) · ~A (assistant)"
               (settings-identity-user settings)
               (settings-identity-assistant settings)))
      ((string= key "color")
       (let ((enabled (parse-setting-boolean value)))
         (set-settings-color settings enabled)
         (recompute-ui-color ui settings)
         (if enabled "Color: enabled" "Color: disabled")))
      ((member key
               '("compression_threshold" "compression_threshold_percent"
                 "context_compression_threshold")
               :test #'string=)
       (let ((result (set-settings-option settings key value)))
         (refresh-ui-status runtime)
         (format nil "Compression threshold: ~D%" result)))
      ((member key '("compression_keep_turns" "compression_keep")
               :test #'string=)
       (let ((result (set-settings-option settings key value)))
         (refresh-ui-status runtime)
         (format nil "Compression keep turns: ~D" result)))
      ((string= key "compression_max_tokens")
       (let ((result (set-settings-option settings key value)))
         (refresh-ui-status runtime)
         (format nil "Compression max tokens: ~D" result)))
      ((string= key "session_retention_days")
       (let ((days (set-settings-option settings key value)))
         (cleanup-expired-sessions settings)
         (refresh-session-sidebar runtime)
         (refresh-ui-status runtime)
         (format nil "Session retention: ~D day~:P~:[~; (auto-delete disabled)~]"
                 days (zerop days))))
      ((member key
               '("theme" "currency" "dialog_style" "auto_compaction"
                 "compression" "context_compression" "compression_mode"
                 "notices" "warnings" "hide_thinking" "http_idle_timeout"
                 "session_sharing" "transport" "steering_mode" "follow_up_mode"
                 "terminal_progress" "prompt_history" "compute_speed"
                 "speed" "fast_mode" "ultrafast_mode")
               :test #'string=)
       (let ((result (set-settings-option settings key value)))
         (cond
           ((string= key "theme")
            (refresh-ui-status runtime)
            (format nil "Theme: ~A" result))
           ((string= key "hide_thinking")
            (setf (ui-thinking-expanded ui) (not (settings-hide-thinking settings)))
            (refresh-ui-status runtime)
            (format nil "Hide thinking: ~A" (settings-option-display settings key)))
           ((string= key "dialog_style")
            (refresh-ui-status runtime)
            (format nil "Dialog style: ~A" (settings-option-display settings key)))
           ((string= key "currency")
            (refresh-ui-status runtime)
            (format nil "Currency: ~A" (settings-option-display settings key)))
           ((string= key "prompt_history")
            (let ((history (if (settings-prompt-history settings)
                               (load-prompt-history settings)
                               nil)))
              (setf (runtime-history runtime) history)
              (ui-set-history ui history)
              (format nil "Prompt history: ~A (loaded ~D entries)"
                      (settings-option-display settings key)
                      (length history))))
           ((member key '("compute_speed" "speed") :test #'string=)
            (refresh-system-prompt runtime)
            (refresh-ui-status runtime)
            (format nil "Compute speed: ~A"
                    (settings-speed-label settings)))
           ((member key '("fast_mode" "ultrafast_mode") :test #'string=)
            (refresh-system-prompt runtime)
            (refresh-ui-status runtime)
            (format nil "~A: ~A"
                    (if (string= key "fast_mode") "Fast mode" "Ultrafast mode")
                    (settings-option-display settings key)))
           (t
            (refresh-ui-status runtime)
            (format nil "~A: ~A"
                    (string-capitalize (substitute #\Space #\_ key))
                    (settings-option-display settings key))))))
      (t
       (error 'common-harness-error
               :message (format nil "Unknown setting ~S. Keys: provider, model, agent, thinking, compute_speed, context_length, permissions, max_steps, max_tokens, temperature, identity.user, identity.assistant, color, theme, currency, dialog_style, auto_compaction, compression, compression_threshold, compression_keep_turns, compression_max_tokens, notices, warnings, hide_thinking, http_idle_timeout, session_sharing, session_retention_days, transport, steering_mode, follow_up_mode, terminal_progress, permission_mode, prompt_history."
                               key-text))))))

(defun recompute-ui-after-settings (runtime key)
  (let ((settings (runtime-settings runtime))
        (ui (runtime-ui runtime)))
    (when (member key '("agent" "thinking" "compute_speed" "speed"
                        "fast_mode" "ultrafast_mode" "permission_mode"
                        "permissions" "identity.user" "identity.assistant")
                  :test #'string=)
      (refresh-system-prompt runtime))
    (when (member key '("color" "theme") :test #'string=)
      (recompute-ui-color ui settings))
    (when (string= key "hide_thinking")
      (setf (ui-thinking-expanded ui) (not (settings-hide-thinking settings))))
    (refresh-ui-status runtime)))

(defun setting-display-value (runtime key)
  (let ((settings (runtime-settings runtime)))
    (cond
      ((string= key "provider") (settings-provider-name settings))
      ((string= key "model") (or (settings-model settings) ""))
      ((string= key "agent") (agent-profile-name (settings-agent settings)))
      ((string= key "thinking") (settings-thinking settings))
      ((member key '("compute_speed" "speed") :test #'string=)
       (settings-speed-label settings))
      ((string= key "context_length") (format nil "~D" (settings-context-length settings)))
      ((string= key "permissions") (settings-permissions settings))
      ((string= key "permission_mode") (settings-permissions settings))
      ((string= key "max_steps") (format nil "~D" (settings-max-steps settings)))
      ((string= key "max_tokens") (format nil "~D" (settings-max-tokens settings)))
      ((string= key "temperature")
       (if (settings-temperature settings)
           (format nil "~A" (settings-temperature settings))
           "unset"))
      ((string= key "identity.user") (settings-identity-user settings))
      ((string= key "identity.assistant") (settings-identity-assistant settings))
      ((string= key "color") (if (settings-color settings) "on" "off"))
      (t (settings-option-display settings key)))))

(defun settings-choose-provider-action (runtime)
  "Pick a provider and its model index, changing settings only after
confirmation so the displayed model/provider remain stable until confirmed."
  (let* ((ui (runtime-ui runtime))
         (settings (runtime-settings runtime))
         (names (settings-provider-names settings))
         (current (settings-provider-name settings))
         (initial (or (position current names :test #'string=) 0))
         (chosen (ui-choose-list
                  ui "Select provider"
                  "Choose a provider. Model selection follows after confirmation."
                  names :initial initial)))
    (when (and chosen (plusp (length names)))
      (let* ((name (nth chosen names))
             (provider (lookup-provider (settings-providers settings) name)))
        (unless (string= name current)
          (when (ui-confirm
                 ui
                 (format nil "Switch provider from ~A to ~A? The displayed model stays unchanged until you confirm a model."
                         current name)
                 :title "Confirm provider change")
            (let ((models
                    (handler-case
                        (refresh-provider-models
                         provider
                         :idle-timeout (settings-http-idle-timeout settings))
                      (error (condition)
                        (ui-warning ui "Could not list models for ~A: ~A"
                                    (provider-label provider)
                                    (if (typep condition 'common-harness-error)
                                        (common-harness-error-message condition)
                                        condition))
                        :failed))))
              (cond
                ((and (listp models) models)
                 (let* ((old-model (settings-model settings))
                        (model-initial
                          (or (position old-model models :test #'string=) 0))
                        (selected (ui-choose-list
                                   ui "Select model index"
                                   (format nil "Choose a model for ~A." name)
                                   models :initial model-initial)))
                   (when selected
                     (let ((model (nth selected models)))
                       (select-settings-provider settings name)
                       (select-settings-model settings model)
                       (refresh-system-prompt runtime)
                       (refresh-ui-status runtime)
                       (ui-info ui "Provider: ~A · model: ~A" name model)))))
                ((eq models :failed)
                 (when (ui-confirm
                        ui
                        (format nil "Keep model ~A and switch provider to ~A anyway?"
                                (or (settings-model settings) "(none)") name)
                        :title "Confirm provider change")
                   (select-settings-provider settings name :keep-model t)
                   (refresh-system-prompt runtime)
                   (refresh-ui-status runtime)
                   (ui-info ui "Provider: ~A · model: ~A"
                            name (or (settings-model settings) "(none)"))))
                (t
                 (when (ui-confirm
                        ui
                        (format nil "No models returned by ~A. Switch provider and keep model ~A?"
                                name (or (settings-model settings) "(none)"))
                        :title "Confirm provider change")
                   (select-settings-provider settings name :keep-model t)
                   (refresh-system-prompt runtime)
                   (refresh-ui-status runtime)
                   (ui-info ui "Provider: ~A · model: ~A"
                            name (or (settings-model settings) "(none)"))))))))))))

(defun settings-choose-model-action (runtime)
  "Fetch the provider model index and let the user choose a model, applying it
only after confirmation."
  (let* ((ui (runtime-ui runtime))
         (settings (runtime-settings runtime))
         (provider (settings-provider settings))
         (label (provider-label provider))
         (current (settings-model settings))
         (models (handler-case
                     (refresh-provider-models
                      provider
                      :idle-timeout (settings-http-idle-timeout settings))
                   (error (condition)
                     (ui-warning ui "Could not list models for ~A: ~A"
                                 label
                                 (if (typep condition 'common-harness-error)
                                     (common-harness-error-message condition)
                                     condition))
                     :failed))))
    (cond
      ((eq models :failed) nil)
      ((null models)
       (ui-warning ui "No models returned by ~A; keeping ~A."
                   label (or current "(none)")))
      (t
       (let* ((initial (or (position current models :test #'string=) 0))
              (chosen (ui-choose-list
                       ui "Select model index"
                       (format nil "Choose a model for ~A (current: ~A)."
                               label (or current "(none)"))
                       models :initial initial)))
         (when chosen
           (let ((model (nth chosen models)))
             (if (string= model (or current ""))
                 (ui-info ui "Keeping model ~A." model)
                 (when (ui-confirm
                        ui
                        (format nil "Change model from ~A to ~A?"
                                (or current "(none)") model)
                        :title "Confirm model change")
                   (select-settings-model settings model)
                   (setf (ui-settings ui) settings)
                   (refresh-system-prompt runtime)
                   (refresh-ui-status runtime)
                   (ui-info ui "Selected model ~A." model))))))))))

(defun runtime-setting-specs (runtime)
  (let ((settings (runtime-settings runtime)))
    (labels ((spec (key label kind description &key options action)
               (list :key key :label label :kind kind
                     :description description :options options
                     :action action
                     :getter (lambda () (setting-display-value runtime key))
                     :setter (lambda (value)
                               (apply-setting-value runtime key (format nil "~A" value))))))
      (list
       (spec "theme" "Theme" :choice "TUI text color theme."
             :options *theme-names*)
       (spec "currency" "Currency" :choice
             "Cost display and pricing currency: USD, CNY, EUR, or GBP."
             :options *supported-currencies*)
       (spec "dialog_style" "Dialog style" :choice
             "Dialog box style; theme uses the active theme's style."
             :options *dialog-style-names*)
       (spec "provider" "Provider" :action
             "Active model provider. Choose a provider, then confirm its model index."
             :action (lambda () (settings-choose-provider-action runtime)))
       (spec "model" "Model" :action
             "Active model id. Fetch the provider model index and choose from it."
             :action (lambda () (settings-choose-model-action runtime)))
       (spec "agent" "Agent" :choice "Built-in or custom agent profile."
             :options (agent-name-list (settings-agents settings)))
       (spec "thinking" "Thinking" :choice "Thinking effort level."
             :options '("low" "high" "max"))
       (spec "context_length" "Context length" :integer "Context window in tokens.")
       (spec "permission_mode" "Permission mode" :choice
             "Permission policy for sensitive tools and commands."
             :options '("ask" "allow" "readonly"))
       (spec "auto_compaction" "Auto compaction" :boolean
             "Automatically drop oldest turns when conversation exceeds context.")
       (spec "compression" "Context compression" :choice
             "Compress older turns into a model summary: auto, on, or off."
             :options '("auto" "on" "off"))
       (spec "compression_threshold" "Compression threshold %" :integer
             "Context usage percentage that triggers automatic compression.")
       (spec "compression_keep_turns" "Compression keep turns" :integer
             "Recent complete turns preserved verbatim during compression.")
       (spec "compression_max_tokens" "Compression summary tokens" :integer
             "Maximum tokens used for the compression summary.")
       (spec "notices" "Notices" :boolean "Show informational notices.")
       (spec "warnings" "Warnings" :boolean "Show warning messages.")
       (spec "hide_thinking" "Hide thinking" :boolean
             "Hide thought content by default; Ctrl+E still reveals it.")
       (spec "http_idle_timeout" "HTTP idle timeout" :integer
             "Seconds of network idle before a provider request is aborted.")
       (spec "session_sharing" "Session sharing" :boolean
             "Allow /session share to export a shareable transcript.")
       (spec "session_retention_days" "Session retention days" :integer
             "Auto-delete saved sessions older than this many days (0 disables).")
       (spec "transport" "Transport" :choice
             "Shell transport for bash and ! commands."
             :options '("auto" "posix" "powershell" "cmd"))
       (spec "steering_mode" "Steering mode" :choice
             "How ESC interrupts an active turn."
             :options '("interrupt" "queue"))
       (spec "follow_up_mode" "Follow-up mode" :choice
             "Whether the agent continues automatically after tool results."
             :options '("auto" "manual"))
       (spec "terminal_progress" "Terminal progress" :boolean
             "Report progress to the terminal and status bar while working.")
       (spec "prompt_history" "Prompt history" :boolean
             "Persist and recall submitted prompts with Up/Down.")
       (spec "compute_speed" "Compute speed" :choice
             "Standard, fast, or ultrafast compute speed."
             :options '("standard" "fast" "ultrafast"))
       (spec "max_steps" "Max steps" :integer "Maximum model steps per turn.")
       (spec "max_tokens" "Max tokens" :integer "Maximum output tokens per request.")
       (spec "temperature" "Temperature" :string "Sampling temperature or unset.")
       (spec "color" "Color" :boolean "Enable ANSI colors in the TUI.")
       (spec "identity.user" "User label" :string "Label shown for user messages.")
       (spec "identity.assistant" "Assistant label" :string
             "Label shown for assistant messages.")))))

(defun choose-provider-model (runtime provider &key announce-ready
                                              (models :unfetched))
  (let* ((ui (runtime-ui runtime))
         (settings (runtime-settings runtime))
         (models-supplied-p (not (eq models :unfetched)))
         (models
           (if models-supplied-p
               (progn
                 (setf (provider-models provider)
                       (and (listp models) models))
                 models)
               (handler-case
                   (refresh-provider-models
                    provider :idle-timeout (settings-http-idle-timeout settings))
                 (error (condition)
                   (ui-warning ui "Could not list models for ~A: ~A"
                               (provider-label provider)
                               (if (typep condition 'common-harness-error)
                                   (common-harness-error-message condition)
                                   condition))
                   :failed)))))
    (cond
      ((eq models :failed) nil)
      ((null models)
       (ui-warning ui "No models returned by ~A; keeping ~A."
                   (provider-label provider)
                   (or (settings-model settings) "(none)")))
      (t
       (show-model-index-list ui provider settings)
       (cond
         ((and (ui-fullscreen-p ui) (ui-raw-mode-p ui))
          (let* ((current (settings-model settings))
                 (initial (or (position current models :test #'string=) 0))
                 (chosen (ui-choose-list ui "Select model index" "" models
                                         :initial initial)))
            (cond
              ((null chosen)
               (ui-info ui "Keeping model ~A."
                        (or (settings-model settings) "(none)")))
              (t
               (let ((model (select-provider-model-by-index
                             settings provider (1+ chosen))))
                 (ui-info ui "Selected model ~A." model))))))
         ((interactive-stream-p *standard-input*)
          (let* ((current (settings-model settings))
                 (initial (or (position current models :test #'string=) 0))
                 (line (ui-read-line
                        ui
                        :prompt (format nil "Select model index [1-~D] (current: ~D, Enter keeps): "
                                        (length models) (1+ initial)))))
            (cond
              ((and (stringp line)
                    (not (string-empty-p (trim-string line))))
               (let ((index (parse-model-index line (length models))))
                 (if index
                     (let ((model (select-provider-model-by-index
                                   settings provider index)))
                       (ui-info ui "Selected model ~A." model))
                     (ui-warning ui "Keeping model ~A (invalid index ~S)."
                                 (or (settings-model settings) "(none)")
                                 (trim-string line)))))
              (t
               (ui-info ui "Keeping model ~A."
                        (or (settings-model settings) "(none)"))))))
         (t
          (let ((current (settings-model settings)))
            (unless (member current models :test #'string=)
              (select-settings-model settings (first models))
              (ui-info ui "Selected model ~A." (settings-model settings))))))))
    (refresh-ui-status runtime)
    (when (and announce-ready (settings-model settings))
      (ui-info ui "MODEL READY."))
    (settings-model-line settings)))

(defun choose-login-thinking-level (runtime)
  (let* ((ui (runtime-ui runtime))
         (settings (runtime-settings runtime))
         (options '("low" "high" "max"))
         (current (settings-thinking settings)))
    (cond
      ((and (ui-fullscreen-p ui) (ui-raw-mode-p ui))
       (let* ((initial (or (position current options :test #'string=) 0))
              (chosen (ui-choose-list ui "Select thinking level" "" options
                                      :initial initial)))
         (when chosen
           (let ((level (nth chosen options)))
             (set-settings-thinking settings level)
             (refresh-system-prompt runtime)
             (ui-info ui "Thinking level: ~A." level)))))
      ((interactive-stream-p *standard-input*)
       (let ((line (ui-read-line
                    ui
                    :prompt (format nil "Thinking level [~{~A~^/~}] (current: ~A, Enter keeps): "
                                    options current))))
         (when (and (stringp line)
                    (not (string-empty-p (trim-string line))))
           (let ((value (string-downcase (trim-string line))))
             (if (member value options :test #'string=)
                 (progn
                   (set-settings-thinking settings value)
                   (refresh-system-prompt runtime)
                   (ui-info ui "Thinking level: ~A." value))
                 (ui-warning ui "Keeping thinking level ~A (invalid value ~S)."
                             current (trim-string line))))))))
    (refresh-ui-status runtime)))

(defun choose-login-compute-speed (runtime)
  (let* ((ui (runtime-ui runtime))
         (settings (runtime-settings runtime))
         (options '("standard" "fast" "ultrafast"))
         (current (settings-speed-label settings)))
    (cond
      ((and (ui-fullscreen-p ui) (ui-raw-mode-p ui))
       (let* ((initial (or (position current options :test #'string=) 0))
              (chosen (ui-choose-list ui "Select compute speed" "" options
                                      :initial initial)))
         (when chosen
           (let ((speed (nth chosen options)))
             (set-settings-speed settings speed)
             (refresh-system-prompt runtime)
             (ui-info ui "Compute speed: ~A." speed)))))
      ((interactive-stream-p *standard-input*)
       (let ((line (ui-read-line
                    ui
                    :prompt (format nil "Compute speed [~{~A~^/~}] (current: ~A, Enter keeps): "
                                    options current))))
         (when (and (stringp line)
                    (not (string-empty-p (trim-string line))))
           (let ((value (string-downcase (trim-string line))))
             (if (member value options :test #'string=)
                 (progn
                   (set-settings-speed settings value)
                   (refresh-system-prompt runtime)
                   (ui-info ui "Compute speed: ~A." value))
                 (ui-warning ui "Keeping compute speed ~A (invalid value ~S)."
                             current (trim-string line))))))))
    (refresh-ui-status runtime)))

(defun complete-login-selections (runtime provider &key (models :unfetched)
                                                models-supplied-p)
  "Finish the login flow by letting the user pick model, thinking, and speed."
  (let* ((ui (runtime-ui runtime))
         (settings (runtime-settings runtime)))
    (if models-supplied-p
        (choose-provider-model runtime provider
                               :announce-ready nil
                               :models models)
        (choose-provider-model runtime provider :announce-ready nil))
    (choose-login-thinking-level runtime)
    (choose-login-compute-speed runtime)
    (setf (runtime-logged-in-provider runtime) (provider-name provider))
    (reset-runtime-usage runtime)
    (refresh-ui-status runtime)
    (when (settings-model settings)
      (ui-info ui "MODEL READY."))
    (ui-info ui "Usage: ~A/~A tokens · ~A"
             (format-compact-tokens 0)
             (format-compact-tokens (settings-context-length settings))
             (format-usd-cost 0.0d0 (settings-currency settings)))
    (settings-model-line settings)))

(defun prompt-login-api-key (runtime provider &key (reenter nil))
  "Ask for an API key until one is entered or the user cancels.
Returns the trimmed key string, or NIL when cancelled (Esc/EOF)."
  (let* ((ui (runtime-ui runtime))
         (label (provider-label provider))
         (name (provider-name provider))
         (prompt-text
           (if reenter
               (format nil "Re-enter API key for ~A (~A)" label name)
               (format nil "API key for ~A (~A)" label name))))
    (loop
      (let ((line
              (if (and (ui-fullscreen-p ui) (ui-raw-mode-p ui))
                  (ui-prompt-text ui
                                  (if reenter "Re-enter API Key" "Login")
                                  prompt-text)
                  (ui-read-line ui :prompt (concat prompt-text ": ")))))
        (cond
          ((or (null line) (eq line :eof))
           (return nil))
          (t
           (let ((key (trim-string (or line ""))))
             (if (string-empty-p key)
                 (ui-warning ui "API key cannot be empty.")
                 (return key)))))))))

(defun login-provider-and-choose-model (runtime provider key)
  (let* ((ui (runtime-ui runtime))
         (settings (runtime-settings runtime))
         (label (provider-label provider))
         (name (provider-name provider))
         (idle-timeout (settings-http-idle-timeout settings)))
    (flet ((finish-login (models &key models-supplied-p)
             (ui-info ui "Logged in to ~A (~A). Credentials stored in ~A."
                      label name
                      (uiop:native-namestring (settings-credentials-path settings)))
             (select-settings-provider settings name)
             (ui-info ui "Fetching Model Index...")
             (complete-login-selections runtime provider
                                        :models models
                                        :models-supplied-p models-supplied-p)))
      (cond
        ((not (provider-api-key-required provider))
         (login-settings-provider settings name key)
         (finish-login :unfetched :models-supplied-p nil)
         (settings-model-line settings))
        (t
         (loop
           (ui-info ui "Verifying API Key...")
           (handler-case
               (let ((models (verify-provider-api-key provider key
                                                      :idle-timeout idle-timeout)))
                 (ui-info ui "Your ~A API Key is valid! Saving to the configuration file"
                          label)
                 (login-settings-provider settings name key)
                 (finish-login models :models-supplied-p t)
                 (return (settings-model-line settings)))
             (provider-error (condition)
               (cond
                 ((provider-auth-failure-p condition)
                  (ui-info ui "Your ~A API Key is invalid. Please re-enter the API Key or switch another provider to log in."
                           label)
                  (let ((next-key (prompt-login-api-key runtime provider
                                                        :reenter t)))
                    (cond
                      ((null next-key)
                       (ui-info ui "Login cancelled.")
                       (return nil))
                      (t
                       (setf key next-key)))))
                 (t
                  (ui-error ui "Could not verify ~A API Key: ~A"
                            label
                            (common-harness-error-message condition))
                  (ui-info ui "Login cancelled.")
                  (return nil))))
             (error (condition)
               (ui-error ui "Could not verify ~A API Key: ~A" label condition)
               (ui-info ui "Login cancelled.")
               (return nil)))))))))

(defun reload-runtime (runtime)
  (let* ((cli (runtime-cli runtime))
         (new-settings
           (load-settings
            :settings-path (cli-settings-path cli)
            :provider (cli-provider cli)
            :model (cli-model cli)
            :agent (cli-agent cli)
            :thinking (cli-thinking cli)
            :context-length (cli-context-length cli)
            :permissions (cli-permissions cli)
            :skills-dirs (cli-skills-dirs cli)
            :no-color (cli-no-color cli)))
         (skills-and-warnings
           (multiple-value-list (load-skills (settings-skills-dirs new-settings))))
         (new-skills (first skills-and-warnings))
         (warnings (second skills-and-warnings)))
    (setf (runtime-settings runtime) new-settings
          (runtime-skills runtime) new-skills
          (runtime-system runtime) (make-system-prompt new-settings new-skills)
          (ui-settings (runtime-ui runtime)) new-settings)
    (recompute-ui-color (runtime-ui runtime) new-settings)
    (dolist (warning warnings)
      (ui-warning (runtime-ui runtime) "~A" warning))
    (ui-info (runtime-ui runtime) "Reloaded ~A · ~A/~A"
             (uiop:native-namestring (settings-path new-settings))
             (settings-provider-name new-settings)
             (settings-model new-settings))
    (refresh-ui-status runtime)
    new-settings))

(defparameter +copyright-text+
  (concat
   "Copyright (C) 2026 Constantine Cayde,"
   (string #\Newline)
   "The software is the free software licensed under the GNU Affero General Public License v3.0 (AGPL-v3.0). You must comply with AGPL-v3.0, including: providing the complete corresponding source code when you distribute the software or a modified version; if you modify the software and make it available for remote network interaction, prominently offering the corresponding source code to those remote users; retaining copyright, license, and warranty notices and marking modified files; licensing derivative works under AGPL-v3.0; and noting that network use does not exempt you from these obligations."
   (string #\Newline)
   (string #\Newline)
   "This software is provided “AS IS,” without any express or implied warranty, including but not limited to warranties of merchantability or fitness for a particular purpose. In no event shall the copyright holder or distributors be liable for any direct, indirect, incidental, special, exemplary, or consequential damages arising from use of the software, even if advised of the possibility of such damages."))

(defun clear-all-session-files (settings)
  (let ((directory (uiop:ensure-directory-pathname (settings-sessions-dir settings)))
        (count 0))
    (when (uiop:directory-exists-p directory)
      (dolist (path (uiop:directory-files directory))
        (when (string-suffix-p ".json" (file-namestring path) :test #'char-equal)
          (ignore-errors (delete-file path))
          (incf count))))
    count))

(defun export-session-markdown (settings name messages)
  (let* ((path (merge-pathnames (format nil "~A.md" name)
                                (uiop:ensure-directory-pathname
                                 (settings-sessions-dir settings))))
         (text
           (with-output-to-string (out)
             (format out "# Common Harness session: ~A~%~%" name)
             (format out "- provider: ~A~%" (settings-provider-name settings))
             (format out "- model: ~A~%" (settings-model settings))
             (format out "- agent: ~A~%" (agent-profile-name (settings-agent settings)))
             (format out "- updated: ~A~%~%" (iso-timestamp))
             (dolist (message messages)
               (case (plist-value message :role)
                 (:user
                  (format out "## User~%~%~A~%~%" (plist-value message :text)))
                 (:assistant
                  (when (plist-value message :reasoning)
                    (format out "> thinking: ~A~%~%" (plist-value message :reasoning)))
                  (format out "## Assistant~%~%~A~%~%"
                          (or (plist-value message :text) ""))
                  (dolist (call (plist-value message :tool-calls))
                    (format out "- tool `~A` `~A`~%"
                            (tool-call-name call)
                            (truncate-string (tool-call-arguments call) 200))))
                 (:tool
                  (format out "`~A` result:~%~%~A~%~%"
                          (plist-value message :name)
                          (truncate-string (plist-value message :content) 2000))))))))
    (write-text-file path text)
    (protect-file path)
    path))

(defun save-restart-snapshot (runtime)
  (let* ((path
           (merge-pathnames
            (format nil "common-harness-restart-~D-~D.json"
                    (get-universal-time) (random 1000000))
            (runtime-temporary-directory))))
    (write-settings-file
     path
     (session-to-json (runtime-settings runtime)
                      (or (runtime-session-name runtime) "")
                      (runtime-messages runtime)))
    path))

(defun restart-cli-arguments (runtime resume-file)
  (let* ((cli (runtime-cli runtime))
         (settings (runtime-settings runtime))
         (arguments '()))
    (flet ((add (flag value)
             (when (and value (not (string-empty-p (format nil "~A" value))))
               (push (format nil "~A" flag) arguments)
               (push (format nil "~A" value) arguments))))
      (add "--settings" (uiop:native-namestring (settings-path settings)))
      (add "--provider" (settings-provider-name settings))
      (when (settings-model settings)
        (add "--model" (settings-model settings)))
      (add "--agent" (agent-profile-name (settings-agent settings)))
      (add "--thinking" (settings-thinking settings))
      (add "--context-length" (settings-context-length settings))
      (add "--permissions" (settings-permissions settings))
      (dolist (directory (cli-skills-dirs cli))
        (add "--skills-dir" directory))
      (when (cli-no-color cli)
        (push "--no-color" arguments))
      (add "--resume-file" (uiop:native-namestring resume-file)))
    (nreverse arguments)))

(defun restart-program-and-arguments (runtime resume-file)
  (let ((cli-arguments (restart-cli-arguments runtime resume-file)))
    (if *source-root*
        (let ((sbcl (find-executable "sbcl")))
          (unless sbcl
            (error 'common-harness-error
                   :message "Cannot restart: sbcl was not found on PATH."))
          (cons (uiop:native-namestring sbcl)
                (append (list "--script"
                              (uiop:native-namestring
                               (merge-pathnames "run.lisp"
                                                (expand-directory *source-root*))))
                        cli-arguments)))
        (let ((executable (current-executable-path)))
          (unless executable
            (error 'common-harness-error
                   :message "Cannot restart: could not determine the running executable."))
          (cons (uiop:native-namestring executable) cli-arguments)))))

(defun restart-harness (runtime)
  (let* ((resume-file (or (runtime-restart-file runtime)
                          (save-restart-snapshot runtime)))
         (command (restart-program-and-arguments runtime resume-file)))
    (handler-case
        (multiple-value-bind (output error-output exit-code)
            (uiop:run-program command
                              :input :interactive
                              :output :interactive
                              :error-output :interactive
                              :ignore-error-status t
                              :force-shell nil)
          (declare (ignore output error-output))
          (if (and (integerp exit-code) (zerop exit-code))
              0
              1))
      (error (condition)
        (format *error-output* "error: could not restart Common Harness: ~A~%"
                condition)
        1))))

(defun process-update-events (runtime)
  "Apply background update events on the main UI thread."
  (unless *update-processing-p*
    (let* ((ui (runtime-ui runtime))
           (*update-processing-p* t)
           (deferred '()))
      (loop for event = (pop-update-event)
            while event
            do (case (first event)
                 (:update-progress
                  (let ((release (second event))
                        (bytes (third event))
                        (total (fourth event)))
                    (ui-set-update-status
                     ui (format-download-status release bytes total))))
                 (:update-available
                  (let ((release (second event)))
                    (if (ui-modal ui)
                        (push event deferred)
                        (let ((version (getf release :version)))
                          (unless (member version *update-notified-versions*
                                          :test #'string=)
                            (push version *update-notified-versions*)
                            (when (ui-confirm
                                   ui
                                   (format nil
                                           "Common Harness v~A is available (current v~A). Download it now?"
                                           version +version+)
                                   :title "Update available")
                              (ui-set-update-status
                               ui (format nil "Downloading Common Harness v~A..."
                                          version))
                              (start-update-download release)))))))
                 (:update-downloaded
                  (let* ((release (second event))
                         (version (getf release :version)))
                    (ui-set-update-status
                     ui (format nil "Update v~A downloaded — run /update to apply"
                                version))
                    (ui-info ui "Update v~A downloaded. Run /update to apply."
                             version)))
                 (:update-download-failed
                  (let ((release (second event))
                        (condition (third event)))
                    (declare (ignore release))
                    (ui-set-update-status ui nil)
                    (ui-warning
                     ui "Update download failed: ~A"
                     (if (typep condition 'common-harness-error)
                         (common-harness-error-message condition)
                         condition))))))
      (dolist (event (nreverse deferred))
        (queue-update-event event)))))

(defun compress-runtime-dialog (runtime &key force)
  "Compress older turns in the current dialog into a summary."
  (let* ((ui (runtime-ui runtime))
         (settings (runtime-settings runtime))
         (messages (runtime-messages runtime)))
    (cond
      ((null messages)
       (ui-info ui "Nothing to compress.")
       nil)
      (t
       (handler-case
           (multiple-value-bind (new-messages compressed count before after)
               (compress-messages-for-context
                settings (runtime-system runtime) messages
                :summarize-fn
                (lambda (transcript)
                  (summarize-transcript-with-provider
                   (settings-provider settings) settings transcript
                   :on-usage (lambda (usage turn)
                               (declare (ignore turn))
                               (record-usage runtime usage))))
                :force force)
             (cond
               (compressed
                (setf (runtime-messages runtime) new-messages)
                (sync-current-dialog runtime)
                (when (ui-fullscreen-p ui)
                  (ui-clear-transcript ui)
                  (ui-banner ui (runtime-skills runtime))
                  (ui-restore-messages ui new-messages))
                (refresh-ui-status runtime)
                (ui-info ui
                         "Compressed ~D older conversation turn~:P into a summary (~D → ~D tokens)."
                         count before after)
                t)
               (t
                (ui-info ui "Nothing to compress; keeping ~D recent turn~:P verbatim."
                         (max 1 (settings-compression-keep-turns settings)))
                nil)))
         (common-harness-error (condition)
           (ui-error ui "Could not compress conversation: ~A"
                     (common-harness-error-message condition))
           nil)
         (error (condition)
           (ui-error ui "Could not compress conversation: ~A" condition)
           nil))))))

(defun handle-command (runtime line)
  (let ((ui (runtime-ui runtime))
        (settings (runtime-settings runtime)))
    (multiple-value-bind (raw-command arguments)
        (command-parts line)
      (let ((command (string-downcase raw-command)))
        (cond
          ((string= command "wq")
           :exit)
          ((string= command "help")
           (ui-info ui "Commands (case-insensitive):")
           (dolist (line (slash-command-usage-lines))
             (ui-write ui "~A~%" line))
           (ui-write ui "  ~39A ~A~%"
                     "!COMMAND"
                     (format nil "run a local ~A command"
                             (direct-shell-name (settings-transport settings))))
           (ui-write ui "  ~39A ~A~%"
                     "@TEXT"
                     "send TEXT to the model without command parsing")
           nil)
          ((string= command "settings")
           (multiple-value-bind (subcommand rest) (split-first-word arguments)
             (let ((sub (string-downcase subcommand)))
               (cond
                 ((string-empty-p sub)
                  (if (and (ui-fullscreen-p ui) (ui-raw-mode-p ui))
                      (progn
                        (ui-run-settings-modal
                         ui (runtime-setting-specs runtime)
                         :on-change (lambda (key)
                                      (recompute-ui-after-settings runtime key))))
                      (ui-info ui "~A" (settings-description settings))))
                 ((string= sub "show")
                  (ui-info ui "~A" (settings-description settings)))
                 ((string= sub "set")
                  (multiple-value-bind (key value) (split-first-word rest)
                    (when (or (string-empty-p key) (string-empty-p value))
                      (error 'common-harness-error
                             :message "Use /settings set KEY VALUE."))
                    (let ((message (apply-setting-value runtime key value)))
                      (recompute-ui-after-settings runtime
                                                   (normalize-setting-key key))
                      (ui-info ui "~A" message))))
                 (t
                  (error 'common-harness-error
                         :message "Use /settings, /settings show, or /settings set KEY VALUE.")))))
           nil)
          ((string= command "identity")
           (cond
             ((string-empty-p arguments)
              (ui-identity ui))
             (t
              (multiple-value-bind (raw-target label) (split-first-word arguments)
                (let ((target (string-downcase raw-target)))
                  (unless (member target '("user" "assistant") :test #'string=)
                    (error 'common-harness-error
                           :message "Use /identity user LABEL or /identity assistant LABEL."))
                  (when (string-empty-p label)
                    (error 'common-harness-error :message "Identity label cannot be empty."))
                  (if (string= target "user")
                      (update-identity settings
                                       label
                                       (settings-identity-assistant settings))
                      (update-identity settings
                                       (settings-identity-user settings)
                                       label))
                  (refresh-system-prompt runtime)
                  (ui-info ui "Updated identity: ~A (user) · ~A (assistant)"
                           (settings-identity-user settings)
                           (settings-identity-assistant settings))))))
           nil)
          ((string= command "provider")
           (cond
             ((string-empty-p arguments)
              (show-provider-list ui settings))
             (t
              (let* ((provider (require-provider settings arguments))
                     (authorized-p (provider-authorized-p provider)))
                (ui-info ui "~A" (apply-setting-value runtime "provider"
                                                      (provider-name provider)))
                (when (null (settings-model settings))
                  (ui-warning ui "This provider has no default model; use /model ID."))
                (unless authorized-p
                  (ui-warning ui "~A is not logged in; use /login ~A."
                              (provider-label provider)
                              (provider-name provider))))))
           nil)
          ((string= command "model")
           (cond
             ((string-empty-p arguments)
              (ui-info ui "~A" (settings-model-line settings))
              (let ((provider (settings-provider settings)))
                (when (provider-models provider)
                  (show-model-index-list ui provider settings))))
             (t
              (let* ((provider (settings-provider settings))
                     (models (provider-models provider))
                     (trimmed (trim-string arguments))
                     (all-digits (and (plusp (length trimmed))
                                      (every #'digit-char-p trimmed))))
                (if (and models all-digits)
                    (let ((model (select-provider-model-by-index
                                  settings provider (parse-integer trimmed))))
                      (ui-info ui "~A~%Selected model ~A."
                               (settings-model-line settings) model))
                    (ui-info ui "~A" (apply-setting-value runtime "model" arguments))))))
           nil)
          ((member command '("switch" "agent") :test #'string=)
           (cond
             ((string-empty-p arguments)
              (show-agent-list ui settings)
              (ui-info ui "Options: ~{~A~^, ~}" (agent-name-list (settings-agents settings))))
             (t
              (let ((message (apply-setting-value runtime "agent" arguments)))
                (recompute-ui-after-settings runtime "agent")
                (ui-info ui "~A" message))))
           nil)
          ((string= command "agents")
           (show-agent-list ui settings)
           nil)
          ((string= command "thinking")
           (cond
             ((string-empty-p arguments)
              (ui-info ui "~A" (settings-model-line settings))
              (ui-info ui "Options: low, high, max"))
             (t
              (let ((message (apply-setting-value runtime "thinking" arguments)))
                (recompute-ui-after-settings runtime "thinking")
                (ui-info ui "~A" message))))
           nil)
          ((string= command "capabilities")
           (let* ((capabilities (settings-model-capabilities settings))
                  (enabled-tools
                    (mapcar #'tool-name (active-tools settings))))
             (ui-info ui "Model ~A/~A capabilities: ~{~A~^, ~}."
                      (settings-provider-name settings)
                      (or (settings-model settings) "(no model)")
                      (mapcar #'capability-keyword-name capabilities))
             (ui-info ui "Enabled tools: ~{~A~^, ~}." enabled-tools))
           nil)
          ((string= command "context")
           (cond
             ((string-empty-p arguments)
              (ui-info ui "Context length: ~D tokens · estimated used: ~D · max output: ~D"
                       (settings-context-length settings)
                       (estimate-context-tokens (runtime-system runtime)
                                                (runtime-messages runtime))
                       (settings-max-tokens settings)))
             (t
              (let ((message (apply-setting-value runtime "context_length" arguments)))
                (refresh-ui-status runtime)
                (ui-info ui "~A" message))))
           nil)
          ((string= command "permissions")
           (cond
             ((string-empty-p arguments)
              (ui-info ui "Permissions: ~A" (settings-permissions settings))
              (ui-info ui "Options: allow, ask, readonly"))
             (t
              (let ((message (apply-setting-value runtime "permission_mode" arguments)))
                (recompute-ui-after-settings runtime "permission_mode")
                (ui-info ui "~A" message))))
           nil)
           ((string= command "login")
           (multiple-value-bind (raw-provider rest) (split-first-word arguments)
             (cond
               ((string-empty-p raw-provider)
                (show-login-provider-list ui settings))
               (t
                (let ((provider (lookup-provider (settings-providers settings) raw-provider)))
                  (unless provider
                    (error 'common-harness-error
                           :message (format nil "Unknown provider ~S. Available: ~{~A~^, ~}."
                                            raw-provider (settings-provider-names settings))))
                 (let ((key (trim-string rest)))
                   (cond
                     ((and (string-empty-p key)
                           (not (provider-api-key-required provider)))
                      (ui-info ui "~A (~A) does not require an API key; listing models."
                               (provider-label provider) (provider-name provider))
                      (select-settings-provider settings (provider-name provider))
                      (ui-info ui "Fetching Model Index...")
                      (complete-login-selections runtime provider))
                     (t
                      (when (string-empty-p key)
                        (setf key (prompt-login-api-key runtime provider)))
                      (if (null key)
                          (ui-info ui "Login cancelled.")
                          (login-provider-and-choose-model runtime provider key)))))))))
           nil)
          ((string= command "logout")
           (let ((target (if (string-empty-p arguments)
                             (settings-provider-name settings)
                             arguments)))
             (multiple-value-bind (provider had-key env-key)
                 (logout-settings-provider settings target)
               (setf (provider-models provider) nil)
               (when (and (stringp (runtime-logged-in-provider runtime))
                          (string= (runtime-logged-in-provider runtime)
                                   (provider-name provider)))
                 (setf (runtime-logged-in-provider runtime) nil))
               (if had-key
                   (ui-info ui "Logged out of ~A." (provider-label provider))
                   (ui-info ui "No stored login for ~A." (provider-label provider)))
               (when env-key
                 (ui-warning ui "An environment API key is still set for ~A."
                             (provider-name provider)))))
           nil)
          ((string= command "skills")
           (multiple-value-bind (subcommand rest) (split-first-word arguments)
             (let ((sub (string-downcase subcommand)))
               (cond
                 ((or (string-empty-p sub)
                      (string= sub "manage"))
                  (if (and (ui-fullscreen-p ui) (ui-raw-mode-p ui))
                      (ui-run-skills-modal
                       ui
                       (runtime-skills runtime)
                       :managed-dir (settings-managed-skills-dir settings)
                       :reload-fn (lambda () (reload-skills runtime))
                       :delete-fn (lambda (skill)
                                    (remove-managed-skill
                                     skill (settings-managed-skills-dir settings)))
                       :install-fn (lambda (path)
                                     (install-skill-from-path
                                      path (settings-managed-skills-dir settings))))
                      (ui-skill-list ui (runtime-skills runtime))))
                 ((string= sub "reload")
                  (let ((skills (reload-skills runtime)))
                    (ui-info ui "Reloaded ~D skill~:P." (length skills))))
                 ((member sub '("add" "load") :test #'string=)
                  (when (string-empty-p rest)
                    (error 'common-harness-error
                           :message "Use /skills add PATH or /skills load PATH."))
                  (multiple-value-bind (skill target)
                      (install-skill-from-path rest (settings-managed-skills-dir settings))
                    (reload-skills runtime)
                    (ui-info ui "Installed skill ~A at ~A."
                             (skill-name skill)
                             (uiop:native-namestring target))))
                 ((string= sub "remove")
                  (when (string-empty-p rest)
                    (error 'common-harness-error :message "Use /skills remove NAME."))
                  (let ((skill (find-skill (runtime-skills runtime) rest)))
                    (unless skill
                      (error 'common-harness-error
                             :message (format nil "Unknown skill ~S." rest)))
                    (remove-managed-skill skill (settings-managed-skills-dir settings))
                    (reload-skills runtime)
                    (ui-info ui "Removed skill ~A." (skill-name skill))))
                 (t
                  (error 'common-harness-error
                         :message "Use /skills [manage], /skills reload, /skills add|load PATH, or /skills remove NAME.")))))
           nil)
          ((string= command "skill")
           (if (string-empty-p arguments)
               (ui-skill-list ui (runtime-skills runtime))
               (let ((skill (find-skill (runtime-skills runtime) arguments)))
                 (if skill
                     (if (string-equal (skill-name skill) "skill0")
                         (ui-info ui "~A" (ui-skill-summary-line (list skill)))
                         (ui-write ui "~A~%" (strip-ansi (skill-tool-result skill))))
                     (ui-error ui "Unknown skill ~S." arguments))))
           nil)
          ((string= command "sessions")
           (show-session-list ui settings (runtime-session-name runtime))
           nil)
          ((string= command "session")
           (multiple-value-bind (raw-subcommand rest) (split-first-word arguments)
             (let ((sub (string-downcase raw-subcommand)))
               (cond
                 ((string-empty-p sub)
                  (ui-info ui "Current session: ~A · ~D message~:P · ~A"
                           (or (runtime-session-name runtime) "(unnamed)")
                           (length (runtime-messages runtime))
                           (uiop:native-namestring (settings-sessions-dir settings)))
                  (show-session-list ui settings (runtime-session-name runtime)))
                 ((string= sub "list")
                  (show-session-list ui settings (runtime-session-name runtime)))
                 ((string= sub "cleanup")
                  (let ((removed (cleanup-expired-sessions settings)))
                    (refresh-session-sidebar runtime)
                    (refresh-ui-status runtime)
                    (ui-info ui "Removed ~D expired session file~:P (retention: ~D day~:P~:[~; (auto-delete disabled)~])."
                             removed
                             (settings-session-retention-days settings)
                             (zerop (settings-session-retention-days settings)))))
                 ((string= sub "new")
                  (setf (runtime-messages runtime) nil
                        (runtime-always-allowed runtime) nil)
                  (reset-runtime-usage runtime)
                  (if (string-empty-p rest)
                      (progn
                        (setf (runtime-session-name runtime) nil)
                        (sync-current-dialog runtime)
                        (refresh-session-sidebar runtime)
                        (refresh-ui-status runtime)
                        (ui-info ui "Conversation cleared."))
                      (let ((name (validate-session-name rest)))
                        (setf (runtime-session-name runtime) name)
                        (sync-current-dialog runtime)
                        (refresh-session-sidebar runtime)
                        (refresh-ui-status runtime)
                        (ui-info ui "Started new session ~A." name))))
                 ((string= sub "save")
                  (let ((name (if (string-empty-p rest)
                                  (runtime-session-name runtime)
                                  (validate-session-name rest))))
                    (unless name
                      (error 'common-harness-error :message "Use /session save NAME."))
                    (let ((path (save-session settings name (runtime-messages runtime))))
                      (setf (runtime-session-name runtime) name)
                      (sync-current-dialog runtime)
                      (refresh-session-sidebar runtime)
                      (refresh-ui-status runtime)
                      (ui-info ui "Saved session ~A (~D message~:P) to ~A."
                               name
                               (length (runtime-messages runtime))
                               (uiop:native-namestring path)))))
                 ((string= sub "load")
                  (when (string-empty-p rest)
                    (error 'common-harness-error :message "Use /session load NAME."))
                  (let ((loaded (load-session settings rest)))
                    (setf (runtime-messages runtime) (loaded-session-messages loaded)
                          (runtime-session-name runtime) (loaded-session-name loaded)
                          (runtime-always-allowed runtime) nil)
                    (reset-runtime-usage runtime)
                    (sync-current-dialog runtime)
                    (refresh-system-prompt runtime)
                    (reset-dialog-view runtime)
                    (refresh-session-sidebar runtime)
                    (refresh-ui-status runtime)
                    (ui-info ui "Loaded session ~A (~D message~:P)."
                             (loaded-session-name loaded)
                             (length (runtime-messages runtime)))))
                 ((string= sub "share")
                  (unless (settings-session-sharing settings)
                    (error 'common-harness-error
                           :message "Session sharing is disabled; enable it with /settings set session_sharing on."))
                  (let* ((name (if (string-empty-p rest)
                                   (runtime-session-name runtime)
                                   (validate-session-name rest)))
                         (messages (if name
                                       (runtime-messages runtime)
                                       nil)))
                    (unless name
                      (error 'common-harness-error
                             :message "Use /session share NAME or name the current session first."))
                    (let ((path (export-session-markdown settings name messages)))
                      (ui-info ui "Shared session ~A to ~A"
                               name (uiop:native-namestring path)))))
                 ((string= sub "delete")
                  (when (string-empty-p rest)
                    (error 'common-harness-error :message "Use /session delete NAME."))
                  (delete-session settings rest)
                  (when (and (runtime-session-name runtime)
                             (string= (runtime-session-name runtime) rest))
                    (setf (runtime-session-name runtime) nil)
                    (sync-current-dialog runtime))
                  (refresh-session-sidebar runtime)
                  (refresh-ui-status runtime)
                  (ui-info ui "Deleted session ~A." rest))
                 ((string= sub "rename")
                  (when (string-empty-p rest)
                    (error 'common-harness-error :message "Use /session rename NAME."))
                  (let ((old-name (runtime-session-name runtime)))
                    (unless old-name
                      (error 'common-harness-error
                             :message "No current named session; use /session save NAME first."))
                    (let ((new-name (validate-session-name rest)))
                      (when (and (not (string= old-name new-name))
                                 (session-exists-p settings new-name))
                        (error 'common-harness-error
                               :message (format nil "Session ~A already exists." new-name)))
                      (save-session settings new-name (runtime-messages runtime))
                      (when (and (not (string= old-name new-name))
                                 (session-exists-p settings old-name))
                        (delete-session settings old-name))
                      (setf (runtime-session-name runtime) new-name)
                      (sync-current-dialog runtime)
                      (refresh-session-sidebar runtime)
                      (refresh-ui-status runtime)
                      (ui-info ui "Renamed session ~A to ~A." old-name new-name))))
                 (t
                  (error 'common-harness-error
                         :message "Use /session [list|new|save|load|delete|rename|share|cleanup] ...")))))
           nil)
          ((string= command "new")
           (sync-current-dialog runtime)
           (let* ((dialogs (runtime-dialogs runtime))
                  (index (length dialogs))
                  (name (if (string-empty-p arguments)
                            (dialog-name-for-index index)
                            arguments)))
             (setf (runtime-dialogs runtime)
                   (append dialogs (list (new-dialog name)))
                   (runtime-current-dialog-index runtime) index
                   (runtime-messages runtime) nil
                   (runtime-session-name runtime) nil
                   (runtime-always-allowed runtime) nil)
             (reset-runtime-usage runtime)
             (reset-dialog-view runtime)
             (refresh-session-sidebar runtime)
             (refresh-ui-status runtime)
             (ui-info ui "Started new dialog ~A." name))
           nil)
          ((string= command "compress")
           (compress-runtime-dialog runtime :force t)
           nil)
          ((string= command "clean")
           (setf (runtime-messages runtime) nil
                 (runtime-session-name runtime) nil
                 (runtime-always-allowed runtime) nil)
           (reset-runtime-usage runtime)
           (sync-current-dialog runtime)
           (reset-dialog-view runtime)
           (refresh-session-sidebar runtime)
           (refresh-ui-status runtime)
           (ui-info ui "Dialog cleaned.")
           nil)
          ((string= command "clear")
           (let ((removed (clear-all-session-files settings)))
            (setf (runtime-dialogs runtime) (list (new-dialog "dialog 1"))
                  (runtime-current-dialog-index runtime) 0
                  (runtime-messages runtime) nil
                  (runtime-session-name runtime) nil
                  (runtime-always-allowed runtime) nil)
            (reset-runtime-usage runtime)
             (reset-dialog-view runtime)
             (refresh-session-sidebar runtime)
             (refresh-ui-status runtime)
             (ui-info ui "Cleared all dialogs (~D saved session file~:P removed)."
                      removed))
           nil)
          ((string= command "copyright")
           (ui-write ui "~A~%" +copyright-text+)
           nil)
           ((string= command "update")
            (let ((mode (string-downcase (trim-string arguments))))
              (cond
                ((string-empty-p mode)
                 (update-common-harness ui))
                ((string= mode "check")
                 (update-common-harness ui :check-only t))
                ((string= mode "force")
                 (update-common-harness ui :force t))
                (t
                 (error 'common-harness-error
                        :message "Use /update, /update check, or /update force."))))
            nil)
          ((string= command "restart")
           (setf (runtime-restart-file runtime)
                 (save-restart-snapshot runtime)
                 (runtime-restart-requested-p runtime) t)
           (ui-info ui "Restarting Common Harness while keeping the current session.")
           :restart)
          ((string= command "reload")
           (handler-case
               (reload-runtime runtime)
             (common-harness-error (condition)
               (ui-error ui "~A" (common-harness-error-message condition))))
           nil)
          (t
           (ui-error ui "Unknown command /~A. Try /help." raw-command)
           nil))))))

(defvar *previous-workspace-directory* nil)

(defun skip-shell-space (text position)
  (let ((index position)
        (length (length text)))
    (loop while (and (< index length)
                     (member (char text index) '(#\Space #\Tab)))
          do (incf index))
    index))

(defun read-shell-word (text position)
  "Read a shell word starting at POSITION, honoring single/double quotes.
Returns (values word next-position)."
  (let ((index position)
        (length (length text))
        (quote nil)
        (characters '()))
    (loop while (< index length)
          for character = (char text index)
          do (cond
               ((and (null quote)
                     (member character '(#\Space #\Tab #\; #\&)))
                (return))
               ((and quote (char= character quote))
                (setf quote nil)
                (incf index))
               ((and (null quote)
                     (member character '(#\" #\')))
                (setf quote character)
                (incf index))
               (t
                (push character characters)
                (incf index))))
    (values (coerce (nreverse characters) 'string) index)))

(defun parse-leading-cd-command (command)
  "Parse a leading cd/chdir/Set-Location/sl command from COMMAND.
Returns (values target remainder matched-p). MATCHED-P is NIL when COMMAND
does not start with a directory-change command. TARGET may be empty (home)."
  (let* ((command (trim-string (or command "")))
         (length (length command))
         (position (skip-shell-space command 0)))
    (when (>= position length)
      (return-from parse-leading-cd-command (values nil nil nil)))
    (multiple-value-bind (word after-word)
        (read-shell-word command position)
      (unless (member (string-downcase word)
                      '("cd" "chdir" "set-location" "sl" "pushd")
                      :test #'string=)
        (return-from parse-leading-cd-command (values nil nil nil)))
      (let ((target nil)
            (target-end after-word))
        (loop
          (setf position (skip-shell-space command after-word))
          (when (>= position length)
            (setf target ""
                  target-end length)
            (return))
          (multiple-value-bind (token next-position)
              (read-shell-word command position)
            (let ((lower (string-downcase token)))
              (cond
                ((member lower '("/d" "-path" "-literalpath" "-stackname")
                         :test #'string=)
                 (setf after-word next-position))
                ((string= token "--")
                 (setf after-word next-position))
                (t
                 (setf target token
                       target-end next-position)
                 (return))))))
        (let ((rest-start (skip-shell-space command target-end)))
          (cond
            ((>= rest-start length)
             (values target "" t))
            ((and (<= (+ rest-start 2) length)
                  (string= (subseq command rest-start (+ rest-start 2)) "&&"))
             (values target
                     (trim-string (subseq command (+ rest-start 2)))
                     t))
            ((char= (char command rest-start) #\;)
             (values target
                     (trim-string (subseq command (1+ rest-start)))
                     t))
            (t
             (values nil nil nil))))))))

(defun expand-shell-path-target (target)
  (let* ((target (trim-string (or target "")))
         (home (handler-case
                   (uiop:native-namestring
                    (or (runtime-user-home-directory) (user-homedir-pathname)))
                 (error () (uiop:getenv "HOME")))))
    (cond
      ((string= target "-")
       (or *previous-workspace-directory*
           (error 'common-harness-error
                  :message "No previous workspace directory.")))
      ((string-empty-p target)
       (or home (error 'common-harness-error
                       :message "Could not determine the home directory.")))
      (t
       (let ((expanded target))
         (when home
           (setf expanded (string-replace-all expanded "$HOME" home)
                 expanded (string-replace-all expanded "${HOME}" home)))
         expanded)))))

(defun resolve-workspace-directory (target)
  (let* ((target (expand-shell-path-target target))
         (expanded (expand-path target))
         (resolved (handler-case (probe-file expanded)
                     (error () nil))))
    (cond
      ((null resolved)
       (error 'common-harness-error
              :message (format nil "Directory does not exist: ~A" target)))
      ((not (uiop:directory-exists-p resolved))
       (error 'common-harness-error
              :message (format nil "Not a directory: ~A" target)))
      (t
       (uiop:ensure-directory-pathname (truename resolved))))))

(defun change-workspace-directory (runtime target)
  "Resolve TARGET, change the harness process working directory, and refresh
the workspace header and background git/toolchain probe."
  (let* ((ui (runtime-ui runtime))
         (current (uiop:getcwd))
         (directory (resolve-workspace-directory target)))
    (change-process-directory directory)
    (setf *previous-workspace-directory* current
          (ui-env-versions-cache ui) :unset
          (ui-env-versions-key ui) nil)
    (refresh-system-prompt runtime)
    (refresh-ui-status runtime)
    (ui-start-environment-probe ui :force t :refresh-versions t)
    (if (ui-fullscreen-p ui)
        (ui-render ui)
        (ui-info ui "~A" (settings-workspace-line)))
    directory))

(defun run-bang-command (runtime line)
  "Execute a user-entered !COMMAND locally without calling the model.
Leading cd/chdir/Set-Location commands update the harness workspace instead of
running in a throwaway shell, and can prefix further commands with && or ;."
  (let* ((ui (runtime-ui runtime))
         (settings (runtime-settings runtime))
         (transport (settings-transport settings))
         (command (trim-string (subseq line 1))))
    (when (string-empty-p command)
      (ui-warning ui "Use !COMMAND to run a local ~A command."
                  (direct-shell-name transport))
      (return-from run-bang-command nil))
    (handler-case
        (progn
          (loop
            (multiple-value-bind (target remainder matched-p)
                (parse-leading-cd-command command)
              (unless matched-p
                (return))
              (change-workspace-directory runtime target)
              (when (string-empty-p remainder)
                (return-from run-bang-command nil))
              (setf command remainder)))
          (multiple-value-bind (output exit-code truncated-p timed-out-p)
              (run-captured-command
               (direct-shell-command-arguments command :transport transport)
               :timeout (settings-timeout settings)
               :output-limit (settings-max-output-chars settings))
            (ui-shell-result ui output exit-code truncated-p timed-out-p)))
      (harness-interrupted ()
        (ui-warning ui "Interrupted."))
      (common-harness-error (condition)
        (ui-error ui "~A" (common-harness-error-message condition)))
      (error (condition)
        (ui-error ui "Shell command failed: ~A" condition)))
    nil))

(defun run-once (runtime prompt)
  (let ((ui (runtime-ui runtime)))
    (ui-set-title-state ui :idle)
    (ui-user-message ui prompt)
    (cond
      ((and (plusp (length prompt))
            (char= (char prompt 0) #\@))
       (send-user-message runtime (subseq prompt 1)))
      ((and (plusp (length prompt))
            (char= (char prompt 0) #\!))
       (run-bang-command runtime prompt))
      (t
       (send-user-message runtime prompt)))
    0))

(defun interactive-run-turn (runtime text &key (display-user t))
  "Send TEXT to the model with the ESC/F5 watcher active. Returns
(values result retry-requested-p)."
  (let* ((ui (runtime-ui runtime))
         (settings (runtime-settings runtime))
         (watcher nil)
         (result nil)
         (retry nil))
    (when display-user
      (ui-user-message ui text))
    (setf (runtime-last-prompt runtime) text)
    (record-prompt-history runtime text)
    (reset-turn-control)
    (ui-set-busy ui t)
    (setf watcher (start-turn-watcher settings ui))
    (unwind-protect
         (setf result (interactive-send runtime text))
      (stop-turn-watcher watcher)
      (setf retry *retry-requested*)
      (ui-set-busy ui nil))
    (refresh-ui-status runtime)
    (ui-start-environment-probe ui :force t)
    (values result retry)))

(defun run-interactive (runtime)
  (let ((ui (runtime-ui runtime)))
    (setf (runtime-interactive-p runtime) t)
    (ui-enter-fullscreen ui)
    (setf (ui-agent-change-fn ui)
          (lambda (agent)
            (refresh-system-prompt runtime)
            (refresh-ui-status runtime)
            (ui-info ui "Switched agent to ~A." (agent-profile-name agent))))
    (ui-start-environment-probe ui :force t :refresh-versions t)
    (ui-set-title-state ui :idle)
    (let ((exit-code
            (unwind-protect
                 (progn
                   (ui-banner ui (runtime-skills runtime))
                   (when (runtime-messages runtime)
                     (ui-restore-messages ui (runtime-messages runtime)))
                   (refresh-ui-status runtime)
                   (when (ui-fullscreen-p ui)
                     (start-auto-update-check))
                   (let ((*ui-idle-hook*
                           (lambda () (process-update-events runtime))))
                     (labels ((turn-and-retry (text &key (display-user t))
                                (let ((retry t)
                                      (count 0))
                                  (loop while (and retry (< count 5))
                                        do (incf count)
                                           (multiple-value-bind (result next-retry)
                                               (interactive-run-turn runtime text
                                                                     :display-user display-user)
                                             (declare (ignore result))
                                             (setf retry next-retry))
                                           (when retry
                                             (ui-info ui "Retrying previous prompt."))))))
                       (loop
                         (let ((line
                                 (let ((*completion-providers*
                                         (settings-provider-names (runtime-settings runtime)))
                                       (*completion-current-provider*
                                         (settings-provider-name (runtime-settings runtime)))
                                       (*completion-agents*
                                         (agent-name-list
                                          (settings-agents (runtime-settings runtime))))
                                       (*completion-models*
                                         (let ((provider (settings-provider (runtime-settings runtime))))
                                           (copy-list (provider-models provider))))
                                       (*completion-skills*
                                         (mapcar #'skill-name (runtime-skills runtime)))
                                       (*completion-transport*
                                         (settings-transport (runtime-settings runtime))))
                                   (ui-read-line ui :completion-enabled-p t))))
                           (cond
                             ((eq line :eof)
                              (unless (ui-fullscreen-p ui)
                                (ui-fresh-line ui))
                              (return 0))
                             ((eq line :interrupt)
                              (ui-info ui "No active request. Use /wq to exit."))
                             ((eq line :retry)
                              (if (runtime-last-prompt runtime)
                                  (progn
                                    (ui-info ui "Retrying previous prompt.")
                                    (turn-and-retry (runtime-last-prompt runtime)
                                                    :display-user t))
                                  (ui-warning ui "No previous prompt to retry.")))
                             (t
                              (let ((trimmed (trim-string line)))
                                (when (not (string-empty-p trimmed))
                                  (when (ui-fullscreen-p ui)
                                    (setf (ui-scroll-offset ui) 0))
                                  (if (ui-fullscreen-p ui)
                                      (progn
                                        (ui-clear-feedback ui)
                                        (if (or (char= (char trimmed 0) #\!)
                                                (and (> (length trimmed) 1)
                                                     (char= (char trimmed 0) #\/)
                                                     (not (string-prefix-p "//" trimmed))))
                                            (ui-command-echo ui trimmed)
                                            (ui-user-message ui trimmed)))
                                      (unless (interactive-stream-p *standard-input*)
                                        (ui-write ui "~A~%" (strip-ansi trimmed)))))
                                (cond
                                  ((string-empty-p trimmed)
                                   nil)
                                  ((char= (char trimmed 0) #\@)
                                   (if (= (length trimmed) 1)
                                       (ui-warning ui "Use @TEXT to send literal text to the model.")
                                       (turn-and-retry (subseq trimmed 1)
                                                       :display-user nil)))
                                  ((char= (char trimmed 0) #\!)
                                   (run-bang-command runtime trimmed)
                                   (refresh-ui-status runtime)
                                   nil)
                                  ((and (> (length trimmed) 1)
                                        (char= (char trimmed 0) #\/))
                                   (if (string-prefix-p "//" trimmed)
                                       (progn
                                         (turn-and-retry (subseq trimmed 1)
                                                         :display-user nil)
                                         nil)
                                       (handler-case
                                           (let ((result (handle-command runtime trimmed)))
                                             (refresh-ui-status runtime)
                                             (when (member result '(:exit :restart))
                                               (return 0)))
                                         (common-harness-error (condition)
                                           (ui-error ui "~A"
                                                     (common-harness-error-message condition))
                                           (refresh-ui-status runtime))
                                         (error (condition)
                                           (ui-error ui "Unexpected error: ~A" condition)
                                           (refresh-ui-status runtime))))
                                   nil)
                                  (t
                                   (turn-and-retry trimmed :display-user nil)
                                   nil))))))))))
              (ui-leave-fullscreen ui)
              (ui-set-title-state ui :idle))))
      (if (runtime-restart-requested-p runtime)
          (restart-harness runtime)
          exit-code))))

(defun main (&optional (arguments (uiop:command-line-arguments)))
  (handler-case
      (let ((cli (parse-command-line arguments)))
        (cond
          ((cli-help cli)
           (print-help)
           0)
          ((cli-version cli)
           (print-version)
           0)
          (t
           (let* ((runtime (load-runtime cli))
                  (prompt (cli-prompt cli)))
             (if prompt
                 (run-once runtime prompt)
                 (run-interactive runtime))))))
    (common-harness-error (condition)
      (format *error-output* "error: ~A~%" (common-harness-error-message condition))
      1)
    (error (condition)
      (format *error-output* "fatal: ~A~%" condition)
      1)))
