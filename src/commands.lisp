(in-package #:common-harness)

;;;; Slash command metadata. Shared by /help, completion, and the interactive
;;;; suggestion panel.

(defstruct slash-command
  name
  usage
  description)

(defstruct completion-item
  value
  label
  (description "")
  (suffix ""))

(defparameter *slash-commands*
  (list
   (make-slash-command :name "help"
                       :usage "/help"
                       :description "show commands")
   (make-slash-command :name "settings"
                       :usage "/settings [show|set KEY VALUE]"
                       :description "show or change settings")
   (make-slash-command :name "provider"
                       :usage "/provider [NAME]"
                       :description "show or switch provider")
   (make-slash-command :name "model"
                       :usage "/model [ID|INDEX]"
                       :description "show or choose a model")
   (make-slash-command :name "switch"
                       :usage "/switch [AGENT]"
                       :description "show or switch built-in agent")
   (make-slash-command :name "agents"
                       :usage "/agents"
                       :description "list built-in agents")
   (make-slash-command :name "thinking"
                       :usage "/thinking [low|high|max]"
                       :description "show or set thinking effort")
   (make-slash-command :name "context"
                       :usage "/context [TOKENS]"
                       :description "show or set context length")
   (make-slash-command :name "permissions"
                       :usage "/permissions [allow|ask|readonly]"
                       :description "show or set permission mode")
   (make-slash-command :name "login"
                       :usage "/login [PROVIDER [API_KEY]]"
                       :description "list providers or log in and choose a model")
   (make-slash-command :name "logout"
                       :usage "/logout [PROVIDER]"
                       :description "remove stored provider login")
   (make-slash-command :name "identity"
                       :usage "/identity [user|assistant LABEL]"
                       :description "show or set labels")
   (make-slash-command :name "skills"
                       :usage "/skills [reload|add PATH|remove NAME]"
                       :description "manage skills")
   (make-slash-command :name "skill"
                       :usage "/skill NAME"
                       :description "show a skill's instructions")
   (make-slash-command :name "sessions"
                       :usage "/sessions"
                       :description "list saved sessions")
   (make-slash-command :name "session"
                       :usage "/session [new|save|load|delete|rename|share ...]"
                       :description "manage sessions")
   (make-slash-command :name "new"
                       :usage "/new [NAME]"
                       :description "start a new dialog")
   (make-slash-command :name "clean"
                       :usage "/clean"
                       :description "clear the current dialog")
   (make-slash-command :name "clear"
                       :usage "/clear"
                       :description "clear all dialogs")
   (make-slash-command :name "copyright"
                       :usage "/copyright"
                       :description "show copyright and license notice")
   (make-slash-command :name "update"
                       :usage "/update [check]"
                       :description "check GitHub for a newer release and update")
   (make-slash-command :name "reload"
                       :usage "/reload"
                       :description "reload settings, credentials, and skills")
   (make-slash-command :name "wq"
                       :usage "/wq"
                       :description "exit")))

(defun slash-command-usage-lines ()
  (mapcar (lambda (spec)
            (format nil "  ~39A ~A"
                    (slash-command-usage spec)
                    (slash-command-description spec)))
          *slash-commands*))

(defun find-slash-command (name)
  (find (string-downcase (trim-string (or name "")))
        *slash-commands*
        :key #'slash-command-name :test #'string=))

(defun slash-command-completions (input)
  "Return matching slash-command specs for a command being typed."
  (when (and (stringp input)
             (not (string-empty-p input))
             (char= (char input 0) #\/)
             (or (= (length input) 1)
                 (not (char= (char input 1) #\/)))
             (not (find-if (lambda (character)
                             (member character '(#\Space #\Tab)))
                           input)))
    (let ((prefix (string-downcase input)))
      (remove-if-not
       (lambda (spec)
         (string-prefix-p prefix (concat "/" (slash-command-name spec))))
       *slash-commands*))))

(defun longest-common-prefix (strings)
  (if (null strings)
      ""
      (let ((prefix (first strings)))
        (dolist (string (rest strings) prefix)
          (let ((count (loop for index below (min (length prefix) (length string))
                             while (char= (char prefix index) (char string index))
                             finally (return index))))
            (setf prefix (subseq prefix 0 count)))))))

;;;; General completion items: slash commands, subcommands, options, shell

(defvar *completion-providers* nil)
(defvar *completion-current-provider* nil)
(defvar *completion-agents* nil)
(defvar *completion-models* nil)
(defvar *completion-skills* nil)

(defparameter *default-completion-agents*
  '("expert" "planner" "general" "explorer" "toolmaker" "teacher"))

(defparameter *setting-keys*
  '("theme" "auto_compaction" "notices" "warnings" "hide_thinking"
    "http_idle_timeout" "session_sharing" "transport" "steering_mode"
    "follow_up_mode" "terminal_progress" "permission_mode" "prompt_history"
    "fast_mode" "ultrafast_mode" "provider" "model" "agent" "thinking"
    "context_length" "max_steps" "max_tokens" "temperature" "color"
    "identity.user" "identity.assistant"))

(defun completion-provider-names ()
  (or *completion-providers*
      (if (fboundp 'default-provider-catalog)
          (mapcar #'provider-name (default-provider-catalog))
          '("deepseek" "openai" "claude" "kimi" "kimi-cn" "minimax" "qwen"
            "zai" "xai" "nvidia" "openrouter" "vercel" "google" "opencode"
            "ollama" "lm-studio"))))

(defun completion-agent-names ()
  (or *completion-agents* *default-completion-agents*))

(defun completion-setting-keys ()
  *setting-keys*)

(defun completion-option (value description)
  (list value description))

(defparameter *option-choices*
  '(("thinking" . (("low" . "quick reasoning pass")
                   ("high" . "careful reasoning")
                   ("max" . "maximum reasoning depth")))
    ("permissions" . (("allow" . "allow all tool calls")
                      ("ask" . "ask for sensitive operations")
                      ("readonly" . "deny mutating operations")))
    ("permission_mode" . (("allow" . "allow all tool calls")
                          ("ask" . "ask for sensitive operations")
                          ("readonly" . "deny mutating operations")))
    ("identity" . (("user" . "set user label")
                   ("assistant" . "set assistant label")))
    ("skills" . (("reload" . "reload skills from disk")
                 ("add" . "install a skill from PATH")
                 ("remove" . "remove a managed skill")))
    ("session" . (("new" . "start a new named session")
                  ("save" . "save the current session")
                  ("load" . "load a saved session")
                  ("delete" . "delete a saved session")
                  ("rename" . "rename the current session")
                  ("share" . "export a shareable transcript")))
    ("update" . (("check" . "check for a new release without installing")))
    ("settings" . (("show" . "show current settings")
                   ("set" . "set a setting value")))
    ("theme" . (("nascence" . "default cyan/magenta palette")
                ("ocean" . "blue/cyan palette")
                ("forest" . "green palette")
                ("amber" . "warm amber palette")
                ("mono" . "monochrome text")
                ("light" . "light terminal palette")))
    ("transport" . (("auto" . "detect platform shell")
                    ("posix" . "POSIX sh -c")
                    ("powershell" . "PowerShell -Command")
                    ("cmd" . "Windows cmd.exe")))
    ("steering_mode" . (("interrupt" . "abort the active request immediately")
                        ("queue" . "finish the current model step, then stop")))
    ("follow_up_mode" . (("auto" . "continue automatically after tool results")
                         ("manual" . "wait for the user after tool results")))))

(defun option-completion-items (command options prefix base)
  (loop for (value . description) in options
        when (string-prefix-p prefix value :test #'char-equal)
        collect (make-completion-item
                 :value (concat base value)
                 :label value
                 :description description
                 :suffix "")))

(defun provider-completion-items (command prefix base)
  (declare (ignore command))
  (let* ((providers (completion-provider-names))
         (current (and *completion-current-provider*
                       (find *completion-current-provider* providers
                             :test #'string-equal)))
         (ordered (if current
                      (cons current (remove current providers
                                            :test #'string-equal))
                      providers)))
    (loop for name in ordered
          when (string-prefix-p prefix name :test #'char-equal)
          collect (make-completion-item
                   :value (concat base name)
                   :label name
                   :description "provider"
                   :suffix " "))))

(defun agent-completion-items (prefix base)
  (loop for name in (completion-agent-names)
        when (string-prefix-p prefix name :test #'char-equal)
        collect (make-completion-item
                 :value (concat base name)
                 :label name
                 :description "agent"
                 :suffix "")))

(defun setting-key-completion-items (prefix base)
  (loop for key in (completion-setting-keys)
        when (string-prefix-p prefix key :test #'char-equal)
        collect (make-completion-item
                 :value (concat base key)
                 :label key
                 :description "setting"
                 :suffix " ")))

(defun argument-completion-items (command rest)
  "Completion items for arguments after COMMAND. REST is the text after the
command name (including leading space)."
  (let* ((trimmed (string-left-trim '(#\Space #\Tab) rest))
         (base (concat "/" command " "))
         (trailing-space-p (and (plusp (length rest))
                                (member (char rest (1- (length rest)))
                                        '(#\Space #\Tab))))
         (parts (if (string-empty-p trimmed)
                    nil
                    (split-string trimmed #\Space)))
         (last-token (if (and (not (string-empty-p trimmed))
                              (not trailing-space-p))
                         (car (last parts))
                         ""))
         (prefix-text (if (and (not (string-empty-p trimmed))
                               (not trailing-space-p))
                          (subseq trimmed 0
                                  (- (length trimmed) (length last-token)))
                          trimmed)))
    (cond
      ((string= command "login")
       (if (or (string-empty-p trimmed)
               (and (= (length parts) 1) (not trailing-space-p)))
          (provider-completion-items command last-token base)
           nil))
      ((member command '("logout" "provider") :test #'string=)
       (provider-completion-items command last-token base))
      ((member command '("switch" "agent") :test #'string=)
       (agent-completion-items last-token base))
      ((member command '("thinking" "permissions" "identity" "skills"
                         "session" "update")
               :test #'string=)
       (option-completion-items
        command (cdr (assoc command *option-choices* :test #'string=))
        last-token base))
      ((string= command "settings")
       (cond
         ((or (string-empty-p trimmed)
              (and (= (length parts) 1) (not trailing-space-p)))
          (option-completion-items
           command (cdr (assoc "settings" *option-choices* :test #'string=))
           last-token base))
         ((and (>= (length parts) 1)
               (string= (first parts) "set")
               (or (= (length parts) 1)
                   (and (= (length parts) 2) (not trailing-space-p))))
          (setting-key-completion-items
           (if (= (length parts) 1) "" last-token)
           (concat base "set ")))
         ((and (>= (length parts) 2)
               (string= (first parts) "set")
               (let ((options (cdr (assoc (second parts) *option-choices*
                                          :test #'string=))))
                 (and options
                      (or (= (length parts) 2)
                          (and (= (length parts) 3) (not trailing-space-p))))))
          (let ((options (cdr (assoc (second parts) *option-choices*
                                     :test #'string=))))
            (option-completion-items
             command options
             (if (= (length parts) 2) "" last-token)
             (concat base "set " (second parts) " "))))
         (t nil)))
      ((string= command "model")
       (loop for model in *completion-models*
             when (string-prefix-p last-token model :test #'char-equal)
             collect (make-completion-item
                      :value (concat base model)
                      :label model
                      :description "model"
                      :suffix "")))
      ((string= command "skill")
       (loop for skill in *completion-skills*
             when (string-prefix-p last-token skill :test #'char-equal)
             collect (make-completion-item
                      :value (concat base skill)
                      :label skill
                      :description "skill"
                      :suffix "")))
      (t nil))))

(defun split-slash-input (input)
  (let ((body (subseq input 1)))
    (let ((space (position-if (lambda (character)
                                (member character '(#\Space #\Tab)))
                              body)))
      (if space
          (values (string-downcase (subseq body 0 space))
                  (subseq body space))
          (values (string-downcase body) nil)))))

(defun slash-command-completion-items (input)
  (loop for spec in (slash-command-completions input)
        collect (make-completion-item
                 :value (concat "/" (slash-command-name spec))
                 :label (slash-command-usage spec)
                 :description (slash-command-description spec)
                 :suffix " ")))

(defun slash-completion-items (input)
  (multiple-value-bind (command rest) (split-slash-input input)
    (let ((exact (find-slash-command command)))
      (cond
        ((null rest)
         (let ((argument-items (and exact
                                    (argument-completion-items command ""))))
           (cond
             (argument-items argument-items)
             (exact nil)
             (t (slash-command-completion-items input)))))
        (t
         (when exact
           (argument-completion-items command rest)))))))

;;;; Shell completions

(defun completion-prefix-match-p (prefix string)
  (let ((prefix-length (length prefix)))
    (and (<= prefix-length (length string))
         (loop for index below prefix-length
               always (char-equal (char prefix index)
                                  (char string index))))))

(defun shell-command-input-p (input)
  (and (stringp input)
       (plusp (length input))
       (char= (char input 0) #\!)
       (or (= (length input) 1)
           (not (char= (char input 1) #\!)))))

(defvar *path-executables-cache* nil)

(defun path-executable-names ()
  (or *path-executables-cache*
      (setf *path-executables-cache*
            (let ((path (uiop:getenv "PATH"))
                  (seen (make-hash-table :test 'equal))
                  (names '()))
              (when (and path (not (string-empty-p path)))
                (dolist (entry (split-string path (if (windows-p) #\; #\:)))
                  (let* ((entry (string-trim (list #\Space #\Tab #\") entry))
                         (directory (if (string-empty-p entry)
                                        (uiop:getcwd)
                                        (expand-directory entry))))
                    (when (uiop:directory-exists-p directory)
                      (dolist (file (ignore-errors
                                     (uiop:directory-files directory)))
                        (when file
                          (let ((name (file-namestring file)))
                            (when (and name
                                       (plusp (length name))
                                       (not (gethash name seen)))
                              (setf (gethash name seen) t)
                              (push name names)))))))))
              (sort names #'string<)))))

(defun split-path-token (token)
  (let ((separator (position-if (lambda (character)
                                 (member character '(#\/ #\\)))
                               token
                               :from-end t)))
    (if separator
        (values (subseq token 0 (1+ separator))
                (subseq token (1+ separator)))
        (values "" token))))

(defun path-root-directory (directory-part)
  (when (not (string-empty-p directory-part))
    (handler-case
        (cond
          ((string-prefix-p "~/" directory-part)
           (uiop:ensure-directory-pathname
            (merge-pathnames (subseq directory-part 2)
                             (user-homedir-pathname))))
          ((string-prefix-p "~\\" directory-part)
           (uiop:ensure-directory-pathname
            (merge-pathnames (subseq directory-part 2)
                             (user-homedir-pathname))))
          ((or (member (char directory-part 0) '(#\/ #\\))
               (and (windows-p)
                    (>= (length directory-part) 2)
                    (char= (char directory-part 1) #\:)))
           (uiop:ensure-directory-pathname
            (uiop:parse-native-namestring directory-part)))
          (t
           (uiop:ensure-directory-pathname
            (merge-pathnames directory-part (uiop:getcwd)))))
      (error () nil))))

(defun path-completion-items (input token-start token)
  (multiple-value-bind (directory-part base)
      (split-path-token token)
    (let* ((directory-prefix (if (string-empty-p directory-part)
                                 ""
                                 directory-part))
           (root (if (string-empty-p directory-part)
                     (uiop:ensure-directory-pathname (uiop:getcwd))
                     (path-root-directory directory-prefix))))
      (when (and root (uiop:directory-exists-p root))
        (let ((entries '()))
          (dolist (file (ignore-errors (uiop:directory-files root)))
            (when file
              (let ((name (file-namestring file)))
                (when (and name (completion-prefix-match-p base name))
                  (push (list name nil) entries)))))
          (dolist (subdirectory (ignore-errors (uiop:subdirectories root)))
            (when subdirectory
              (let ((name (pathname-last-directory-name subdirectory)))
                (when (and name (completion-prefix-match-p base name))
                  (push (list (concat name (if (windows-p) "\\" "/")) t)
                        entries)))))
          (loop for entry in (sort entries #'string<
                                   :key (lambda (item) (first item)))
                for name = (first entry)
                for directory-p = (second entry)
                for value = (concat (subseq input 0 token-start)
                                    directory-prefix name)
                collect (make-completion-item
                         :value value
                         :label value
                         :description (if directory-p "directory" "file")
                         :suffix (if directory-p "" " "))))))))

(defun executable-completion-items (input name-prefix)
  (loop for name in (path-executable-names)
        when (completion-prefix-match-p name-prefix name)
        collect (make-completion-item
                 :value (concat "!" name)
                 :label (concat "!" name)
                 :description "command"
                 :suffix " ")))

(defun shell-completion-items (input)
  (cond
    ((= (length input) 1)
     (list (make-completion-item
            :value "!"
            :label "!command"
            :description (format nil "run in ~A" (direct-shell-name))
            :suffix "")))
    (t
     (let ((space-position (position-if (lambda (character)
                                         (member character '(#\Space #\Tab)))
                                       input
                                       :from-end t)))
       (if space-position
           (let* ((token-start (1+ space-position))
                  (token (subseq input token-start)))
             (path-completion-items input token-start token))
           (let ((token (subseq input 1)))
             (if (find-if (lambda (character)
                            (member character '(#\/ #\\)))
                          token)
                 (path-completion-items input 1 token)
                 (executable-completion-items input token))))))))

(defun completion-items-for-input (input)
  (when (stringp input)
    (cond
      ((and (plusp (length input))
            (char= (char input 0) #\/)
            (or (= (length input) 1)
                (not (char= (char input 1) #\/))))
       (slash-completion-items input))
      ((string= input "@")
       (list (make-completion-item
              :value "@"
              :label "@TEXT"
              :description "send literal text to the model"
              :suffix "")))
      ((shell-command-input-p input)
       (shell-completion-items input))
      (t nil))))
