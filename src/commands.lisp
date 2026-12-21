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
   (make-slash-command :name "capabilities"
                       :usage "/capabilities"
                       :description "show model capabilities and enabled tools")
   (make-slash-command :name "context"
                       :usage "/context [TOKENS]"
                       :description "show or set context length")
   (make-slash-command :name "permissions"
                       :usage "/permissions [allow|ask|readonly]"
                       :description "show or set permission mode")
   (make-slash-command :name "login"
                       :usage "/login [PROVIDER [API_KEY]]"
                       :description "list providers or log in, choose model, thinking, and speed")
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
                       :usage "/session [list|new|save|load|delete|rename|share|cleanup ...]"
                       :description "list or manage sessions")
   (make-slash-command :name "new"
                       :usage "/new [NAME]"
                       :description "start a new dialog")
   (make-slash-command :name "compress"
                       :usage "/compress"
                       :description "compress older conversation turns into a summary")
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
                       :usage "/update [check|force]"
                       :description "check GitHub for a newer release and update")
   (make-slash-command :name "restart"
                       :usage "/restart"
                       :description "restart the harness while keeping the current session")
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
(defvar *completion-transport* nil)

(defparameter *default-completion-agents*
  '("expert" "planner" "general" "explorer" "toolmaker" "teacher"))

(defparameter *setting-keys*
  '("theme" "currency" "dialog_style" "auto_compaction" "compression"
    "compression_threshold" "compression_keep_turns" "compression_max_tokens"
    "notices" "warnings" "hide_thinking" "http_idle_timeout"
    "session_sharing" "session_retention_days" "transport" "steering_mode" "follow_up_mode"
    "terminal_progress" "permission_mode" "prompt_history" "compute_speed"
    "provider" "model" "agent" "thinking" "context_length"
    "max_steps" "max_tokens" "temperature" "color" "identity.user"
    "identity.assistant"))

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

(defparameter *theme-options*
  '(("nascence" . "default cyan/magenta palette")
    ("ocean" . "blue/cyan palette")
    ("forest" . "green palette")
    ("amber" . "warm amber palette")
    ("mono" . "monochrome text")
    ("light" . "light terminal palette")
    ("github" . "GitHub Dark palette")
    ("dracula" . "Dracula palette")
    ("gruvbox" . "Gruvbox dark palette")
    ("iceberg" . "Iceberg dark palette")
    ("moonfly" . "Moonfly palette")
    ("night-owl" . "Night Owl palette")
    ("nightly" . "Nightly palette")
    ("tokyo-night" . "Tokyo Night palette")
    ("afterglow" . "Afterglow palette")
    ("the-foundation" . "The Foundation palette (Arknights: Endfield)")
    ("endfield" . "Endfield palette")
    ("rhodes-island" . "Rhodes Island palette")))

(defparameter *theme-names* (mapcar #'car *theme-options*))

(defparameter *option-choices*
  `(("thinking" . (("low" . "quick reasoning pass")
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
    ("session" . (("list" . "list saved historical conversations")
                  ("new" . "start a new named session")
                  ("save" . "save the current session")
                  ("load" . "load a saved session")
                  ("delete" . "delete a saved session")
                  ("rename" . "rename the current session")
                  ("share" . "export a shareable transcript")
                  ("cleanup" . "delete expired saved sessions now")))
    ("update" . (("check" . "check for a new release without installing")
                 ("force" . "reinstall the latest release, overwriting the executable")))
    ("settings" . (("show" . "show current settings")
                   ("set" . "set a setting value")))
    ("theme" . ,*theme-options*)
    ("currency" . (("USD" . "US Dollar cost display")
                   ("CNY" . "Chinese Yuan cost display")
                   ("EUR" . "Euro cost display")
                   ("GBP" . "British Pound cost display")))
    ("dialog_style" . (("theme" . "use the active theme's dialog box style")
                       ("rounded" . "rounded dialog corners")
                       ("square" . "square dialog corners")
                       ("double" . "double-line dialog box")
                       ("heavy" . "heavy-line dialog box")
                       ("dashed" . "dashed dialog box")
                       ("ascii" . "ASCII-only dialog box")))
    ("transport" . (("auto" . "detect platform shell")
                    ("posix" . "POSIX sh -c")
                    ("powershell" . "PowerShell -Command")
                    ("cmd" . "Windows cmd.exe")))
    ("steering_mode" . (("interrupt" . "abort the active request immediately")
                        ("queue" . "finish the current model step, then stop")))
    ("follow_up_mode" . (("auto" . "continue automatically after tool results")
                         ("manual" . "wait for the user after tool results")))
    ("compression" . (("auto" . "compress at the threshold percentage")
                      ("on" . "always compress older turns")
                      ("off" . "disable automatic compression")))
    ("context_compression" . (("auto" . "compress at the threshold percentage")
                              ("on" . "always compress older turns")
                              ("off" . "disable automatic compression")))
    ("compression_mode" . (("auto" . "compress at the threshold percentage")
                           ("on" . "always compress older turns")
                           ("off" . "disable automatic compression")))
    ("compute_speed" . (("standard" . "standard compute speed")
                        ("fast" . "faster, lower-preamble replies")
                        ("ultrafast" . "minimal deliberation, shortest replies")))))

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
                    (remove-if #'string-empty-p
                               (split-string trimmed #\Space))))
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

;;;; Shell command catalogs. POSIX shell builtins/utilities follow POSIX.1-2017
;;;; and GNU bash builtins; cmd.exe builtins follow Microsoft's Windows
;;;; commands reference; PowerShell cmdlets/aliases follow Microsoft Learn
;;;; PowerShell documentation. They drive completion labels and help by the
;;;; active shell transport.

(defparameter *posix-shell-commands*
  '((":" . "POSIX special builtin")
    ("." . "POSIX special builtin: source file")
    ("[" . "POSIX test builtin")
    ("alias" . "define shell alias")
    ("awk" . "pattern scanning utility")
    ("basename" . "strip directory from filename")
    ("bg" . "resume job in background")
    ("break" . "exit loop")
    ("builtin" . "run shell builtin")
    ("cat" . "concatenate files")
    ("cd" . "change working directory")
    ("chmod" . "change file mode")
    ("chown" . "change file owner")
    ("command" . "run command bypassing functions")
    ("compgen" . "generate bash completions")
    ("complete" . "specify bash completions")
    ("continue" . "continue loop")
    ("cp" . "copy files")
    ("curl" . "transfer URL")
    ("cut" . "select fields from lines")
    ("date" . "print or set date")
    ("declare" . "declare bash variables")
    ("df" . "report filesystem usage")
    ("diff" . "compare files")
    ("dirs" . "show directory stack")
    ("dirname" . "strip last path component")
    ("du" . "estimate file space")
    ("echo" . "print text")
    ("env" . "run command in environment")
    ("eval" . "evaluate shell command")
    ("exec" . "replace shell with command")
    ("exit" . "exit shell")
    ("export" . "export environment variables")
    ("expr" . "evaluate expression")
    ("false" . "return failure")
    ("fc" . "edit or re-execute history")
    ("fg" . "resume job in foreground")
    ("file" . "identify file type")
    ("find" . "search filesystem")
    ("fd" . "fast file finder")
    ("getopts" . "parse shell options")
    ("git" . "distributed version control")
    ("grep" . "search text")
    ("hash" . "remember command locations")
    ("head" . "print first lines")
    ("help" . "bash help")
    ("hexdump" . "display file bytes")
    ("history" . "show command history")
    ("id" . "show user and group ids")
    ("jobs" . "list shell jobs")
    ("jq" . "JSON processor")
    ("kill" . "send signal to process")
    ("let" . "evaluate arithmetic")
    ("ln" . "create links")
    ("local" . "define local variable")
    ("ls" . "list directory")
    ("make" . "build with Make")
    ("mkdir" . "create directories")
    ("mv" . "move files")
    ("nl" . "number lines")
    ("od" . "dump files")
    ("patch" . "apply diff")
    ("popd" . "pop directory stack")
    ("printf" . "formatted print")
    ("ps" . "report processes")
    ("pushd" . "push directory stack")
    ("pwd" . "print working directory")
    ("read" . "read line into variables")
    ("readlink" . "resolve symbolic link")
    ("readonly" . "mark variable readonly")
    ("realpath" . "resolve absolute path")
    ("return" . "return from function")
    ("rg" . "ripgrep text search")
    ("rm" . "remove files")
    ("rmdir" . "remove directories")
    ("sed" . "stream editor")
    ("set" . "set shell options or variables")
    ("shift" . "shift positional parameters")
    ("shopt" . "set bash options")
    ("sleep" . "delay execution")
    ("sort" . "sort lines")
    ("source" . "read and execute shell file")
    ("stat" . "display file status")
    ("strings" . "print printable strings")
    ("tail" . "print last lines")
    ("tar" . "archive files")
    ("tee" . "duplicate output")
    ("test" . "evaluate conditional expression")
    ("time" . "report command duration")
    ("times" . "display shell times")
    ("touch" . "change file times")
    ("tr" . "translate characters")
    ("trap" . "set signal traps")
    ("true" . "return success")
    ("type" . "describe command")
    ("typeset" . "declare bash variables")
    ("ulimit" . "set resource limits")
    ("umask" . "set file creation mask")
    ("unalias" . "remove alias")
    ("uname" . "print system information")
    ("uniq" . "filter duplicate lines")
    ("unset" . "remove variables or functions")
    ("wait" . "wait for jobs")
    ("wc" . "count lines, words, bytes")
    ("wget" . "download files")
    ("which" . "locate executable")
    ("whoami" . "print current user")
    ("xargs" . "build command lines")
    ("yes" . "repeat a string")))

(defparameter *cmd-shell-commands*
  '(("assoc" . "cmd.exe builtin")
    ("attrib" . "display or change file attributes")
    ("call" . "cmd.exe builtin: call batch file")
    ("cd" . "cmd.exe builtin: change directory")
    ("chdir" . "cmd.exe builtin: change directory")
    ("cls" . "cmd.exe builtin: clear screen")
    ("cmd" . "start a command shell")
    ("color" . "cmd.exe builtin: set console colors")
    ("copy" . "copy files")
    ("date" . "display or set date")
    ("del" . "delete files")
    ("dir" . "list directory")
    ("echo" . "cmd.exe builtin: print text")
    ("endlocal" . "cmd.exe builtin: end local environment")
    ("erase" . "delete files")
    ("exit" . "cmd.exe builtin: exit shell")
    ("fc" . "compare files")
    ("find" . "search text in files")
    ("findstr" . "search strings in files")
    ("for" . "cmd.exe builtin: loop command")
    ("ftype" . "display or change file types")
    ("goto" . "cmd.exe builtin: jump label")
    ("help" . "show cmd.exe help")
    ("hostname" . "print computer name")
    ("if" . "cmd.exe builtin: conditional command")
    ("ipconfig" . "show IP configuration")
    ("md" . "create directories")
    ("mkdir" . "create directories")
    ("more" . "page through output")
    ("move" . "move files")
    ("net" . "network configuration")
    ("netsh" . "network configuration")
    ("path" . "cmd.exe builtin: set PATH")
    ("pause" . "cmd.exe builtin: pause batch file")
    ("ping" . "test network connection")
    ("popd" . "cmd.exe builtin: pop directory")
    ("prompt" . "cmd.exe builtin: set prompt")
    ("pushd" . "cmd.exe builtin: push directory")
    ("rd" . "remove directories")
    ("rem" . "cmd.exe builtin: batch comment")
    ("ren" . "rename files")
    ("rename" . "rename files")
    ("rmdir" . "remove directories")
    ("route" . "display or modify network routes")
    ("schtasks" . "schedule commands")
    ("set" . "cmd.exe builtin: set variables")
    ("setlocal" . "cmd.exe builtin: begin local environment")
    ("shift" . "cmd.exe builtin: shift arguments")
    ("shutdown" . "shutdown or restart computer")
    ("sort" . "sort text")
    ("start" . "cmd.exe builtin: start program")
    ("systeminfo" . "show system information")
    ("taskkill" . "terminate processes")
    ("tasklist" . "list processes")
    ("time" . "cmd.exe builtin: display or set time")
    ("title" . "cmd.exe builtin: set window title")
    ("tracert" . "trace network route")
    ("tree" . "display directory tree")
    ("type" . "cmd.exe builtin: print file")
    ("ver" . "cmd.exe builtin: show Windows version")
    ("verify" . "cmd.exe builtin: verify writes")
    ("vol" . "cmd.exe builtin: show volume label")
    ("where" . "locate files or commands")
    ("whoami" . "print current user")
    ("xcopy" . "copy files and trees")))

(defparameter *powershell-commands*
  '(("Add-Content" . "PowerShell cmdlet")
    ("Add-History" . "PowerShell cmdlet")
    ("Clear-Content" . "PowerShell cmdlet")
    ("Clear-Host" . "PowerShell cmdlet: clear screen")
    ("Clear-History" . "PowerShell cmdlet")
    ("Compare-Object" . "PowerShell cmdlet: compare objects")
    ("ConvertFrom-Csv" . "PowerShell cmdlet")
    ("ConvertFrom-Json" . "PowerShell cmdlet")
    ("ConvertTo-Csv" . "PowerShell cmdlet")
    ("ConvertTo-Json" . "PowerShell cmdlet")
    ("Copy-Item" . "PowerShell cmdlet: copy files")
    ("cp" . "PowerShell alias for Copy-Item")
    ("copy" . "PowerShell alias for Copy-Item")
    ("curl" . "PowerShell alias for Invoke-WebRequest")
    ("cat" . "PowerShell alias for Get-Content")
    ("cd" . "PowerShell alias for Set-Location")
    ("chdir" . "PowerShell alias for Set-Location")
    ("cls" . "PowerShell alias for Clear-Host")
    ("clear" . "PowerShell alias for Clear-Host")
    ("del" . "PowerShell alias for Remove-Item")
    ("diff" . "PowerShell alias for Compare-Object")
    ("dir" . "PowerShell alias for Get-ChildItem")
    ("echo" . "PowerShell alias for Write-Output")
    ("Export-Csv" . "PowerShell cmdlet")
    ("Export-ModuleMember" . "PowerShell cmdlet")
    ("ForEach-Object" . "PowerShell cmdlet")
    ("foreach" . "PowerShell alias for ForEach-Object")
    ("Format-Custom" . "PowerShell cmdlet")
    ("Format-List" . "PowerShell cmdlet")
    ("Format-Table" . "PowerShell cmdlet")
    ("Format-Wide" . "PowerShell cmdlet")
    ("Get-Acl" . "PowerShell cmdlet")
    ("Get-Alias" . "PowerShell cmdlet")
    ("Get-ChildItem" . "PowerShell cmdlet: list items")
    ("Get-CimInstance" . "PowerShell cmdlet")
    ("Get-Command" . "PowerShell cmdlet")
    ("Get-ComputerInfo" . "PowerShell cmdlet")
    ("Get-Content" . "PowerShell cmdlet: read file")
    ("Get-Credential" . "PowerShell cmdlet")
    ("Get-Culture" . "PowerShell cmdlet")
    ("Get-Date" . "PowerShell cmdlet")
    ("Get-ExecutionPolicy" . "PowerShell cmdlet")
    ("Get-FileHash" . "PowerShell cmdlet")
    ("Get-Help" . "PowerShell cmdlet")
    ("Get-History" . "PowerShell cmdlet")
    ("Get-Host" . "PowerShell cmdlet")
    ("Get-Item" . "PowerShell cmdlet")
    ("Get-ItemProperty" . "PowerShell cmdlet")
    ("Get-Job" . "PowerShell cmdlet")
    ("Get-Location" . "PowerShell cmdlet")
    ("Get-Member" . "PowerShell cmdlet")
    ("Get-Module" . "PowerShell cmdlet")
    ("Get-Process" . "PowerShell cmdlet")
    ("Get-PSDrive" . "PowerShell cmdlet")
    ("Get-Random" . "PowerShell cmdlet")
    ("Get-Service" . "PowerShell cmdlet")
    ("Get-Unique" . "PowerShell cmdlet")
    ("Get-Variable" . "PowerShell cmdlet")
    ("Get-WinEvent" . "PowerShell cmdlet")
    ("Get-WmiObject" . "PowerShell cmdlet")
    ("Group-Object" . "PowerShell cmdlet")
    ("gci" . "PowerShell alias for Get-ChildItem")
    ("gc" . "PowerShell alias for Get-Content")
    ("gcm" . "PowerShell alias for Get-Command")
    ("gi" . "PowerShell alias for Get-Item")
    ("gl" . "PowerShell alias for Get-Location")
    ("gm" . "PowerShell alias for Get-Member")
    ("gps" . "PowerShell alias for Get-Process")
    ("gsv" . "PowerShell alias for Get-Service")
    ("help" . "PowerShell alias for Get-Help")
    ("rm" . "PowerShell alias for Remove-Item")
    ("rmdir" . "PowerShell alias for Remove-Item")
    ("rd" . "PowerShell alias for Remove-Item")
    ("Import-Csv" . "PowerShell cmdlet")
    ("Import-Module" . "PowerShell cmdlet")
    ("Invoke-Expression" . "PowerShell cmdlet")
    ("Invoke-History" . "PowerShell cmdlet")
    ("Invoke-RestMethod" . "PowerShell cmdlet")
    ("Invoke-WebRequest" . "PowerShell cmdlet")
    ("iex" . "PowerShell alias for Invoke-Expression")
    ("irm" . "PowerShell alias for Invoke-RestMethod")
    ("iwr" . "PowerShell alias for Invoke-WebRequest")
    ("ls" . "PowerShell alias for Get-ChildItem")
    ("man" . "PowerShell alias for Get-Help")
    ("Measure-Object" . "PowerShell cmdlet")
    ("move" . "PowerShell alias for Move-Item")
    ("mv" . "PowerShell alias for Move-Item")
    ("New-Item" . "PowerShell cmdlet")
    ("New-PSDrive" . "PowerShell cmdlet")
    ("New-Service" . "PowerShell cmdlet")
    ("Out-File" . "PowerShell cmdlet")
    ("Out-Host" . "PowerShell cmdlet")
    ("Out-Null" . "PowerShell cmdlet")
    ("Out-String" . "PowerShell cmdlet")
    ("Pop-Location" . "PowerShell cmdlet")
    ("ps" . "PowerShell alias for Get-Process")
    ("Push-Location" . "PowerShell cmdlet")
    ("pwd" . "PowerShell alias for Get-Location")
    ("Read-Host" . "PowerShell cmdlet")
    ("Receive-Job" . "PowerShell cmdlet")
    ("Remove-Item" . "PowerShell cmdlet")
    ("Remove-ItemProperty" . "PowerShell cmdlet")
    ("Remove-Job" . "PowerShell cmdlet")
    ("Remove-Module" . "PowerShell cmdlet")
    ("Remove-PSDrive" . "PowerShell cmdlet")
    ("Rename-Item" . "PowerShell cmdlet")
    ("Resolve-Path" . "PowerShell cmdlet")
    ("Restart-Service" . "PowerShell cmdlet")
    ("Select-Object" . "PowerShell cmdlet")
    ("Select-String" . "PowerShell cmdlet")
    ("Set-Acl" . "PowerShell cmdlet")
    ("Set-Alias" . "PowerShell cmdlet")
    ("Set-Content" . "PowerShell cmdlet")
    ("Set-ExecutionPolicy" . "PowerShell cmdlet")
    ("Set-ItemProperty" . "PowerShell cmdlet")
    ("Set-Location" . "PowerShell cmdlet")
    ("Set-Service" . "PowerShell cmdlet")
    ("Set-Variable" . "PowerShell cmdlet")
    ("Start-Job" . "PowerShell cmdlet")
    ("Start-Process" . "PowerShell cmdlet")
    ("Start-Service" . "PowerShell cmdlet")
    ("Start-Sleep" . "PowerShell cmdlet")
    ("Stop-Job" . "PowerShell cmdlet")
    ("Stop-Process" . "PowerShell cmdlet")
    ("Stop-Service" . "PowerShell cmdlet")
    ("Sort-Object" . "PowerShell cmdlet")
    ("Split-Path" . "PowerShell cmdlet")
    ("Test-Connection" . "PowerShell cmdlet")
    ("Test-NetConnection" . "PowerShell cmdlet")
    ("Test-Path" . "PowerShell cmdlet")
    ("Where-Object" . "PowerShell cmdlet")
    ("Wait-Job" . "PowerShell cmdlet")
    ("Wait-Process" . "PowerShell cmdlet")
    ("Write-Debug" . "PowerShell cmdlet")
    ("Write-Error" . "PowerShell cmdlet")
    ("Write-Host" . "PowerShell cmdlet")
    ("Write-Information" . "PowerShell cmdlet")
    ("Write-Output" . "PowerShell cmdlet")
    ("Write-Verbose" . "PowerShell cmdlet")
    ("Write-Warning" . "PowerShell cmdlet")
    ("where" . "PowerShell alias for Where-Object")
    ("select" . "PowerShell alias for Select-Object")
    ("sort" . "PowerShell alias for Sort-Object")
    ("sls" . "PowerShell alias for Select-String")
    ("start" . "PowerShell alias for Start-Process")
    ("kill" . "PowerShell alias for Stop-Process")))

(defparameter *powershell-alias-commands*
  '("%" "?" "ac" "asnp" "CFS" "clc" "clhy" "cli" "clp" "cls" "clv"
    "cnsn" "compare" "copy" "cp" "cpi" "cpp" "curl" "cvpa" "dbp" "del"
    "diff" "dir" "dnsn" "ebp" "epal" "epcsv" "epsn" "erase" "etsn"
    "exsn" "fc" "fhx" "fl" "foreach" "ft" "fw" "gal" "gbp" "gc" "gci"
    "gcm" "gcs" "gdr" "ghy" "gi" "gjb" "gl" "gm" "gmo" "gp" "gps"
    "gpv" "group" "gsn" "gsnp" "gsv" "gu" "gv" "gwmi" "h" "history"
    "icm" "iex" "ihy" "ii" "ipal" "ipcsv" "ipmo" "ipsn" "irm" "ise"
    "iwmi" "iwr" "kill" "lp" "ls" "man" "md" "measure" "mi" "mkdir"
    "mount" "move" "mp" "mv" "nal" "ndr" "ni" "nmo" "npssc" "nsn" "nv"
    "ogv" "oh" "popd" "ps" "pushd" "pwd" "r" "rbp" "rcjb" "rcsn" "rd"
    "rdr" "ren" "ri" "rjb" "rm" "rmdir" "rmo" "rni" "rnp" "rp" "rsn"
    "rsnp" "rujb" "rv" "rvpa" "rwmi" "sajb" "sal" "saps" "sasv" "sbp"
    "sc" "select" "set" "shcm" "si" "sl" "sleep" "sls" "sort" "sp"
    "spjb" "spps" "spsv" "start" "sujb" "sv" "swmi" "tee" "trcm" "type"
    "wget" "where" "wjb" "write"))

(defun completion-shell-family ()
  (let ((transport (string-downcase
                    (trim-string (or *completion-transport* "auto")))))
    (cond
      ((string= transport "powershell") :powershell)
      ((string= transport "cmd") :cmd)
      ((string= transport "posix") :posix)
      ((windows-p) (if (powershell-program) :powershell :cmd))
      (t :posix))))

(defun shell-command-catalog ()
  (case (completion-shell-family)
    (:powershell
     (append *powershell-commands*
             (mapcar (lambda (name)
                       (cons name "PowerShell alias or shortcut"))
                     *powershell-alias-commands*)))
    (:cmd *cmd-shell-commands*)
    (otherwise *posix-shell-commands*)))

(defun shell-completion-examples ()
  (case (completion-shell-family)
    (:powershell "Get-ChildItem, Select-String, Copy-Item")
    (:cmd "dir, cd, copy, findstr")
    (otherwise "ls, cd, grep, export")))

(defun shell-command-completion-entries (prefix)
  (loop for entry in (shell-command-catalog)
        for name = (car entry)
        when (completion-prefix-match-p prefix name)
        collect entry))

(defun executable-completion-items (input name-prefix)
  (let ((seen (make-hash-table :test 'equal))
        (items '()))
    (dolist (entry (shell-command-completion-entries name-prefix))
      (let ((name (car entry)))
        (unless (gethash name seen)
          (setf (gethash name seen) t)
          (push (make-completion-item
                 :value (concat "!" name)
                 :label (concat "!" name)
                 :description (cdr entry)
                 :suffix " ")
                items))))
    (dolist (name (path-executable-names))
      (when (and (completion-prefix-match-p name-prefix name)
                 (not (gethash name seen)))
        (setf (gethash name seen) t)
        (push (make-completion-item
               :value (concat "!" name)
               :label (concat "!" name)
               :description "command"
               :suffix " ")
              items)))
    (nreverse items)))

(defun shell-completion-items (input)
  (cond
    ((= (length input) 1)
     (list (make-completion-item
            :value "!"
            :label "!command"
            :description (format nil "run in ~A — e.g. ~A"
                                 (direct-shell-name *completion-transport*)
                                 (shell-completion-examples))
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
