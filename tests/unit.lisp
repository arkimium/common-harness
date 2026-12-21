(require :asdf)

(let* ((script (or *load-truename* *load-pathname*))
       (tests-directory (uiop:pathname-directory-pathname script))
       (root (merge-pathnames "../" tests-directory)))
  (asdf:load-asd (merge-pathnames "common-harness.asd" root))
  (asdf:load-system "common-harness"))

(in-package #:common-harness)

(defvar *failures* 0)

(defun ok (condition label &optional details)
  (if condition
      (format t "ok   ~A~%" label)
      (progn
        (incf *failures*)
        (format t "FAIL ~A~@[~%~A~]~%" label details))))

(defun check-equal (expected actual label)
  (ok (equal expected actual)
      label
      (format nil "expected ~S, got ~S" expected actual)))

(defun make-test-directory ()
  (let ((directory
          (merge-pathnames
           (format nil "common-harness-unit-~D-~D/"
                   (get-universal-time) (random 1000000))
           (runtime-temporary-directory))))
    (ensure-directories-exist directory)
    (uiop:ensure-directory-pathname directory)))

(defun write-json-file (path value)
  (with-open-file (stream path
                          :direction :output
                          :if-exists :supersede
                          :external-format :utf-8)
    (write-string (encode-json value :pretty t) stream)))

(defun json-tests ()
  (format t "~%-- JSON --~%")
  (let* ((text "{\"a\":[1,2.5,true,false,null],\"b\":\"caf\\u00e9 \\ud83d\\ude00\",\"n\":{\"x\":-3}}")
         (value (parse-json text))
         (items (jget value "a")))
    (check-equal 1 (aref items 0) "parse integer")
    (check-equal 2.5d0 (aref items 1) "parse float")
    (ok (eq (aref items 2) t) "parse true")
    (ok (eq (aref items 3) :false) "parse false")
    (ok (eq (aref items 4) :null) "parse null")
    (check-equal "café 😀" (jget value "b") "decode unicode escapes")
    (check-equal -3 (jget-in value '("n" "x")) "nested object")
    (let* ((encoded (encode-json value))
           (roundtrip (parse-json encoded)))
      (check-equal "café 😀" (jget roundtrip "b") "unicode roundtrip")
      (check-equal 2.5d0 (aref (jget roundtrip "a") 1)
                   "float roundtrip")
      (ok (not (search "d0" (encode-json (jobj "x" 0.2d0))))
          "double float encodes as JSON e notation")))
  (ok (search (string #\Newline) (encode-json (jobj "a" (jarr 1 2)) :pretty t))
      "pretty encoder emits newlines")
  (ok (handler-case (progn (parse-json "{\"a\":}") nil)
        (json-error () t))
      "reject bad value")
  (ok (handler-case (progn (parse-json "01") nil)
        (json-error () t))
      "reject leading zero")
  (ok (handler-case (progn (parse-json "\"\\ud83d\"") nil)
        (json-error () t))
      "reject lone surrogate")
  (let ((parsed (parse-json "1e3")))
    (ok (and (floatp parsed) (= parsed 1000.0))
        "scientific notation parses as float")))

(defun settings-tests (root)
  (format t "~%-- Settings and identity --~%")
  (let* ((fresh-path (merge-pathnames "fresh/settings.json" root))
         (fresh (load-settings :settings-path fresh-path)))
    (ok (probe-file fresh-path) "creates a default settings file")
    (check-equal "User" (settings-identity-user fresh)
                 "default user label")
    (check-equal "Assistant" (settings-identity-assistant fresh)
                 "default assistant label")
    (check-equal "deepseek" (settings-provider-name fresh)
                 "default provider")
    (check-equal "expert" (agent-profile-name (settings-agent fresh))
                 "default agent")
    (check-equal "high" (settings-thinking fresh)
                 "default thinking")
    (check-equal 128000 (settings-context-length fresh)
                 "default context length")
    (check-equal "ask" (settings-permissions fresh)
                 "default permissions")
    (check-equal "nascence" (settings-theme fresh) "default theme")
    (check-equal "USD" (settings-currency fresh) "default currency")
    (check-equal "theme" (settings-dialog-style fresh) "default dialog style")
    (check-equal t (settings-auto-compaction fresh) "default auto compaction")
    (check-equal "auto" (settings-compression fresh) "default compression mode")
    (check-equal 70 (settings-compression-threshold fresh)
                 "default compression threshold 70%")
    (check-equal 2 (settings-compression-keep-turns fresh)
                 "default compression keep turns")
    (check-equal 1024 (settings-compression-max-tokens fresh)
                 "default compression max tokens")
    (check-equal t (settings-notices fresh) "default notices")
    (check-equal t (settings-warnings fresh) "default warnings")
    (ok (null (settings-hide-thinking fresh)) "default thinking visible")
    (check-equal 120 (settings-http-idle-timeout fresh) "default HTTP idle timeout")
    (ok (null (settings-session-sharing fresh)) "default session sharing off")
    (check-equal "auto" (settings-transport fresh) "default transport")
    (check-equal "interrupt" (settings-steering-mode fresh) "default steering mode")
    (check-equal "auto" (settings-follow-up-mode fresh) "default follow-up mode")
    (check-equal t (settings-terminal-progress fresh) "default terminal progress")
    (check-equal t (settings-prompt-history fresh) "default prompt history")
    (ok (null (settings-fast-mode fresh)) "default fast mode off")
    (ok (null (settings-ultrafast-mode fresh)) "default ultrafast mode off"))
  (let* ((skills-directory (merge-pathnames "skills/" root))
         (settings-path (merge-pathnames "settings.json" root))
         (raw (jobj
               "provider" "openai"
               "identity" (jobj "user" "Test User"
                                "assistant" "Test Agent")
               "skills_dirs" (jarr (uiop:native-namestring skills-directory))
               "tools" (jobj "max_output_chars" 1200
                             "timeout_seconds" 5)
               "providers"
               (jobj
                "openai" (jobj "base_url" "http://127.0.0.1:1/v1"
                               "api_key_env" "UNIT_KEY"
                               "model" "unit-model")
                "local" (jobj "api" "openai"
                              "base_url" "http://127.0.0.1:1234/v1"
                              "api_key_envs" (jarr "LOCAL_KEY")
                              "model" "local-model"
                              "api_key_required" :false)))))
    (write-json-file settings-path raw)
    (let ((settings (load-settings :settings-path settings-path)))
      (check-equal "Test User" (settings-identity-user settings)
                   "custom user identity loads")
      (check-equal "Test Agent" (settings-identity-assistant settings)
                   "custom assistant identity loads")
      (check-equal "unit-model" (settings-model settings)
                   "provider model override wins over top-level model")
      (check-equal 1200 (settings-max-output-chars settings)
                   "numeric tool setting")
      (let ((local (lookup-provider (settings-providers settings) "local")))
        (ok local "custom provider registered")
        (check-equal "local-model" (provider-default-model local)
                     "custom provider model")
        (ok (not (provider-api-key-required local))
            "custom provider can disable API key"))
      (multiple-value-bind (user assistant)
          (update-identity settings "Ada Lovelace" "HAL 9000")
        (check-equal "Ada Lovelace" user "updated user label")
        (check-equal "HAL 9000" assistant "updated assistant label"))
      (let* ((saved (parse-json (uiop:read-file-string settings-path)))
             (identity (jget saved "identity")))
        (check-equal "Ada Lovelace" (jget identity "user")
                     "identity persisted to disk")
        (check-equal "HAL 9000" (jget identity "assistant")
                     "assistant identity persisted")
        #+(and sbcl (not win32))
        (check-equal #o600
                     (logand #o777
                             (sb-posix:stat-mode
                              (sb-posix:stat
                               (uiop:native-namestring settings-path))))
                     "settings file is private"))
      (select-settings-provider settings "local")
      (check-equal "local" (settings-provider-name settings)
                   "provider switch")
      (check-equal "local-model" (settings-model settings)
                   "provider switch resets model")
      (select-settings-model settings "override-model")
      (check-equal "override-model" (settings-model settings)
                   "manual model override")
      (ok (search "Ada Lovelace" (settings-description settings))
          "settings summary includes identity")
      (ok (search "Model: " (settings-description settings))
          "settings summary includes model line")))
  (check-equal "hello"
               (sanitize-label
                (format nil "  ~C[31mhello~C[0m  " #\Escape #\Escape))
               "labels strip ANSI")
  (check-equal "A B" (sanitize-label (format nil " A~CB " #\Newline))
               "labels are single line")
  (ok (handler-case (progn (sanitize-label "   ") nil)
        (common-harness-error () t))
      "empty label rejected"))

(defun skill-tests (root)
  (format t "~%-- Skills --~%")
  (let* ((skills-directory (merge-pathnames "skills/" root))
         (duplicate-directory (merge-pathnames "skills2/" root))
         (good (merge-pathnames "good/SKILL.md" skills-directory))
         (inferred (merge-pathnames "inferred/SKILL.md" skills-directory))
         (duplicate (merge-pathnames "good/SKILL.md" duplicate-directory)))
    (write-text-file
     good
     (format nil "---~%name: good-skill~%description: A good skill.~%---~%# Steps~%~%SECRET_SKILL_TOKEN~%"))
    (write-text-file
     inferred
     (format nil "# Inferred~%~%Description from the body.~%"))
    (write-text-file
     duplicate
     (format nil "---~%name: good-skill~%description: Duplicate.~%---~%duplicate~%"))
    (multiple-value-bind (skills warnings)
        (load-skills (list skills-directory duplicate-directory))
      (check-equal 3 (length skills) "loads built-in skill0 plus each unique skill")
      (let ((builtin (find-skill skills "skill0")))
        (ok builtin "built-in skill0 is loaded")
        (check-equal +skill0-body+ (skill-body builtin)
                     "built-in skill0 body matches default greeting")
        (ok (search "Only when the user explicitly asks who you are" +skill0-body+)
            "skill0 only introduces itself when asked who it is")
        (ok (not (search "On the first turn" +skill0-body+))
            "skill0 no longer introduces itself on the first turn")
        (ok (search "I am Common Harness, an automated AI programming harness built with Common Lisp. How can I help you?"
                    +skill0-body+)
            "skill0 preserves the exact introduction sentence")
        (ok (search "Path: (built-in)" (skill-tool-result builtin))
            "built-in skill marker"))
      (let ((skill (find-skill skills "good-skill")))
        (ok skill "finds skill by name")
        (check-equal "A good skill." (skill-description skill)
                     "frontmatter description")
        (check-equal "# Steps

SECRET_SKILL_TOKEN
" (skill-body skill)
                     "frontmatter stripped from body"))
      (let ((skill (find-skill skills "inferred")))
        (ok skill "infers skill name from directory")
        (check-equal "Description from the body." (skill-description skill)
                     "infers description from body"))
      (ok (find-if (lambda (warning)
                     (search "duplicate" warning :test #'char-equal))
                   warnings)
          "reports duplicate skill")
      (ok (search "good-skill: A good skill." (skill-index-text skills))
          "skill index rendered"))
    (multiple-value-bind (same-skills same-warnings)
        (load-skills (list skills-directory skills-directory))
      (check-equal 3 (length same-skills)
                   "same directory listed twice loads each skill once")
      (ok (null same-warnings)
          "same path listed twice produces no duplicate warning"))
    (let ((many-directory (merge-pathnames "many-skills/" root)))
      (dotimes (index 40)
        (let* ((directory
                 (merge-pathnames (format nil "many-~2,'0D/" index)
                                  many-directory)))
          (write-text-file
           (merge-pathnames "SKILL.md" directory)
           (format nil "# Many ~D~%~%Description ~D.~%" index index))))
      (multiple-value-bind (many-skills many-warnings)
          (load-skills (list many-directory))
        (check-equal 41 (length many-skills)
                     "loads all forty skills with no cap")
        (ok (null many-warnings) "many skills load without warnings")
        (ok (find-skill many-skills "many-39") "last skill in large set loaded")
        (ok (search "many-39:" (skill-index-text many-skills))
            "large skill index includes every skill")))))

(defun run-tool (name arguments context)
  (let ((tool (find-tool name)))
    (unless tool
      (error "Missing tool ~A" name))
    (execute-tool tool
                  (if (stringp arguments) arguments (encode-json arguments))
                  context)))

(defun tool-tests (root settings skills)
  (format t "~%-- Tools --~%")
  (let* ((context (make-tool-context :settings settings :skills skills))
         (text-file (merge-pathnames "a b.txt" root))
         (text-path (uiop:native-namestring text-file))
         (duplicate-file (merge-pathnames "duplicate.txt" root))
         (duplicate-path (uiop:native-namestring duplicate-file)))
    (multiple-value-bind (message success)
        (run-tool "write_file"
                  (jobj "path" text-path
                        "content" (format nil "hello~%needle~%"))
                  context)
      (ok success (format nil "write_file succeeds: ~A" message)))
    (check-equal (format nil "hello~%needle~%")
                 (uiop:read-file-string text-file)
                 "write_file content")
    (multiple-value-bind (message success)
        (run-tool "read_file" (jobj "path" text-path) context)
      (ok success "read_file succeeds")
      (ok (search "needle" message) "read_file returns content")
      (ok (search "lines 1-3 of 3" message) "read_file header"))
    (let ((empty-file (merge-pathnames "empty.txt" root)))
      (write-text-file empty-file "")
      (multiple-value-bind (empty-message empty-success)
          (run-tool "read_file"
                    (jobj "path" (uiop:native-namestring empty-file))
                    context)
        (ok empty-success "read_file handles empty file")
        (ok (search "is empty" empty-message) "empty file message")))
    (multiple-value-bind (message success)
        (run-tool "edit_file"
                  (jobj "path" text-path
                        "old_string" "needle"
                        "new_string" "changed")
                  context)
      (ok success (format nil "edit_file succeeds: ~A" message)))
    (ok (search "changed" (uiop:read-file-string text-file))
        "edit_file changed the file")
    (write-text-file duplicate-file "x x")
    (multiple-value-bind (message success)
        (run-tool "edit_file"
                  (jobj "path" duplicate-path
                        "old_string" "x"
                        "new_string" "y")
                  context)
      (ok (not success) "ambiguous edit rejected")
      (ok (search "occurs 2 times" message) "ambiguous edit explains count"))
    (multiple-value-bind (message success)
        (run-tool "edit_file"
                  (jobj "path" duplicate-path
                        "old_string" "x"
                        "new_string" "y"
                        "replace_all" t)
                  context)
      (ok success (format nil "replace_all succeeds: ~A" message)))
    (check-equal "y y" (uiop:read-file-string duplicate-file)
                 "replace_all changed every occurrence")
    (multiple-value-bind (message success)
        (run-tool "glob"
                  (jobj "pattern" "**/*.txt"
                        "path" (uiop:native-namestring root))
                  context)
      (ok success "glob succeeds")
      (ok (search "a b.txt" message) "glob matches file with space"))
    (multiple-value-bind (message success)
        (run-tool "grep"
                  (jobj "pattern" "changed"
                        "path" (uiop:native-namestring root))
                  context)
      (ok success "grep succeeds")
      (ok (search "a b.txt" message) "grep finds file")
      (ok (search "changed" message) "grep includes matching line"))
    (multiple-value-bind (message success)
        (run-tool "bash"
                  (jobj "command" (if (windows-p) "echo shell-ok" "printf shell-ok"))
                  context)
      (ok success (format nil "bash succeeds: ~A" message))
      (ok (search "shell-ok" message) "bash captures stdout"))
    (multiple-value-bind (message success)
        (run-tool "bash" (jobj "command" "exit 3") context)
      (ok (not success) "nonzero bash exit reported as failure")
      (ok (search "exit_code: 3" message) "bash reports exit code"))
    (let ((slow-command (if (windows-p)
                            "ping -n 3 127.0.0.1 >NUL"
                            "sleep 2")))
      (multiple-value-bind (message success)
          (run-tool "bash"
                    (jobj "command" slow-command "timeout_seconds" 1)
                    context)
        (ok (not success) "bash timeout fails")
        (ok (search "timed out" message) "bash timeout reported"))
      (let ((*use-external-timeout* nil))
        (multiple-value-bind (message success)
            (run-tool "bash"
                      (jobj "command" slow-command "timeout_seconds" 1)
                      context)
          (ok (not success) "portable watchdog timeout fails")
          (ok (search "timed out" message) "portable watchdog timeout reported"))))
    (multiple-value-bind (message success)
        (run-tool "skill" (jobj "name" "good-skill") context)
      (ok success "skill tool succeeds")
      (ok (search "SECRET_SKILL_TOKEN" message) "skill tool returns body"))
    (multiple-value-bind (message success warning)
        (run-tool "bash"
                  (jobj "command"
                       (if (windows-p)
                            "1..2000 | ForEach-Object { 'x' }"
                            "i=0; while [ $i -lt 2000 ]; do printf x; i=$((i+1)); done"))
                  context)
      (ok success "large output command succeeds")
      (ok (not (search "truncated" message))
          "harness truncation warning stays out of model context")
      (ok warning "harness truncation warning available to UI")
      (ok (< (length message) 1400) "truncation respects configured limit"))
    (let* ((plan-ui (make-ui settings :stream (make-string-output-stream)))
           (plan-context (make-tool-context :settings settings
                                            :skills skills
                                            :ui plan-ui))
           (plan-path (merge-pathnames "unit-plan.md" root)))
      (multiple-value-bind (message success)
          (run-tool "update_plan"
                    (jobj "plan" "# Unit Plan\n\nDo the work."
                          "path" (uiop:native-namestring plan-path)
                          "todos"
                          (jarr (jobj "content" "done example"
                                      "status" "completed")
                                (jobj "content" "active example"
                                      "status" "in_progress")
                                (jobj "content" "pending example"
                                      "status" "pending")))
                    plan-context)
        (ok success "update_plan succeeds")
        (ok (search "1 completed" message) "plan summary counts completed")
        (check-equal 3 (length (ui-plan-todos plan-ui))
                     "update_plan populates UI TODO list")
        (let ((content (uiop:read-file-string plan-path)))
          (ok (search "# Unit Plan" content) "plan markdown preserved")
          (ok (search "- [x] ~done example~" content)
              "completed plan item wrapped with tildes")
          (ok (search "- [~] active example" content)
              "in-progress plan item marked")
          (ok (search "- [ ] pending example" content)
              "pending plan item marked")))
      (multiple-value-bind (parsed-message parsed-success)
          (run-tool "update_plan"
                    (jobj "plan" (concat "- [ ] parsed pending"
                                         (string #\Newline)
                                         "- [x] ~parsed done~")
                          "path" (uiop:native-namestring
                                  (merge-pathnames "parsed-plan.md" root)))
                    plan-context)
        (declare (ignore parsed-message))
        (ok parsed-success "update_plan accepts markdown checklist")
        (check-equal 2 (length (ui-plan-todos plan-ui))
                     "markdown checklist populates TODOs")))
    #+win32
    (when (powershell-program)
      (let* ((ps-directory (merge-pathnames "ps-alias-dir/" root))
             (ps-name (string-right-trim
                       (list #\\ #\/)
                       (uiop:native-namestring ps-directory))))
        (ignore-errors
          (uiop:delete-directory-tree ps-directory
                                      :validate t :if-does-not-exist :ignore))
        (multiple-value-bind (message success)
            (run-tool "bash"
                      (jobj "command" (format nil "mkdir '~A'" ps-name))
                      context)
          (ok success (format nil "PowerShell mkdir alias executes: ~A" message))
          (ok (uiop:directory-exists-p ps-directory)
              "PowerShell alias created directory"))))
    (multiple-value-bind (message success)
        (run-tool "bash" (jobj "command" "!mkdir workspace") context)
      (ok (not success) "bash tool rejects leading bang command")
      (ok (search "Syntax error" message)
          "bash tool reports bang command syntax error"))))

(defun commands-tests (root)
  (format t "~%-- Slash command completion --~%")
  (let ((matches (slash-command-completions "/se")))
    (ok (find "settings" matches :key #'slash-command-name :test #'string=)
        "completion matches /settings")
    (ok (find "session" matches :key #'slash-command-name :test #'string=)
        "completion matches /session")
    (ok (not (find "help" matches :key #'slash-command-name :test #'string=))
        "completion excludes non-matching commands"))
  (ok (null (slash-command-completions "//literal"))
      "literal double-slash does not complete")
  (ok (null (slash-command-completions "/settings set"))
      "commands with arguments do not complete")
  (check-equal "/se"
               (longest-common-prefix '("/settings" "/sessions"))
               "longest common prefix")
  (check-equal '("abc" "def")
               (wrap-ansi-line "abcdef" 3)
               "ANSI-aware line wrapping")
  (let ((items (completion-items-for-input "/se")))
    (ok (find "/settings" items
              :key #'completion-item-value :test #'string=)
        "slash completion items carry values")
    (ok (equal " " (completion-item-suffix
                    (find "/settings" items
                          :key #'completion-item-value :test #'string=)))
        "slash completion adds trailing space"))
  (let ((items (completion-items-for-input "/thinking")))
    (check-equal '("/thinking low" "/thinking high" "/thinking max")
                 (mapcar #'completion-item-value items)
                 "/thinking shows parameter options"))
  (let ((items (completion-items-for-input "/thinking l")))
    (check-equal '("/thinking low")
                 (mapcar #'completion-item-value items)
                 "argument option filtering"))
  (let ((items (completion-items-for-input "/switch")))
    (ok (find "/switch expert" items :key #'completion-item-value :test #'string=)
        "switch completion lists expert")
    (ok (find "/switch planner" items :key #'completion-item-value :test #'string=)
        "switch completion lists planner"))
  (let ((items (completion-items-for-input "/login")))
    (ok (find "/login openai" items :key #'completion-item-value :test #'string=)
        "login completion lists providers")
    (ok (find "/login kimi-cn" items :key #'completion-item-value :test #'string=)
        "login completion includes kimi-cn"))
  (let ((items (completion-items-for-input "/settings set theme ")))
    (ok (find "/settings set theme tokyo-night" items
              :key #'completion-item-value :test #'string=)
        "theme completion includes tokyo-night")
    (ok (find "/settings set theme rhodes-island" items
              :key #'completion-item-value :test #'string=)
        "theme completion includes rhodes-island"))
  (dolist (alias '(("Tokyo Night" . "tokyo-night")
                   ("The Foundation" . "the-foundation")
                   ("Night Owl" . "night-owl")
                   ("Rhodes Island" . "rhodes-island")
                   ("Endfield" . "endfield")
                   ("Dracula" . "dracula")
                   ("GitHub" . "github")
                   ("gruvbox" . "gruvbox")
                   ("Iceberg" . "iceberg")
                   ("Moonfly" . "moonfly")
                   ("Nightly" . "nightly")
                   ("Afterglow" . "afterglow")))
    (check-equal (cdr alias) (normalize-theme (car alias))
                 (format nil "theme alias ~A" (car alias))))
  (let ((items (completion-items-for-input "/logout")))
    (ok (find "/logout deepseek" items :key #'completion-item-value :test #'string=)
        "logout completion lists providers"))
  (let ((items (completion-items-for-input "/permissions")))
    (check-equal '("/permissions allow" "/permissions ask" "/permissions readonly")
                 (mapcar #'completion-item-value items)
                 "permissions options completion"))
  (let ((items (completion-items-for-input "/update")))
    (ok (find "/update force" items :key #'completion-item-value :test #'string=)
        "update completion includes force"))
  (let ((items (completion-items-for-input "/settings")))
    (check-equal '("/settings show" "/settings set")
                 (mapcar #'completion-item-value items)
                 "settings subcommands completion"))
  (check-equal "@TEXT"
               (completion-item-label (first (completion-items-for-input "@")))
               "bare @ shows completion hint")
  (ok (find "copyright" *slash-commands* :key #'slash-command-name :test #'string=)
      "copyright command registered")
  (ok (find "update" *slash-commands* :key #'slash-command-name :test #'string=)
      "update command registered")
  (ok (find "restart" *slash-commands* :key #'slash-command-name :test #'string=)
      "restart command registered")
  (ok (find "capabilities" *slash-commands* :key #'slash-command-name :test #'string=)
      "capabilities command registered")
  (ok (find "clean" *slash-commands* :key #'slash-command-name :test #'string=)
      "clean command registered")
  (ok (find "clear" *slash-commands* :key #'slash-command-name :test #'string=)
      "clear command registered")
  (let ((*path-executables-cache* '("echo" "env" "git" "grep"))
        (*completion-transport* "posix"))
    (let ((items (completion-items-for-input "!gi")))
      (check-equal "!git"
                   (completion-item-value (first items))
                   "shell completion matches executable")
      (check-equal " " (completion-item-suffix (first items))
                   "executable completion adds trailing space"))
    (let ((items (completion-items-for-input "!")))
      (check-equal "!command" (completion-item-label (first items))
                   "bare ! shows shell hint")))
  (let ((*path-executables-cache* '())
        (*completion-transport* "posix"))
    (let ((items (completion-items-for-input "!export")))
      (ok (find "!export" items :key #'completion-item-value :test #'string=)
          "posix shell completion lists export"))
    (ok (search "POSIX shell"
                (completion-item-description
                 (first (completion-items-for-input "!"))))
        "posix shell hint identifies shell"))
  (let ((*path-executables-cache* '())
        (*completion-transport* "powershell"))
    (let ((items (completion-items-for-input "!Get-Ch")))
      (ok (find "!Get-ChildItem" items :key #'completion-item-value :test #'string=)
          "PowerShell completion lists Get-ChildItem")
      (ok (find "PowerShell cmdlet" items :key #'completion-item-description
                :test (lambda (needle value) (and (stringp value)
                                                  (not (null (search needle value))))))
          "PowerShell completion includes cmdlet help"))
    (ok (search "PowerShell"
                (completion-item-description
                 (first (completion-items-for-input "!"))))
        "PowerShell hint identifies shell"))
  (let ((*path-executables-cache* '())
        (*completion-transport* "cmd"))
    (let ((items (completion-items-for-input "!dir")))
      (ok (find "!dir" items :key #'completion-item-value :test #'string=)
          "cmd.exe completion lists dir")
      (ok (find "!copy" (completion-items-for-input "!copy")
                :key #'completion-item-value :test #'string=)
          "cmd.exe completion lists copy"))
    (ok (search "cmd.exe"
                (completion-item-description
                 (first (completion-items-for-input "!"))))
        "cmd.exe hint identifies shell"))
  (let* ((target (merge-pathnames "completion-target.txt" root))
         (directory (merge-pathnames "completion-dir/" root)))
    (write-text-file target "x")
    (ensure-directories-exist directory)
    (let* ((token (concat (uiop:native-namestring root) "completion-tar"))
           (items (completion-items-for-input (concat "!cat " token))))
      (ok (find (concat "!cat " (uiop:native-namestring target)) items
                :key #'completion-item-value :test #'string=)
          "shell completion matches file path")))
  (let ((lines (ui-completion-display-lines
                (let ((ui (make-ui (load-settings
                                    :settings-path
                                    (merge-pathnames "settings.json" root)))))
                  (setf (ui-completion-enabled-p ui) t
                        (ui-input-active-p ui) t
                        (ui-completion-matches ui) (completion-items-for-input "/se"))
                  ui)
                80 5)))
    (ok (find-if (lambda (line) (search "/settings" line)) lines)
        "completion panel lists /settings")))

(defun provider-pricing-tests (root)
  (format t "~%-- Provider models, pricing, and usage --~%")
  (let* ((path (merge-pathnames "pricing-settings.json" root))
         (raw (jobj
               "provider" "mocked"
               "providers"
               (jobj "mocked"
                     (jobj "api" "openai"
                           "base_url" "http://127.0.0.1:9/v1"
                           "model" "mocked-model"
                           "api_key_required" :false
                           "pricing" (jobj "input" 2.0 "output" 4.0)
                           "model_pricing"
                           (jobj "special-model"
                                 (jobj "input" 10.0 "output" 20.0)))))))
    (write-json-file path raw)
    (let* ((settings (load-settings :settings-path path))
           (provider (lookup-provider (settings-providers settings) "mocked")))
      (ok (provider-authorized-p provider)
          "keyless provider is authorized")
      (let ((rates (provider-cost-rates provider "mocked-model")))
        (check-equal 2.0d0 (car rates) "provider input pricing")
        (check-equal 4.0d0 (cdr rates) "provider output pricing"))
      (let ((rates (provider-cost-rates provider "special-model")))
        (check-equal 10.0d0 (car rates) "model-specific input pricing")
        (check-equal 20.0d0 (cdr rates) "model-specific output pricing"))
      (let ((usage (parse-json "{\"prompt_tokens\":1000000,\"completion_tokens\":500000}")))
        (check-equal 4.0d0 (usage-cost provider "mocked-model" usage)
                     "usage cost calculation")
        (check-equal 1000000 (usage-input-tokens usage)
                     "usage input tokens")
        (check-equal 500000 (usage-output-tokens usage)
                     "usage output tokens"))
      (check-equal "http://127.0.0.1:9/v1/models"
                   (models-url provider) "OpenAI models URL")
      (let ((anthropic (lookup-provider (settings-providers settings) "claude")))
        (check-equal "https://api.anthropic.com/v1/models"
                     (models-url anthropic) "Anthropic models URL"))
      (let ((merged (merge-usage (parse-json "{\"input_tokens\":10,\"output_tokens\":0}")
                                 (parse-json "{\"output_tokens\":5}"))))
        (check-equal 10 (usage-input-tokens merged)
                     "merged Anthropic input tokens")
        (check-equal 5 (usage-output-tokens merged)
                     "merged Anthropic output tokens"))
      (setf (provider-models provider) '("first-model" "special-model" "third-model"))
      (check-equal "special-model"
                   (select-provider-model-by-index settings provider 2)
                   "model selection by index")
      (check-equal "special-model" (settings-model settings)
                   "selected model persisted in settings")
      (ok (null (parse-model-index "0" 3)) "zero model index rejected")
      (ok (null (parse-model-index "4" 3)) "out-of-range model index rejected")
      (ok (parse-model-index "2" 3) "valid model index accepted"))
    (let* ((settings (load-settings :settings-path path))
           (ui (make-ui settings)))
      (setf (ui-context-used ui) 1234
            (ui-session-cost ui) 0.0123d0)
      (let ((line (ui-status-line ui)))
        (ok (search "mocked/special-model • high • standard" line)
            "status line provider/model/thinking/speed")
        (ok (search "1.2K/128K $0.012300" line)
            "status line compact context and cost"))
      (check-equal "1.5K" (format-compact-tokens 1500) "compact 1.5K")
      (check-equal "128K" (format-compact-tokens 128000) "compact 128K")
      (check-equal "$0.005523" (format-cost-value 0.005523d0) "cost format")
      (check-equal "¥0.005523"
                   (format-cost-value 0.005523d0 :currency "CNY")
                   "CNY cost format")
      (check-equal "€0.005523"
                   (format-cost-value 0.005523d0 :currency "EUR")
                   "EUR cost format")
      (check-equal "£0.005523"
                   (format-cost-value 0.005523d0 :currency "GBP")
                   "GBP cost format")
      (check-equal "$1.000000" (format-usd-cost 1.0d0 "USD")
                   "USD conversion")
      (check-equal "¥7.250000" (format-usd-cost 1.0d0 "CNY")
                   "CNY conversion")
      (check-equal "€0.920000" (format-usd-cost 1.0d0 "EUR")
                   "EUR conversion")
      (check-equal "£0.790000" (format-usd-cost 1.0d0 "GBP")
                   "GBP conversion")
      (setf (settings-currency settings) "CNY")
      (ok (search "¥0.089175" (ui-status-line ui))
          "status line shows cost in selected currency")
      (setf (settings-currency settings) "USD")
      (let ((ui2 (make-ui (load-settings
                           :settings-path
                           (merge-pathnames "settings.json" root)))))
        (setf (ui-settings ui2) settings)
        (setf (settings-theme settings) "ocean")
        (check-equal "1;34" (ui-theme-style ui2 :accent) "ocean theme accent")
        (setf (settings-theme settings) "mono")
        (check-equal "" (ui-theme-style ui2 :accent) "mono theme has no color")))
  (let* ((settings (load-settings :settings-path path))
         (ui (make-ui settings :stream (make-string-output-stream)))
         (runtime (make-runtime :settings settings
                                :ui ui
                                :cli (make-cli :skills-dirs '())
                                :system ""
                                :messages nil)))
    (reset-runtime-usage runtime)
    (refresh-ui-status runtime)
    (multiple-value-bind (left right) (ui-status-parts ui)
      (declare (ignore left))
      (ok (string-empty-p right)
          "keyless provider hides usage before login"))
    (setf (runtime-logged-in-provider runtime) "mocked")
    (reset-runtime-usage runtime)
    (refresh-ui-status runtime)
    (multiple-value-bind (left right) (ui-status-parts ui)
      (declare (ignore left))
      (ok (search "0/128K $0.000000" right)
          "login initializes usage counters to zero")))))

(defun platform-tests ()
  (format t "~%-- Platform helpers --~%")
  (ok (stringp (operating-system-name)) "operating system detected")
  (ok (uiop:directory-exists-p (runtime-temporary-directory))
      "runtime temporary directory resolves to an existing directory")
  #+win32
  (flet ((normalize (text) (substitute #\/ #\\ text)))
    (check-equal (concat (normalize
                          (uiop:native-namestring
                           (runtime-user-home-directory)))
                         "AppData/Local/Temp/")
                 (normalize
                  (uiop:native-namestring (runtime-temporary-directory)))
                 "Windows default temp directory is under home AppData"))
  (let ((body-path nil))
    (with-request-body-file (:pathname path
                             :stream stream
                             :prefix "common-harness-unit-body-"
                             :type "json")
      (setf body-path path)
      (write-string "{\"ok\":true}" stream)
      (finish-output stream)
      (close stream)
      (ok (probe-file path)
          "request body temp file is created")
      (check-equal "{\"ok\":true}" (uiop:read-file-string path)
                   "request body temp file contains payload"))
    (ok (not (probe-file body-path))
        "request body temp file is removed"))
  (check-equal "windows" (normalize-operating-system-name :win)
               "win OS alias normalizes to windows")
  (check-equal "windows" (normalize-operating-system-name :win32)
               "win32 OS alias normalizes to windows")
   (check-equal "macos" (normalize-operating-system-name :darwin)
                "darwin OS alias normalizes to macos")
   (check-equal "macos" (normalize-operating-system-name :macosx)
                "uiop macosx normalizes to macos")
   (check-equal "linux" (normalize-operating-system-name :linux)
                "linux OS name unchanged")
   (ok (stringp (architecture-name)) "architecture detected")
   (ok (not (string= (architecture-name) "unknown"))
       "architecture detected from SBCL features")
   (ok (search "-" (platform-tag)) "platform tag has OS-arch form")
  (ok (null (find-executable "common-harness-missing-exe-xyz"))
      "missing executable resolves to nil")
  (let ((argv (shell-command-arguments "echo hello")))
    (ok (and (consp argv) (stringp (first argv)))
        "shell command arguments built")
    (ok (search "echo hello" (car (last argv))) "shell command preserved"))
  (let ((argv (direct-shell-command-arguments "echo hello")))
    (ok (and (consp argv) (stringp (first argv)))
        "direct shell command arguments built")
    (ok (search "echo hello" (car (last argv)))
        "direct shell command preserved"))
  (ok (stringp (direct-shell-name)) "direct shell name detected")
   (let ((argv (shell-command-arguments "echo hello" :transport "posix")))
    (ok (or (string= (car (last argv)) "echo hello")
            (string= (first argv) "/bin/sh"))
        "posix transport argv"))
  (ok (handler-case
          (progn (shell-command-arguments "!mkdir workspace") nil)
        (tool-error (condition)
          (search "Syntax error" (common-harness-error-message condition))))
      "shell commands starting with ! report a syntax error")
  (ok (string= "PowerShell" (direct-shell-name "powershell"))
      "powershell transport label")
  #+win32
  (when (powershell-program)
    (let* ((argv (shell-command-arguments "mkdir workspace"))
           (program (string-downcase (first argv))))
      (ok (or (search "powershell" program)
              (search "pwsh" program))
          "Windows auto transport always uses PowerShell")
      (ok (search "mkdir workspace" (car (last argv)))
          "PowerShell alias command preserved")))
  (let ((*completion-transport* "powershell"))
    (ok (find "mkdir" (shell-command-catalog) :key #'car :test #'string=)
        "PowerShell alias catalog includes mkdir")
    (ok (find "gci" (shell-command-catalog) :key #'car :test #'string=)
        "PowerShell alias catalog includes gci")
    (ok (find "sls" (shell-command-catalog) :key #'car :test #'string=)
        "PowerShell alias catalog includes sls"))
  (ok (search "common-harness" (namestring (default-settings-path)))
      "default settings path uses common-harness directory"))

(defun shell-safety-tests ()
  (format t "~%-- Shell command safety --~%")
  (dolist (command '("ls -la" "pwd" "cat README.md" "git status"
                     "git diff --stat" "ls | grep lisp" "Get-ChildItem"
                     "Get-Content README.md" "Select-String foo *.lisp"
                     "sed -n 1p file.txt"))
    (ok (shell-command-safe-p command)
        (format nil "safe command: ~A" command)))
  (dolist (command '("rm -rf build" "git push origin main" "sudo ls"
                     "echo $(rm x)" "cat a > b" "find . -delete"
                     "sed -i s/a/b/ file.txt" "Remove-Item x"
                     "Invoke-WebRequest https://example.com"
                     "New-Item -ItemType File x"))
    (ok (not (shell-command-safe-p command))
        (format nil "sensitive command: ~A" command)))
  (ok (shell-command-safe-p "echo \"a > b\"")
      "quoted redirection character is treated as data")
  (ok (powershell-syntax-command-p "Get-ChildItem -Force")
      "PowerShell cmdlet syntax detected")
  (ok (not (powershell-syntax-command-p "ls -la"))
      "POSIX command not detected as PowerShell"))

(defun provider-catalog-tests ()
  (format t "~%-- Provider catalog --~%")
  (let ((providers (build-providers (make-hash-table :test 'equal))))
    (dolist (name '("ollama" "lm-studio" "kimi-cn" "minimax" "qwen" "zai"
                    "xai" "nvidia" "openrouter" "vercel" "google" "opencode"))
      (ok (lookup-provider providers name)
          (format nil "provider ~A registered" name)))
    (check-equal "https://api.moonshot.cn/v1"
                 (provider-base-url (lookup-provider providers "kimi-cn"))
                 "kimi-cn endpoint")
    (check-equal "https://api.z.ai/api/paas/v4"
                 (provider-base-url (lookup-provider providers "zai"))
                 "zai endpoint")
    (check-equal "https://api.x.ai/v1"
                 (provider-base-url (lookup-provider providers "xai"))
                 "xai endpoint")
    (check-equal "https://integrate.api.nvidia.com/v1"
                 (provider-base-url (lookup-provider providers "nvidia"))
                 "nvidia endpoint")
    (check-equal "https://openrouter.ai/api/v1"
                 (provider-base-url (lookup-provider providers "openrouter"))
                 "openrouter endpoint")
    (check-equal "https://opencode.ai/inference/openai/v1"
                 (provider-base-url (lookup-provider providers "opencode"))
                 "opencode endpoint")
    (check-equal "http://127.0.0.1:11434/v1"
                 (provider-base-url (lookup-provider providers "ollama"))
                 "ollama endpoint")
    (check-equal "http://127.0.0.1:1234/v1"
                 (provider-base-url (lookup-provider providers "lm-studio"))
                 "lm-studio endpoint")
    (ok (not (provider-api-key-required (lookup-provider providers "ollama")))
        "ollama needs no API key")
    (ok (not (provider-api-key-required (lookup-provider providers "lm-studio")))
        "lm-studio needs no API key")
    (ok (eq (lookup-provider providers "z.ai")
            (lookup-provider providers "zai"))
        "z.ai alias resolves")
    (ok (eq (lookup-provider providers "lmstudio")
            (lookup-provider providers "lm-studio"))
        "lmstudio alias resolves")))

(defun agent-tests ()
  (format t "~%-- Agents --~%")
  (let ((agents (build-agent-catalog (make-hash-table :test 'equal))))
    (dolist (name '("expert" "planner" "general" "explorer" "toolmaker" "teacher"))
      (ok (lookup-agent agents name)
          (format nil "agent ~A registered" name)))
    (ok (agent-allows-tool-p (lookup-agent agents "expert") "write_file")
        "expert can write")
    (ok (not (agent-allows-tool-p (lookup-agent agents "planner") "write_file"))
        "planner cannot write")
    (ok (agent-allows-tool-p (lookup-agent agents "explorer") "read_file")
        "explorer can read"))
  (let* ((raw (jobj "agents"
                    (jobj "reviewer"
                          (jobj "description" "Reviews code."
                                "prompt" "Review only."
                                "tools" (jarr "read_file" "grep")))))
         (agents (build-agent-catalog raw))
         (custom (lookup-agent agents "reviewer")))
    (ok custom "custom agent registered")
    (check-equal "Reviews code." (agent-profile-description custom)
                 "custom agent description")
    (check-equal "Review only." (agent-profile-prompt custom)
                 "custom agent prompt")
    (ok (and (agent-allows-tool-p custom "read_file")
             (not (agent-allows-tool-p custom "bash")))
        "custom agent tool allowlist")))

(defun thinking-body-tests (root)
  (format t "~%-- Thinking request fields --~%")
  (let* ((settings (load-settings :settings-path (merge-pathnames "settings.json" root)))
         (openai (lookup-provider (settings-providers settings) "openai"))
         (zai (lookup-provider (settings-providers settings) "zai"))
         (local (lookup-provider (settings-providers settings) "local")))
    (setf (settings-thinking settings) "max")
    (let ((body (openai-request-body openai settings "sys" nil nil)))
      (check-equal "max" (jget body "reasoning_effort")
                   "OpenAI-style reasoning_effort"))
    (let ((body (openai-request-body zai settings "sys" nil nil)))
      (check-equal "enabled" (jget (jget body "thinking") "type")
                   "Z.AI thinking enabled")
      (check-equal "max" (jget body "reasoning_effort")
                   "Z.AI reasoning_effort"))
    (let ((body (openai-request-body local settings "sys" nil nil)))
      (ok (null (jget body "reasoning_effort"))
          "local provider omits unknown thinking field"))
    (setf (settings-max-tokens settings) 4096)
    (let ((body (anthropic-request-body settings "sys" nil nil)))
      (check-equal "enabled" (jget (jget body "thinking") "type")
                   "Anthropic thinking enabled")
      (ok (< (jget (jget body "thinking") "budget_tokens")
             (settings-max-tokens settings))
          "Anthropic thinking budget below max_tokens"))
    (setf (settings-max-tokens settings) 1024)
    (let ((body (anthropic-request-body settings "sys" nil nil)))
      (ok (null (jget body "thinking"))
          "Anthropic omits thinking when max_tokens is small"))
    (setf (settings-fast-mode settings) t
          (settings-max-tokens settings) 4096)
    (ok (search "Fast mode is enabled"
                (make-system-prompt settings (builtin-skills)))
        "fast mode adds prompt guidance")
    (setf (settings-fast-mode settings) nil
          (settings-ultrafast-mode settings) t)
    (ok (search "Ultrafast mode is enabled"
                (make-system-prompt settings (builtin-skills)))
        "ultrafast mode adds prompt guidance")
    (ok (search "skill0" (make-system-prompt settings (builtin-skills)))
        "system prompt includes built-in skill0")))

(defun auth-tests (root)
  (format t "~%-- Login and credentials --~%")
  (let* ((settings (load-settings :settings-path (merge-pathnames "settings.json" root)))
         (credentials-path (settings-credentials-path settings)))
    (login-settings-provider settings "lm-studio" "test-key-123")
    (let ((provider (lookup-provider (settings-providers settings) "lm-studio")))
      (check-equal "test-key-123" (provider-api-key provider)
                   "stored key becomes active")
      (check-equal :stored (provider-credential-source provider)
                   "credential source stored"))
    (ok (probe-file credentials-path) "credentials file created")
    #+(and sbcl (not win32))
    (check-equal #o600
                 (logand #o777
                         (sb-posix:stat-mode
                          (sb-posix:stat
                           (uiop:native-namestring credentials-path))))
                 "credentials file is private")
    (let ((raw (parse-json (uiop:read-file-string credentials-path))))
      (check-equal "test-key-123"
                   (jget-in raw '("providers" "lm-studio" "api_key"))
                   "key persisted to credentials"))
    (logout-settings-provider settings "lm-studio")
    (let ((provider (lookup-provider (settings-providers settings) "lm-studio")))
      (ok (null (provider-api-key provider)) "logout clears stored key")
      (ok (not (search "test-key-123"
                       (uiop:read-file-string credentials-path)))
          "logout removes key from disk")))
  (let ((settings (load-settings :settings-path (merge-pathnames "settings.json" root))))
    (ok (handler-case (progn (login-settings-provider settings "lm-studio" "") nil)
          (common-harness-error () t))
        "empty login key rejected"))
  (let* ((path (merge-pathnames "no-env-settings.json" root))
         (raw (jobj "provider" "custom"
                    "providers"
                    (jobj "custom"
                          (jobj "api" "openai"
                                "base_url" "http://127.0.0.1:1/v1"
                                "model" "custom-model")))))
    (write-json-file path raw)
    (let* ((settings (load-settings :settings-path path))
           (provider (lookup-provider (settings-providers settings) "custom")))
      (ok provider "custom provider without api_key_env loads")
      (check-equal :missing (provider-credential-source provider)
                   "custom provider starts without a key")
      (login-settings-provider settings "custom" "stored-key")
      (check-equal "stored-key" (provider-api-key provider)
                   "login supplies key for custom provider")
      (logout-settings-provider settings "custom")))
  (let* ((path (merge-pathnames "dialog-login-settings.json" root))
         (raw (jobj "provider" "lab"
                    "providers"
                    (jobj "lab"
                          (jobj "api" "openai"
                                "base_url" "http://127.0.0.1:1/v1"
                                "model" "lab-model"))))
         (*provider-model-fetcher*
           (lambda (provider &key idle-timeout)
             (declare (ignore idle-timeout))
             (unless (string= (provider-credential-key provider)
                              "sk-dialog-key")
               (error 'provider-error :status 401 :message "HTTP 401"))
             nil)))
    (write-json-file path raw)
    (let* ((settings (load-settings :settings-path path))
           (ui (make-ui settings :stream (make-string-output-stream)))
           (runtime (make-runtime :settings settings :ui ui
                                  :cli (make-cli :skills-dirs '())
                                  :system "" :messages nil)))
      (setf (ui-fullscreen-p ui) t
            (ui-raw-mode-p ui) t
            (ui-width ui) 90
            (ui-height ui) 28)
      (clear-pending-input)
      (dolist (character (coerce (format nil "sk-dialog-key~%3~%2~%") 'list))
        (queue-input-char character))
       (unwind-protect
           (progn
             (multiple-value-bind (left right) (ui-status-parts ui)
               (declare (ignore left))
               (ok (string-empty-p right)
                   "login dialog hides usage before login"))
             (handle-command runtime "/login lab")
             (check-equal "sk-dialog-key"
                          (provider-api-key
                           (lookup-provider (settings-providers settings) "lab"))
                          "API key dialog stores entered key")
             (check-equal "max" (settings-thinking settings)
                          "login dialog selects thinking level")
             (check-equal "fast" (settings-speed-label settings)
                          "login dialog selects compute speed")
             (multiple-value-bind (left right) (ui-status-parts ui)
               (declare (ignore left))
               (ok (search "0/128K $0.000000" right)
                   "login dialog initializes usage counters to zero")))
        (clear-pending-input))))
  (labels ((make-login-runtime (path provider)
             (write-json-file
              path
              (jobj "provider" provider
                    "providers"
                    (jobj "lab"
                          (jobj "api" "openai"
                                "base_url" "http://127.0.0.1:1/v1"
                                "model" "lab-model"))))
             (let* ((settings (load-settings :settings-path path))
                    (stream (make-string-output-stream))
                    (ui (make-ui settings :stream stream))
                    (runtime (make-runtime :settings settings :ui ui
                                           :cli (make-cli :skills-dirs '())
                                           :system "" :messages nil)))
               (setf (ui-fullscreen-p ui) t
                     (ui-raw-mode-p ui) t
                     (ui-width ui) 90
                     (ui-height ui) 28)
               (list settings ui runtime stream))))
    (destructuring-bind (settings ui runtime stream)
        (make-login-runtime
         (merge-pathnames "login-cancel-settings.json" root) "lab")
      (declare (ignore settings))
      (clear-pending-input)
      (queue-input-char #\Escape)
      (let ((*provider-model-fetcher*
              (lambda (provider &key idle-timeout)
                (declare (ignore provider idle-timeout))
                (error 'provider-error :status 401 :message "HTTP 401"))))
        (unwind-protect
             (progn
               (check-equal nil (handle-command runtime "/login lab bad-key")
                            "cancelled re-entry returns to main interface")
               (ok (null (ui-modal ui)) "re-entry cancel closes popup")
               (let ((text (strip-ansi (get-output-stream-string stream))))
                 (ok (search "Your lab API Key is invalid. Please re-enter the API Key or switch another provider to log in." text)
                     "invalid key message displayed")
                 (ok (search "Login cancelled." text)
                     "cancel notice displayed")))
          (clear-pending-input))))
    (destructuring-bind (settings ui runtime stream)
        (make-login-runtime
         (merge-pathnames "login-retry-settings.json" root) "openai")
      (clear-pending-input)
      (dolist (character (coerce (format nil "sk-retry-key~%3~%2~%") 'list))
        (queue-input-char character))
      (let ((*provider-model-fetcher*
              (lambda (provider &key idle-timeout)
                (declare (ignore idle-timeout))
                (if (string= (provider-credential-key provider) "sk-retry-key")
                    nil
                    (error 'provider-error :status 401 :message "HTTP 401")))))
        (unwind-protect
             (progn
               (handle-command runtime "/login lab bad-key")
               (check-equal "sk-retry-key"
                            (provider-api-key
                             (lookup-provider (settings-providers settings) "lab"))
                            "re-entered valid key saved after retry")
               (check-equal "lab" (settings-provider-name settings)
                            "login switches to verified provider")
               (check-equal "max" (settings-thinking settings)
                            "retry dialog selects thinking level")
               (let ((text (strip-ansi (get-output-stream-string stream))))
                 (ok (search "Verifying API Key" text)
                     "verifying message displayed")
                 (ok (search "Your lab API Key is valid! Saving to the configuration file"
                             text)
                     "valid key message displayed")
                 (ok (search "Fetching Model Index..." text)
                     "LLM index fetch follows verification")))
          (clear-pending-input)))))
  (let* ((settings (load-settings
                    :settings-path (merge-pathnames "verify-settings.json" root)))
         (provider (lookup-provider (settings-providers settings) "openai"))
         (seen-key nil)
         (*provider-model-fetcher*
           (lambda (candidate &key idle-timeout)
             (declare (ignore idle-timeout))
             (setf seen-key (provider-credential-key candidate))
             (when (string= seen-key "sk-valid")
               '("model-a" "model-b")))))
    (check-equal '("model-a" "model-b")
                 (verify-provider-api-key provider "sk-valid")
                 "verification returns fetched LLM index")
    (check-equal "sk-valid" seen-key "verification checks candidate key")
    (ok (null (provider-credential-key provider))
        "verification does not mutate provider")
    (let* ((provider (clone-provider provider))
           (*provider-model-fetcher*
             (lambda (candidate &key idle-timeout)
               (declare (ignore candidate idle-timeout))
               (error 'provider-error :status 401 :message "HTTP 401"))))
      (check-equal (provider-error-status
                    (handler-case
                        (progn (verify-provider-api-key provider "sk-bad") nil)
                      (provider-error (condition) condition)))
                   401
                   "invalid key error carries HTTP status"))))

(defun session-tests (root)
  (format t "~%-- Sessions --~%")
  (let* ((settings (load-settings :settings-path (merge-pathnames "settings.json" root)))
         (messages
           (list (list :role :user :text "hello")
                 (list :role :assistant
                       :text "working"
                       :reasoning "plan"
                       :tool-calls
                       (list (make-tool-call :id "call_1"
                                             :name "read_file"
                                             :arguments "{\"path\":\"x\"}")))
                 (list :role :tool
                       :id "call_1"
                       :name "read_file"
                       :content "file text"))))
    (save-session settings "unit-session" messages)
    (ok (session-exists-p settings "unit-session") "session saved")
    (let* ((summaries (list-sessions settings))
           (summary (find "unit-session" summaries
                          :key #'session-summary-name :test #'string=)))
      (ok summary "session listed")
      (check-equal 3 (session-summary-message-count summary)
                   "session message count"))
    (let ((loaded (load-session settings "unit-session")))
      (check-equal "unit-session" (loaded-session-name loaded)
                   "loaded session name")
      (check-equal
       (encode-json (coerce (mapcar #'message-to-json messages) 'simple-vector))
       (encode-json (coerce (mapcar #'message-to-json
                                    (loaded-session-messages loaded))
                            'simple-vector))
       "session messages round-trip"))
    (delete-session settings "unit-session")
    (ok (not (session-exists-p settings "unit-session")) "session deleted")
    (ok (handler-case (progn (save-session settings "../escape" messages) nil)
          (common-harness-error () t))
        "session path traversal rejected")))

(defun skill-management-tests (root)
  (format t "~%-- Skill management --~%")
  (let* ((source (merge-pathnames "external-skill/" root))
         (managed (merge-pathnames "managed-skills/" root)))
    (ensure-directories-exist source)
    (write-text-file (merge-pathnames "SKILL.md" source)
                     (format nil "---~%name: external-skill~%description: External skill.~%---~%# External~%"))
    (multiple-value-bind (skill target)
        (install-skill-from-path (uiop:native-namestring source) managed)
      (declare (ignore target))
      (check-equal "external-skill" (skill-name skill) "skill installed name")
      (multiple-value-bind (skills warnings) (load-skills (list managed))
        (declare (ignore warnings))
        (let ((installed (find-skill skills "external-skill")))
          (ok installed "installed skill loadable")
          (ok (managed-skill-p installed managed) "installed skill is managed")
          (remove-managed-skill installed managed)
          (ok (not (probe-file (merge-pathnames "external-skill/SKILL.md" managed)))
              "managed skill removed"))))
    (ok (handler-case
            (progn
              (remove-managed-skill
               (make-skill :name "x"
                           :path (merge-pathnames "SKILL.md" source)
                           :body ""
                           :description "")
               managed)
              nil)
          (common-harness-error () t))
        "refuses to remove unmanaged skill")))

(defun context-trim-tests (root)
  (format t "~%-- Context trimming --~%")
  (let* ((settings (load-settings :settings-path (merge-pathnames "settings.json" root)))
         (messages (list (list :role :user :text (make-string 600 :initial-element #\a))
                         (list :role :user :text (make-string 600 :initial-element #\b))
                         (list :role :user :text "latest"))))
    (setf (settings-max-tokens settings) 50
          (settings-context-length settings) 160)
    (multiple-value-bind (kept dropped estimated)
        (trim-messages-for-context settings "system" messages)
      (declare (ignore estimated))
      (check-equal 2 dropped "old turns dropped")
      (check-equal 1 (length kept) "latest turn kept")
      (check-equal "latest" (plist-value (first kept) :text)
                   "latest message preserved"))
    (multiple-value-bind (kept dropped)
        (trim-messages-for-context settings "system" (list (first messages)))
      (declare (ignore kept))
      (check-equal 0 dropped "never drops the only turn"))
    (setf (settings-auto-compaction settings) nil)
    (ok (handler-case
            (progn
              (trim-messages-for-context
               settings "system"
               (list (list :role :user :text (make-string 600 :initial-element #\a))
                     (list :role :user :text "latest")))
              nil)
          (common-harness-error () t))
        "auto compaction disabled rejects overflow")))

(defun custom-settings-tests (root)
  (format t "~%-- Custom settings --~%")
  (let* ((path (merge-pathnames "custom-settings.json" root))
         (settings (load-settings :settings-path path)))
    (check-equal "ocean"
                 (set-settings-option settings "theme" "ocean")
                 "set theme option")
    (check-equal nil
                 (set-settings-option settings "auto_compaction" "off")
                 "set auto_compaction option")
    (check-equal nil (set-settings-option settings "notices" "false")
                 "set notices option")
    (check-equal nil (set-settings-option settings "warnings" "no")
                 "set warnings option")
    (check-equal t (set-settings-option settings "hide_thinking" "on")
                 "set hide_thinking option")
    (check-equal 45
                 (set-settings-option settings "http_idle_timeout" 45)
                 "set http_idle_timeout option")
    (check-equal t
                 (set-settings-option settings "session_sharing" "yes")
                 "set session_sharing option")
    (check-equal "posix"
                 (set-settings-option settings "transport" "posix")
                 "set transport option")
    (check-equal "queue"
                 (set-settings-option settings "steering_mode" "queue")
                 "set steering_mode option")
    (check-equal "manual"
                 (set-settings-option settings "follow_up_mode" "manual")
                 "set follow_up_mode option")
    (check-equal nil
                 (set-settings-option settings "terminal_progress" "off")
                 "set terminal_progress option")
    (check-equal "readonly"
                 (set-settings-option settings "permission_mode" "readonly")
                 "set permission_mode option")
    (check-equal nil
                 (set-settings-option settings "prompt_history" "off")
                 "set prompt_history option")
    (check-equal t (set-settings-option settings "fast_mode" "on")
                 "set fast_mode option")
    (check-equal t (set-settings-option settings "ultrafast_mode" "on")
                 "set ultrafast_mode option")
    (check-equal "on"
                 (set-settings-option settings "compression" "on")
                 "set compression option")
    (check-equal 55
                 (set-settings-option settings "compression_threshold" "55%")
                 "set compression_threshold option")
    (check-equal 3
                 (set-settings-option settings "compression_keep_turns" "3")
                 "set compression_keep_turns option")
    (check-equal 512
                 (set-settings-option settings "compression_max_tokens" "512")
                 "set compression_max_tokens option")
    (check-equal "CNY"
                 (set-settings-option settings "currency" "cny")
                 "set currency option")
    (check-equal "double"
                 (set-settings-option settings "dialog_style" "double")
                 "set dialog_style option")
    (let ((reloaded (load-settings :settings-path path)))
      (check-equal "ocean" (settings-theme reloaded) "theme persisted")
      (ok (null (settings-auto-compaction reloaded)) "auto_compaction persisted")
      (ok (null (settings-notices reloaded)) "notices persisted")
      (ok (null (settings-warnings reloaded)) "warnings persisted")
      (ok (settings-hide-thinking reloaded) "hide_thinking persisted")
      (check-equal 45 (settings-http-idle-timeout reloaded)
                   "http_idle_timeout persisted")
      (ok (settings-session-sharing reloaded) "session_sharing persisted")
      (check-equal "posix" (settings-transport reloaded) "transport persisted")
      (check-equal "queue" (settings-steering-mode reloaded)
                   "steering_mode persisted")
      (check-equal "manual" (settings-follow-up-mode reloaded)
                   "follow_up_mode persisted")
      (ok (null (settings-terminal-progress reloaded))
          "terminal_progress persisted")
      (check-equal "readonly" (settings-permissions reloaded)
                   "permission_mode persisted")
      (ok (null (settings-prompt-history reloaded)) "prompt_history persisted")
      (ok (settings-fast-mode reloaded) "fast_mode persisted")
      (ok (settings-ultrafast-mode reloaded) "ultrafast_mode persisted")
      (ok (search "theme: ocean" (settings-description reloaded))
          "settings description includes theme")
      (ok (search "follow_up_mode: manual" (settings-description reloaded))
          "settings description includes follow_up_mode")
      (ok (search "compression: on" (settings-description reloaded))
          "settings description includes compression")
      (ok (search "compression_threshold: 55%" (settings-description reloaded))
          "settings description includes compression threshold")
      (check-equal "on" (settings-compression reloaded)
                   "compression persisted")
      (check-equal 55 (settings-compression-threshold reloaded)
                   "compression threshold persisted")
      (check-equal 3 (settings-compression-keep-turns reloaded)
                   "compression keep turns persisted")
      (check-equal 512 (settings-compression-max-tokens reloaded)
                   "compression max tokens persisted")
      (check-equal "CNY" (settings-currency reloaded) "currency persisted")
      (check-equal "double" (settings-dialog-style reloaded)
                   "dialog style persisted")
      (ok (search "currency: CNY" (settings-description reloaded))
          "settings description includes currency")
      (ok (search "dialog_style: double" (settings-description reloaded))
          "settings description includes dialog style"))
    (ok (handler-case
            (progn (set-settings-option settings "theme" "neon") nil)
          (common-harness-error () t))
        "invalid theme rejected")
    (ok (handler-case
            (progn (set-settings-option settings "steering_mode" "warp") nil)
          (common-harness-error () t))
        "invalid steering mode rejected")
    (ok (handler-case
            (progn (set-settings-option settings "currency" "JPY") nil)
          (common-harness-error () t))
        "invalid currency rejected")
    (ok (handler-case
            (progn (set-settings-option settings "dialog_style" "wavy") nil)
          (common-harness-error () t))
        "invalid dialog style rejected")
    (ok (handler-case
            (progn (set-settings-option settings "compression_threshold" 0) nil)
          (common-harness-error () t))
        "invalid compression threshold rejected")))

(defun ui-entry-tests (root)
  (format t "~%-- TUI entries, history, and themes --~%")
  (let* ((settings (load-settings :settings-path (merge-pathnames "settings.json" root)))
         (ui (make-ui settings)))
    (setf (ui-settings ui) settings)
    (ui-append-entry ui :user "hello user")
    (ui-append-entry ui :thinking "internal thought")
    (ui-append-entry ui :tool "echo hi"
                     (list :name "bash"
                           :summary "echo hi"
                           :arguments "{\"command\":\"echo hi\"}"
                           :result "ok"
                           :success t
                           :elapsed 0.1d0))
    (ui-append-entry ui :assistant "answer text")
    (let ((lines (ui-visual-lines ui 100)))
      (ok (find-if (lambda (line) (search "hello user" line)) lines)
          "user entry rendered")
      (ok (find-if (lambda (line) (search "internal thought" line)) lines)
          "thinking content rendered separately")
      (ok (find-if (lambda (line) (search "thinking · Ctrl+E to collapse" line)) lines)
          "thinking block has its own header")
      (ok (find-if (lambda (line) (search "Executing · echo hi" line)) lines)
          "tool command rendered as Executing")
      (ok (find-if (lambda (line) (search "answer text" line)) lines)
          "assistant content rendered"))
    (setf (ui-thinking-expanded ui) nil)
    (let ((lines (ui-visual-lines ui 100)))
      (ok (find-if (lambda (line) (search "chars hidden" line)) lines)
          "collapsed thinking summary rendered")
      (ok (not (find-if (lambda (line) (search "internal thought" line)) lines))
          "collapsed thinking hides thought text"))
    (setf (ui-thinking-expanded ui) t)
    (ui-set-history ui '("first" "second"))
    (ui-set-input ui "draft")
    (ok (ui-history-navigate ui -1) "history up from draft")
    (check-equal "second" (ui-input ui) "history latest entry")
    (ok (ui-history-navigate ui -1) "history older entry")
    (check-equal "first" (ui-input ui) "history oldest entry")
    (ok (ui-history-navigate ui 1) "history down entry")
    (check-equal "second" (ui-input ui) "history returns newer entry")
    (ok (ui-history-navigate ui 1) "history restores draft")
    (check-equal "draft" (ui-input ui) "history draft restored")
    (setf (settings-theme settings) "ocean")
    (check-equal "1;34" (ui-theme-style ui :accent) "ocean theme")
    (setf (settings-theme settings) "mono")
    (check-equal "" (ui-theme-style ui :accent) "mono theme")
    (setf (settings-theme settings) "nascence")
    (check-equal "1;36" (ui-theme-style ui :accent) "nascence theme")
    (let* ((stream (make-string-output-stream))
           (render-ui (make-ui settings :stream stream)))
      (setf (ui-fullscreen-p render-ui) t
            (ui-width render-ui) 80
            (ui-height render-ui) 10
            (ui-input-active-p render-ui) t)
      (ui-set-input render-ui "hello")
      (multiple-value-bind (input-line cursor-column)
          (ui-input-render-values render-ui 80)
        (declare (ignore input-line))
        (ui-render render-ui)
        (let ((output (get-output-stream-string stream)))
          (ok (search (format nil "~C[?25h~C[~D;~DH"
                              #\Escape #\Escape 8 cursor-column)
                      output)
              "cursor is positioned on the input row (height - 2)"))))
    (let* ((stream (make-string-output-stream))
           (banner-ui (make-ui settings :stream stream)))
      (setf (ui-fullscreen-p banner-ui) t
            (ui-width banner-ui) 100
            (ui-height banner-ui) 30)
      (ui-banner banner-ui (builtin-skills))
      (let ((lines (ui-visual-lines banner-ui 100)))
        (ok (find-if (lambda (line) (string= (strip-ansi line) "skill0"))
                     lines)
            "fullscreen banner shows single skill name")
        (ok (not (find-if (lambda (line)
                            (search +skill0-body+ line))
                          lines))
            "fullscreen banner hides skill0 content")
        (ok (find-if (lambda (line)
                       (and (search "/help commands" line)
                            (search "Ctrl+E expand" line)
                            (search "quit" line)
                            (not (search "Esc" line))
                            (not (search "F5" line))))
                     lines)
            "banner help hint has updated wording")
        (check-equal "/help commands · Tab completes · Shift+Tab agent · Ctrl+E expand · /wq quit"
                     (ui-help-hint-line)
                     "help hint text")))
    (let ((scroll-ui (make-ui settings)))
      (setf (ui-width scroll-ui) 80
            (ui-height scroll-ui) 12)
      (dotimes (index 30)
        (ui-append-entry scroll-ui :notice (format nil "scroll line ~D" index)))
      (ui-scroll-conversation scroll-ui 5)
      (ok (plusp (ui-scroll-offset scroll-ui)) "conversation scrolls up")
      (ui-scroll-conversation scroll-ui -1000)
      (check-equal 0 (ui-scroll-offset scroll-ui) "conversation scroll resets to bottom"))
    (let ((completion-ui (make-ui settings :stream (make-string-output-stream)))
          (*completion-providers* '("deepseek" "openai"))
          (*completion-current-provider* "deepseek"))
      (setf (ui-fullscreen-p completion-ui) t
            (ui-input-active-p completion-ui) t
            (ui-completion-enabled-p completion-ui) t)
      (ui-set-input completion-ui "/login")
      (ui-complete-input completion-ui)
      (check-equal "/login deepseek" (ui-input completion-ui)
                   "Tab after /login selects a provider subcommand")
      (ui-complete-input completion-ui)
      (check-equal "/login openai" (ui-input completion-ui)
                   "repeated Tab cycles /login provider subcommands"))
    (let ((line-ui (make-ui settings :stream (make-string-output-stream)))
          (*completion-providers* '("deepseek" "openai"))
          (*completion-current-provider* "deepseek"))
      (setf (ui-fullscreen-p line-ui) t
            (ui-raw-mode-p line-ui) t
            (ui-width line-ui) 80
            (ui-height line-ui) 24)
      (clear-pending-input)
      (dolist (character (coerce "/login" 'list))
        (queue-input-char character))
      (queue-input-char #\Tab)
      (queue-input-char #\Newline)
      (unwind-protect
           (check-equal "/login deepseek"
                        (ui-read-line line-ui :completion-enabled-p t)
                        "fullscreen /login Tab completes provider subcommand")
        (clear-pending-input)))
    (let* ((prompt-stream (make-string-output-stream))
           (prompt-ui (make-ui settings :stream prompt-stream)))
      (setf (ui-fullscreen-p prompt-ui) t
            (ui-raw-mode-p prompt-ui) t
            (ui-width prompt-ui) 80
            (ui-height prompt-ui) 24)
      (clear-pending-input)
      (dolist (character (coerce "sk-abc" 'list))
        (queue-input-char character))
      (queue-input-char #\Backspace)
      (queue-input-char #\d)
      (queue-input-char #\Newline)
      (unwind-protect
           (check-equal "sk-abd"
                        (ui-prompt-text prompt-ui "Login" "API key")
                        "prompt dialog edits and returns entered text")
        (clear-pending-input))
      (clear-pending-input)
      (queue-input-char #\Escape)
      (unwind-protect
           (check-equal nil
                        (ui-prompt-text prompt-ui "Login" "API key")
                        "prompt dialog cancel returns nil")
        (clear-pending-input)))
    (let* ((feedback-stream (make-string-output-stream))
           (feedback-ui (make-ui settings :stream feedback-stream)))
      (setf (ui-fullscreen-p feedback-ui) t
            (ui-width feedback-ui) 100
            (ui-height feedback-ui) 30)
      (ui-user-message feedback-ui "hello")
      (ui-command-echo feedback-ui "/login deepseek")
      (ui-info feedback-ui "Logged in notice")
      (ui-warning feedback-ui "warning text")
      (ui-error feedback-ui "error text")
      (ok (null (find-if (lambda (entry)
                           (member (ui-entry-kind entry)
                                   '(:notice :warning :error :raw)))
                         (ui-entries feedback-ui)))
          "system output stays out of conversation entries")
      (let ((feedback-lines (ui-feedback-visual-lines feedback-ui 100))
            (visual-lines (ui-visual-lines feedback-ui 100)))
        (ok (find-if (lambda (line) (search "Logged in notice" line))
                     feedback-lines)
            "login notification shown in feedback area")
        (ok (find-if (lambda (line) (search "warning text" line))
                     feedback-lines)
            "warning shown in feedback area")
        (ok (find-if (lambda (line) (search "error text" line))
                     feedback-lines)
            "error shown in feedback area")
        (ok (not (find-if (lambda (line)
                            (or (search "Logged in notice" line)
                                (search "warning text" line)
                                (search "error text" line)
                                (search "/login deepseek" line)))
                          visual-lines))
            "notifications excluded from conversation transcript")
        (ok (find-if (lambda (line) (search "hello" line)) visual-lines)
            "user message remains in conversation transcript"))
      (ui-clear-feedback feedback-ui)
      (check-equal 0 (length (ui-feedback feedback-ui))
                   "feedback clears before next input"))
    (let* ((modal-ui (make-ui settings :stream (make-string-output-stream)))
           (modal (make-ui-modal
                   :kind :prompt
                   :title "Login"
                   :message "API key for DeepSeek (deepseek)"
                   :edit-text "sk-test")))
      (let ((text (format nil "~{~A~%~}"
                          (ui-modal-render-lines modal-ui modal 80 24))))
        (ok (search "Login" text) "prompt modal shows title")
        (ok (search "API key for DeepSeek (deepseek)" text)
            "prompt modal shows message")
        (ok (search "sk-test_" text) "prompt modal shows editable text")))
    (let* ((theme-ui (make-ui settings :stream (make-string-output-stream))))
      (dolist (theme *theme-names*)
        (ok (find theme *theme-palettes* :key #'first :test #'string=)
            (format nil "palette present for ~A" theme)))
      (setf (settings-theme settings) "the-foundation")
      (check-equal (theme-color-style "#002FA7" :bold t)
                   (ui-theme-style theme-ui :accent)
                   "foundation accent color")
      (check-equal (theme-color-style "#BC1C26" :bold t)
                   (ui-theme-style theme-ui :error)
                   "foundation error color")
      (setf (settings-theme settings) "endfield")
      (check-equal (theme-color-style "#F2C900" :bold t)
                   (ui-theme-style theme-ui :accent)
                   "endfield accent color")
      (let ((palette (second (assoc "endfield" *theme-palettes*
                                    :test #'string=))))
        (check-equal (theme-color-style "#1B1F26" :background t)
                     (getf palette :background)
                     "endfield background color")
        (check-equal (theme-color-style "#D6DCE5")
                     (getf palette :user)
                     "endfield user color")
        (check-equal (theme-color-style "#5C687A")
                     (getf palette :muted)
                     "endfield muted color"))
      (setf (settings-theme settings) "rhodes-island")
      (check-equal (theme-color-style "#4FC3F7" :bold t)
                   (ui-theme-style theme-ui :accent)
                   "rhodes island accent color")
      (check-equal (theme-color-style "#FFD100" :bold t)
                   (ui-theme-style theme-ui :warning)
                   "rhodes island hazard yellow")
      (check-equal (theme-color-style "#FFFFFF")
                   (ui-theme-style theme-ui :user)
                   "rhodes island white")
      (setf (settings-theme settings) "nascence"))))

(defun capability-tests (root)
  (format t "~%-- Model capabilities, parsing, and status --~%")
  (check-equal '(:search :fetch :file-parse :ocr :asr :tts)
               (model-capabilities "google" "gemini-3.6-flash")
               "Gemini default capabilities")
  (check-equal '(:search :fetch :file-parse :ocr)
               (model-capabilities "claude" "claude-sonnet-5")
               "Claude default capabilities")
  (check-equal '(:search :fetch :file-parse)
               (model-capabilities "deepseek" "deepseek-v4-pro")
               "DeepSeek default capabilities")
  (ok (null (model-capabilities "ollama" "local-model"))
      "unmapped local model has no special capabilities")
  (check-equal "a%20b%26c" (url-encode "a b&c") "url encoding")
  (check-equal "a b&c" (url-decode "a%20b%26c") "url decoding")
  (check-equal "aGk="
               (with-output-to-string (out)
                 (let ((bytes (vector 104 105)))
                   (write-string (base64-encode-bytes bytes) out)))
               "base64 encoding")
  (let ((text (html-to-text
               "<html><body><script>x</script><h1>Hi &amp; bye</h1><p>Bold <b>text</b></p></body></html>")))
    (ok (and (search "Hi & bye" text) (search "Bold text" text))
        "HTML converted to text")
    (ok (not (search "script" text)) "script content removed"))
  (ok (search "XML TOKEN"
              (xml-to-text "<w:p><w:r><w:t>XML TOKEN</w:t></w:r></w:p>"))
      "XML text extraction")
  (let* ((custom-path (merge-pathnames "capability-settings.json" root))
         (raw (jobj
               "provider" "custom"
               "providers"
               (jobj "custom"
                     (jobj "base_url" "http://127.0.0.1:9/v1"
                           "model" "base-model"
                           "api_key_required" :false
                           "capabilities" (jarr "search" "asr")
                           "model_capabilities"
                           (jobj "extra-model" (jarr "ocr" "tts")
                                 "*" (jarr "fetch")))))))
    (write-json-file custom-path raw)
    (let* ((settings (load-settings :settings-path custom-path))
           (provider (settings-provider settings)))
      (check-equal '(:search :asr :fetch)
                   (model-capabilities provider "base-model")
                   "provider wildcard capabilities merge")
      (check-equal '(:search :asr :fetch :ocr :tts)
                   (model-capabilities provider "extra-model")
                   "model-specific capability overrides merge")
      (let ((names (mapcar #'tool-name (active-tools settings))))
        (ok (and (find "web_search" names :test #'string=)
                 (find "web_fetch" names :test #'string=)
                 (find "transcribe_audio" names :test #'string=))
            "capability tools enabled for capable model")
        (ok (not (find "parse_file" names :test #'string=))
            "unsupported capability tool stays hidden"))
      (select-settings-model settings "extra-model")
      (let ((names (mapcar #'tool-name (active-tools settings))))
        (ok (and (find "ocr_image" names :test #'string=)
                 (find "text_to_speech" names :test #'string=))
            "model-specific capabilities enable OCR and TTS tools")
        (ok (not (find "parse_file" names :test #'string=))
            "model-specific list replaces missing file-parse capability"))
      (check-equal "fast" (set-settings-speed settings "fast")
                   "set speed fast")
      (check-equal "fast" (settings-speed-label settings)
                   "speed label fast")
      (check-equal "ultrafast" (set-settings-speed settings "ultrafast")
                   "set speed ultrafast")
      (ok (settings-fast-mode settings) "ultrafast enables fast flag")
      (check-equal "standard" (set-settings-speed settings "standard")
                   "set speed standard")
      (ok (not (settings-fast-mode settings)) "standard clears fast flag")
      (let ((context (make-tool-context :settings settings :skills nil)))
        (let ((txt (merge-pathnames "parse.txt" root))
              (html (merge-pathnames "parse.html" root))
              (pdf (merge-pathnames "parse.pdf" root)))
          (write-text-file txt "PARSE TXT TOKEN")
          (write-text-file html "<html><body><p>PARSE HTML TOKEN</p></body></html>")
          (write-text-file
           pdf (format nil "%PDF-1.4~%1 0 obj << /Length 40 >>~%stream~%BT (PARSE PDF TOKEN) Tj ET~%endstream~%endobj~%%%EOF~%"))
          (multiple-value-bind (message success)
              (run-tool "parse_file"
                        (jobj "path" (uiop:native-namestring txt))
                        context)
            (ok (and success (search "PARSE TXT TOKEN" message))
                "parse_file reads text"))
          (multiple-value-bind (message success)
              (run-tool "parse_file"
                        (jobj "path" (uiop:native-namestring html))
                        context)
            (ok (and success (search "PARSE HTML TOKEN" message))
                "parse_file extracts HTML"))
          (multiple-value-bind (message success)
              (run-tool "parse_file"
                        (jobj "path" (uiop:native-namestring pdf))
                        context)
            (ok (and success (search "PARSE PDF TOKEN" message))
                (format nil "parse_file extracts PDF: ~A" message)))))))
  (let* ((locked-path (merge-pathnames "locked-settings.json" root))
         (raw (jobj
               "provider" "locked"
               "providers"
               (jobj "locked"
                     (jobj "base_url" "http://127.0.0.1:9/v1"
                           "model" "locked-model"
                           "api_key_env" "LOCKED_KEY_NEVER_SET")))))
    (write-json-file locked-path raw)
    (let* ((settings (load-settings :settings-path locked-path))
           (ui (make-ui settings)))
      (setf (ui-context-used ui) 0
            (ui-session-cost ui) 0.0d0)
      (multiple-value-bind (left right) (ui-status-parts ui)
        (ok (search "not logged in • run /login to get started" left)
            "bottom bar shows logged-out hint")
        (ok (not (search "locked/locked-model" left))
            "bottom bar hides model info when logged out")
        (ok (string-empty-p right)
            "bottom bar hides usage when logged out")))))

(defun update-tests (root)
  (format t "~%-- Update and copyright --~%")
  (check-equal -1 (compare-versions "0.0.1" "0.0.2") "version compare older")
  (check-equal 0 (compare-versions "v0.0.2" "0.0.2") "version compare equal")
  (check-equal 1 (compare-versions "1.0.0" "0.9.9") "version compare newer")
  (check-equal 1 (compare-versions "0.0.2-patch1" "0.0.2")
               "patch release compares newer than base")
  (check-equal 1 (compare-versions "0.0.5" "0.0.4")
               "official release compares newer than prior base")
  (check-equal 1 (compare-versions "0.0.5" "0.0.4-patch5")
               "official release compares newer than prior patch")
  (check-equal 1 (compare-versions "0.0.2-patch2" "0.0.2-patch1")
               "later patch compares newer")
  (check-equal 1 (compare-versions "0.0.3" "0.0.2-patch9")
               "minor version compares newer than patch")
  (check-equal -1 (compare-versions "0.0.3-rc1" "0.0.3")
               "release candidate compares older than final")
  (check-equal 1 (compare-versions "0.0.3" "0.0.3-rc1")
               "final release compares newer than release candidate")
  (check-equal -1 (compare-versions "0.0.3-rc1" "0.0.3-rc2")
               "earlier release candidate compares older")
  (check-equal 1 (compare-versions "0.0.3-rc2" "0.0.3-rc1")
               "later release candidate compares newer")
  (check-equal 0 (compare-versions "v0.0.3-rc1" "0.0.3-rc1")
               "release candidate equality")
  (check-equal "0.0.2" (release-version-from-tag "v0.0.2") "release tag parse")
  (check-equal "0.0.2-patch1" (release-version-from-tag "v0.0.2-patch1")
               "patch release tag parse")
  (check-equal "0.0.3-rc1" (release-version-from-tag "v0.0.3-rc1")
               "release candidate tag parse")
  (ok (search "50%" (format-download-status (list :version "0.1.0") 50 100))
      "download progress formats percentage")
  (let* ((settings (load-settings :settings-path (merge-pathnames "settings.json" root))))
    (let ((*release-fetcher*
            (lambda ()
              (list :version +version+ :tag (concat "v" +version+)
                    :name +release-name+
                    :html-url "https://example.test/release"
                    :tarball-url nil :zipball-url nil :assets nil))))
      (let* ((stream (make-string-output-stream))
             (ui2 (make-ui settings :stream stream)))
        (check-equal :current (update-common-harness ui2)
                     "update reports current version")
        (let ((text (get-output-stream-string stream)))
          (ok (search (format nil "Common Harness v~A · latest v~A · up to date"
                              +version+ +version+)
                      text)
              "update up-to-date message")
          (check-equal 1 (count #\Newline text)
                       "update up-to-date output is one compact line"))))
    (let* ((newer (list :version "0.1.0" :tag "v0.1.0"
                        :name "Common Harness v0.1.0"
                        :html-url "https://example.test/release"
                        :tarball-url nil :zipball-url nil :assets nil))
           (*release-fetcher* (lambda () newer)))
      (let* ((stream (make-string-output-stream))
             (ui (make-ui settings :stream stream)))
        (check-equal :available
                     (update-common-harness ui :check-only t)
                     "update check-only reports available")
        (let ((text (get-output-stream-string stream)))
         (ok (search (format nil "Common Harness v~A → v0.1.0 · update available — Run /update to install"
                             +version+)
                     text)
              "update check-only hint")
          (check-equal 1 (count #\Newline text)
                       "update check-only output is one compact line")))
      (let* ((stream (make-string-output-stream))
             (ui (make-ui settings :stream stream))
             (*update-applier* (lambda (release)
                                 (declare (ignore release))
                                 "mock update applied")))
        (check-equal :updated (update-common-harness ui)
                     "update applies newer release")
        (ok (search "mock update applied" (get-output-stream-string stream))
            "update applier output")))
    (let* ((stream (make-string-output-stream))
           (ui (make-ui settings :stream stream))
           (current-release (list :version +version+
                                  :tag (concat "v" +version+)
                                  :name +release-name+
                                  :html-url "https://example.test/release"
                                  :tarball-url nil :zipball-url nil :assets nil))
           (*release-fetcher* (lambda () current-release))
           (applied nil)
           (*update-applier* (lambda (release)
                               (setf applied (getf release :version))
                               "mock forced reinstall")))
      (check-equal :updated (update-common-harness ui :force t)
                   "force update reapplies current release")
      (check-equal +version+ applied "force update invokes applier")
      (let ((text (get-output-stream-string stream)))
        (ok (search "reinstalling" text)
            "force update announces reinstall")
        (ok (search "mock forced reinstall" text)
            "force update output")))
    (let* ((slash-settings
             (load-settings :settings-path
                            (merge-pathnames "settings.json" root)))
           (stream (make-string-output-stream))
           (ui (make-ui slash-settings :stream stream))
           (runtime (make-runtime :settings slash-settings
                                  :ui ui
                                  :cli (make-cli :skills-dirs '())
                                  :system ""
                                  :messages nil))
           (current-release (list :version +version+
                                  :tag (concat "v" +version+)
                                  :name +release-name+
                                  :html-url "https://example.test/release"
                                  :tarball-url nil :zipball-url nil :assets nil))
           (*release-fetcher* (lambda () current-release))
           (applied nil)
           (*update-applier* (lambda (release)
                               (setf applied (getf release :version))
                               "mock slash force")))
      (setf (settings-permissions slash-settings) "readonly")
      (handle-command runtime "/update force")
      (check-equal +version+ applied
                   "slash /update force runs in readonly mode")
      (ok (search "mock slash force" (get-output-stream-string stream))
          "slash /update force output"))
    (let ((temp (update-temp-directory (list :version "unit"))))
      (ok (uiop:directory-exists-p temp)
          "update temp directory created")
      (ok (search "common-harness-update-unit-"
                  (uiop:native-namestring temp))
          "update temp directory named for release"))
    (let* ((stream (make-string-output-stream))
           (ui (make-ui settings :stream stream))
           (release (list :version "0.1.0" :tag "v0.1.0"
                          :name "Common Harness v0.1.0"
                          :html-url "https://example.test/release"
                          :tarball-url nil :zipball-url nil :assets nil))
           (*staged-update* (list :release release
                                  :archive (merge-pathnames "staged.tar.gz" root)
                                  :asset nil))
           (*update-applier* (lambda (release)
                               (declare (ignore release))
                               "mock staged applied")))
      (check-equal :updated (update-common-harness ui)
                   "update applies staged download")
      (let ((text (get-output-stream-string stream)))
        (ok (search "Applying downloaded update v0.1.0" text)
            "staged update announces application")
        (ok (search "mock staged applied" text)
            "staged update output"))
      (ok (null *staged-update*) "staged update cleared after apply")))
  (let* ((settings (load-settings :settings-path (merge-pathnames "settings.json" root)))
         (runtime (make-runtime
                   :settings settings
                   :ui (make-ui settings :stream (make-string-output-stream))
                   :cli (make-cli :skills-dirs '())
                   :messages (list (list :role :user :text "restart me"))
                   :session-name "demo")))
    (let ((path (save-restart-snapshot runtime)))
      (ok (probe-file path) "restart snapshot written")
      (let ((messages (session-document-to-messages
                       (read-session-document path))))
        (check-equal 1 (length messages) "restart snapshot restores messages")
        (check-equal "restart me" (plist-value (first messages) :text)
                     "restart snapshot message content"))
      (let ((arguments (restart-cli-arguments runtime path)))
        (ok (member "--resume-file" arguments :test #'string=)
            "restart passes resume file")
        (ok (member "--settings" arguments :test #'string=)
            "restart passes settings path")
        (ok (member "--provider" arguments :test #'string=)
            "restart passes current provider"))
      (ignore-errors (delete-file path))))
  (ok (search "Copyright (C) 2026 Constantine Cayde," +copyright-text+)
      "copyright holder line")
  (ok (search "GNU Affero General Public License v3.0 (AGPL-v3.0)"
              +copyright-text+)
      "copyright license line")
  (ok (search "PROVIDED" (string-upcase +copyright-text+))
      "copyright warranty line")
  (ok (search "“AS IS,”" +copyright-text+) "copyright curly quotes preserved")
  (when (windows-p)
    (ok (null (timeout-program))
        "Windows never selects built-in timeout.exe for command deadlines"))
  (let ((source (merge-pathnames "replacement-source" root))
        (target (merge-pathnames "replacement-target" root)))
    (write-text-file source "new executable")
    (write-text-file target "old executable")
    (replace-executable source target)
    (check-equal "new executable" (read-text-file target)
                 "replace-executable atomically replaces target"))
  (when (find-executable "tar")
    (let* ((archive-dir (merge-pathnames "patch-archive/" root))
           (top (merge-pathnames "common-harness-patch/" archive-dir))
           (archive (merge-pathnames "patch.tar.gz" root))
           (fake-root (merge-pathnames "fake-source/" root)))
      (ensure-directories-exist (merge-pathnames "src/" top))
      (write-text-file (merge-pathnames "src/new-feature.lisp" top) "new feature")
      (write-text-file (merge-pathnames "README.md" top) "updated readme")
      (ensure-directories-exist (merge-pathnames "src/" fake-root))
      (write-text-file (merge-pathnames "src/old.lisp" fake-root) "old")
      (multiple-value-bind (output exit-code)
          (run-captured-command
           (list (uiop:native-namestring (find-executable "tar"))
                 "-czf" (uiop:native-namestring archive)
                 "-C" (uiop:native-namestring archive-dir)
                 "common-harness-patch")
           :timeout 30)
        (declare (ignore output))
        (check-equal 0 exit-code "patch archive created"))
      (let ((*source-root* fake-root))
        (let ((message
                (apply-release-update
                 (list :version "0.0.2-patch3" :tag "v0.0.2-patch3"
                       :name "Common Harness v0.0.2-patch3"
                       :html-url "https://example.test/release"
                       :tarball-url "https://example.test/source.tar.gz"
                       :zipball-url nil :assets nil)
                 :archive archive)))
          (ok (search "Run /restart" message)
              "source update recommends /restart")))
      (ok (probe-file (merge-pathnames "src/new-feature.lisp" fake-root))
          "source update copied new file")
      (check-equal "updated readme"
                   (read-text-file (merge-pathnames "README.md" fake-root))
                   "source update replaced README"))))

(defun currency-pricing-tests (root)
  (format t "~%-- Currency pricing --~%")
  (let* ((path (merge-pathnames "currency-pricing-settings.json" root))
         (raw (jobj
               "provider" "cny"
               "providers"
               (jobj "cny"
                     (jobj "api" "openai"
                           "base_url" "http://127.0.0.1:9/v1"
                           "model" "cny-model"
                           "api_key_required" :false
                           "pricing" (jobj "input" 7.25 "output" 14.5
                                           "currency" "CNY")
                           "model_pricing"
                           (jobj "eur-model"
                                 (jobj "input" 0.92 "output" 1.84
                                       "currency" "EUR")
                                 "gbp-model"
                                 (jobj "input" 0.79 "output" 1.58
                                       "currency" "GBP")))))))
    (write-json-file path raw)
    (let* ((settings (load-settings :settings-path path))
           (provider (lookup-provider (settings-providers settings) "cny")))
      (let ((rates (provider-cost-rates provider "cny-model")))
        (ok (< (abs (- (car rates) 1.0d0)) 1d-9)
            "CNY input pricing converts to USD")
        (ok (< (abs (- (cdr rates) 2.0d0)) 1d-9)
            "CNY output pricing converts to USD"))
      (let ((eur (provider-cost-rates provider "eur-model"))
            (gbp (provider-cost-rates provider "gbp-model")))
        (ok (< (abs (- (car eur) 1.0d0)) 1d-9)
            "EUR input pricing converts to USD")
        (ok (< (abs (- (cdr eur) 2.0d0)) 1d-9)
            "EUR output pricing converts to USD")
        (ok (< (abs (- (car gbp) 1.0d0)) 1d-9)
            "GBP input pricing converts to USD")
        (ok (< (abs (- (cdr gbp) 2.0d0)) 1d-9)
            "GBP output pricing converts to USD"))
      (let ((usage (parse-json "{\"prompt_tokens\":1000000,\"completion_tokens\":1000000}")))
        (ok (< (abs (- (usage-cost provider "cny-model" usage) 3.0d0)) 1d-9)
            "usage cost for CNY-priced provider computed in USD"))))
  (let* ((bad-path (merge-pathnames "currency-bad-settings.json" root))
         (raw (jobj
               "provider" "bad"
               "providers"
               (jobj "bad"
                     (jobj "api" "openai"
                           "base_url" "http://127.0.0.1:9/v1"
                           "model" "bad-model"
                           "api_key_required" :false
                           "pricing" (jobj "input" 1 "output" 2
                                           "currency" "JPY"))))))
    (write-json-file bad-path raw)
    (ok (handler-case (progn (load-settings :settings-path bad-path) nil)
          (settings-error () t))
        "unsupported pricing currency rejected")))

(defun compression-tests (root)
  (format t "~%-- Context compression --~%")
  (let* ((settings (load-settings :settings-path (merge-pathnames "settings.json" root)))
         (messages (list (list :role :user :text (make-string 400 :initial-element #\a))
                         (list :role :assistant :text (make-string 400 :initial-element #\b)
                               :reasoning nil :tool-calls nil)
                         (list :role :user :text (make-string 400 :initial-element #\c))
                         (list :role :assistant :text "recent answer"
                               :reasoning nil :tool-calls nil)
                         (list :role :user :text "latest question"))))
    (setf (settings-context-length settings) 1000
          (settings-compression settings) "auto"
          (settings-compression-threshold settings) 10
          (settings-compression-keep-turns settings) 1)
    (check-equal 100 (compression-threshold-tokens settings)
                 "compression threshold token calculation")
    (ok (compression-due-p settings "system prompt" messages)
        "compression due above threshold")
    (setf (settings-compression-threshold settings) 99)
    (ok (not (compression-due-p settings "system prompt" messages))
        "compression not due below threshold")
    (setf (settings-compression settings) "off")
    (ok (not (compression-due-p settings "system prompt" messages))
        "compression off disables threshold check")
    (setf (settings-compression settings) "on")
    (ok (compression-due-p settings "system prompt" messages)
        "compression on always compresses")
    (setf (settings-compression settings) "auto"
          (settings-compression-threshold settings) 10)
    (let ((groups (length (group-messages-by-turn messages)))
          (before (estimate-context-tokens "system prompt" messages)))
      (multiple-value-bind (new-messages compressed count before-tokens after-tokens)
          (compress-messages-for-context
           settings "system prompt" messages
           :summarize-fn (lambda (transcript)
                           (format nil "SUMMARY ~D chars" (length transcript)))
           :force t)
        (check-equal t compressed "compression runs when due")
        (check-equal (1- groups) count "older turns compressed count")
        (check-equal t (plist-value (first new-messages) :summary)
                     "summary message marked")
        (ok (search "SUMMARY " (plist-value (first new-messages) :text))
            "summary content inserted")
        (check-equal 2 (length (group-messages-by-turn new-messages))
                     "summary and recent turn grouped separately")
        (check-equal before before-tokens "tokens before reported")
        (ok (< after-tokens before) "compression reduces estimated tokens")))
    (setf (settings-compression settings) "off")
    (multiple-value-bind (unchanged compressed)
        (compress-messages-for-context
         settings "system prompt" messages
         :summarize-fn (lambda (transcript)
                         (declare (ignore transcript))
                         "SUMMARY"))
      (declare (ignore compressed))
      (check-equal messages unchanged "compression off keeps messages"))
    (setf (settings-compression settings) "auto"
          (settings-compression-keep-turns settings) 10)
    (multiple-value-bind (unchanged compressed)
        (compress-messages-for-context
         settings "system prompt" messages
         :summarize-fn (lambda (transcript)
                         (declare (ignore transcript))
                         "SUMMARY")
         :force t)
      (declare (ignore compressed))
      (check-equal messages unchanged "keeping all turns skips compression"))))

(defun queue-test-text (text)
  (dolist (character (coerce text 'list))
    (queue-input-char character)))

(defun ui-feature-tests (root)
  (format t "~%-- TUI skill summary, completion, styles, and hotkeys --~%")
  (let* ((settings (load-settings
                    :settings-path (merge-pathnames "ui-feature-settings.json" root)))
         (ui (make-ui settings :stream (make-string-output-stream))))
    ;; Skill summary line
    (let ((two (append (builtin-skills)
                       (list (make-skill :name "demo" :description "Demo"
                                         :body "" :path nil)))))
      (check-equal "skill0" (ui-skill-summary-line (builtin-skills))
                   "one skill shows its name")
      (check-equal "2 skills loaded" (ui-skill-summary-line two)
                   "multiple skills show loaded count"))
    ;; Completion arrow highlight
    (setf (ui-fullscreen-p ui) t
          (ui-width ui) 90
          (ui-height ui) 24
          (ui-input-active-p ui) t
          (ui-completion-enabled-p ui) t)
    (let* ((matches (completion-items-for-input "/se"))
           (first-item (first matches))
           (second-item (second matches)))
      (setf (ui-completion-matches ui) matches
            (ui-completion-cycle ui) matches
            (ui-completion-cycle-index ui) 1)
      (let ((lines (ui-completion-display-lines ui 90 5)))
        (ok (find-if (lambda (line)
                       (and (search "▸" line)
                            (search (completion-item-value second-item) line)))
                     lines)
            "completion arrow highlights selected subcommand")
        (ok (not (find-if (lambda (line)
                            (and (search "▸" line)
                                 (search (completion-item-value first-item) line)))
                          lines))
            "unselected completion has no arrow")))
    ;; Completion for new settings
    (let ((items (completion-items-for-input "/settings set currency ")))
      (ok (find "/settings set currency CNY" items
                :key #'completion-item-value :test #'string=)
          "currency completion options"))
    (let ((items (completion-items-for-input "/settings set dialog_style ")))
      (ok (find "/settings set dialog_style double" items
                :key #'completion-item-value :test #'string=)
          "dialog style completion options"))
    (setf (ui-input-active-p ui) nil
          (ui-completion-enabled-p ui) nil
          (ui-completion-matches ui) nil
          (ui-completion-cycle ui) nil)
    ;; Themed dialog box styles and header
    (dolist (theme *theme-names*)
      (setf (settings-theme settings) theme)
      (let ((palette (second (assoc theme *theme-palettes* :test #'string=))))
        (ok (assoc (getf palette :box-style) *dialog-box-styles* :test #'string=)
            (format nil "~A defines a valid dialog box style" theme))
        (check-equal (or (getf palette :header) (getf palette :welcome))
                     (ui-theme-style ui :header)
                     (format nil "~A defines header styling" theme))))
    (setf (settings-theme settings) "dracula")
    (check-equal "double" (ui-box-style-name ui)
                 "theme selects double dialog box style")
    (let ((lines (ui-box-lines ui :user "You" "hello" 40)))
      (ok (search "╔" (first lines)) "double dialog top corner")
      (ok (search "║" (second lines)) "double dialog side")
      (ok (search "╚" (car (last lines))) "double dialog bottom corner"))
    (setf (settings-dialog-style settings) "ascii")
    (check-equal "ascii" (ui-box-style-name ui)
                 "dialog_style setting overrides theme style")
    (let ((lines (ui-box-lines ui :assistant "AI" "hello" 40)))
      (ok (search "+" (first lines)) "ascii dialog top border")
      (ok (search "|" (second lines)) "ascii dialog side"))
    (setf (settings-dialog-style settings) "theme"
          (settings-theme settings) "nascence")
    (let* ((stream (make-string-output-stream))
           (banner-ui (make-ui settings :stream stream)))
      (setf (ui-color banner-ui) t)
      (ui-banner banner-ui (builtin-skills))
      (let ((output (get-output-stream-string stream)))
        (ok (search (format nil "~C[~Am~A"
                            #\Escape (ui-theme-style banner-ui :header)
                            +release-name+)
                    output)
            "Common Harness banner line uses theme header style")))
    (let* ((stream (make-string-output-stream))
           (render-ui (make-ui settings :stream stream)))
      (setf (ui-fullscreen-p render-ui) t
            (ui-color render-ui) t
            (ui-width render-ui) 100
            (ui-height render-ui) 12
            (ui-input-active-p render-ui) t)
      (ui-render render-ui)
      (let ((output (get-output-stream-string stream)))
        (ok (search (format nil "~C[~Am~A"
                            #\Escape (ui-theme-style render-ui :header)
                            +release-name+)
                    output)
            "fullscreen Common Harness line uses theme header style")))
    ;; Confirm popup selects with Up/Down
    (setf (ui-fullscreen-p ui) t
          (ui-raw-mode-p ui) t
          (ui-width ui) 80
          (ui-height ui) 24)
    (clear-pending-input)
    (queue-test-text (concatenate 'string (string #\Escape) "[A" (string #\Return)))
    (unwind-protect
        (check-equal t (ui-run-confirm-modal ui "Allow?")
                     "confirm popup switches with Up")
      (clear-pending-input))
    (clear-pending-input)
    (queue-test-text (concatenate 'string (string #\Escape) "[B" (string #\Return)))
    (unwind-protect
        (check-equal t (ui-run-confirm-modal ui "Allow?")
                     "confirm popup switches with Down")
      (clear-pending-input))
    (clear-pending-input)
    (queue-input-char #\Return)
    (unwind-protect
        (check-equal nil (ui-run-confirm-modal ui "Allow?")
                     "confirm popup default remains Deny")
      (clear-pending-input))
    ;; Vertical option lists use Up/Down and PgUp/PgDn
    (let ((options (loop for index below 12
                         collect (format nil "option ~D" index))))
      (clear-pending-input)
      (queue-test-text (concatenate 'string (string #\Escape) "[6~" (string #\Return)))
      (unwind-protect
          (check-equal 10 (ui-choose-list ui "Pick" "" options)
                       "PgDn moves ten rows in vertical options")
        (clear-pending-input))
      (clear-pending-input)
      (queue-test-text (concatenate 'string (string #\Escape) "[5~" (string #\Return)))
      (unwind-protect
          (check-equal 2 (ui-choose-list ui "Pick" "" options)
                       "PgUp wraps vertical option list")
        (clear-pending-input))
      (clear-pending-input)
      (queue-test-text (concatenate 'string (string #\Escape) "[A" (string #\Return)))
      (unwind-protect
          (check-equal 11 (ui-choose-list ui "Pick" "" options)
                       "Up wraps vertical option list")
        (clear-pending-input)))
    ;; Settings modal PgUp/PgDn
    (let ((calls nil))
      (let ((specs
              (loop for index below 12
                    collect (let ((key (format nil "spec-~D" index)))
                              (list :key key :label key :kind :boolean
                                    :description "test"
                                    :getter (lambda () "off")
                                    :setter (lambda (value)
                                              (push (cons key value) calls)))))))
        (clear-pending-input)
        (queue-test-text
         (concatenate 'string (string #\Escape) "[6~" (string #\Return)
                      (string #\Escape)))
        (unwind-protect
            (progn
              (ok (ui-run-settings-modal ui specs)
                  "settings modal reports change")
              (check-equal '(("spec-10" . "on")) calls
                           "PgDn navigates vertical settings list"))
          (clear-pending-input))))
    ;; Settings modal edit cancel and display
    (let ((applied nil))
      (let ((specs
              (list (list :key "name" :label "Name" :kind :string
                          :description "desc"
                          :getter (lambda () "")
                          :setter (lambda (value) (push value applied))))))
        (clear-pending-input)
        (queue-test-text
         (concatenate 'string (string #\Return) "x" (string #\Escape)
                      "z" (string #\Return) "new" (string #\Return)
                      (string #\Escape)))
        (unwind-protect
            (progn
              (ok (ui-run-settings-modal ui specs)
                  "settings modal edit commits after cancel")
              (check-equal '("new") applied
                           "escape cancels edit without closing popup"))
          (clear-pending-input))))
    (let* ((spec (list :key "name" :label "Name" :kind :string
                       :description "desc"
                       :getter (lambda () "")
                       :setter (lambda (value) (declare (ignore value)) nil)))
           (modal (make-ui-modal :kind :settings :title "Settings"
                                 :specs (list spec) :selected 0
                                 :editing-key "name" :edit-text "abc")))
      (let ((lines (ui-modal-render-lines ui modal 80 24)))
        (ok (find-if (lambda (line) (search "Editing: abc_" line)) lines)
            "settings modal renders editing text")))
    ;; Mouse wheel scrolling
    (let ((scroll-ui (make-ui settings :stream (make-string-output-stream))))
      (setf (ui-fullscreen-p scroll-ui) t
            (ui-raw-mode-p scroll-ui) t
            (ui-width scroll-ui) 80
            (ui-height scroll-ui) 10)
      (dotimes (index 30)
        (ui-append-entry scroll-ui :notice (format nil "scroll line ~D" index)))
      (clear-pending-input)
      (queue-test-text
       (concatenate 'string (string #\Escape) "[<64;1;1M" (string #\Return)))
      (unwind-protect
          (progn
            (ui-read-line scroll-ui :completion-enabled-p nil)
            (check-equal 3 (ui-scroll-offset scroll-ui)
                         "mouse wheel up scrolls conversation"))
        (clear-pending-input))
      (clear-pending-input)
      (queue-test-text
       (concatenate 'string (string #\Escape) "[<65;1;1M" (string #\Return)))
      (unwind-protect
          (progn
            (ui-read-line scroll-ui :completion-enabled-p nil)
            (check-equal 0 (ui-scroll-offset scroll-ui)
                         "mouse wheel down scrolls back to bottom"))
        (clear-pending-input))
      (clear-pending-input)
      (queue-test-text
       (concatenate 'string (string #\Escape) "[M"
                    (string (code-char (+ 32 64)))
                    (string (code-char 33))
                    (string (code-char 34))
                    (string #\Return)))
      (unwind-protect
          (progn
            (ui-read-line scroll-ui :completion-enabled-p nil)
            (check-equal 3 (ui-scroll-offset scroll-ui)
                         "X10 mouse wheel up scrolls conversation"))
        (clear-pending-input))
      (setf (ui-scroll-offset scroll-ui) 0)
      (clear-pending-input)
      (queue-test-text
       (concatenate 'string
                    (string #\Escape) "[<64;1;1M"
                    (string #\Escape) "[<64;1;1M"
                    (string #\Return)))
      (unwind-protect
          (progn
            (ui-read-line scroll-ui :completion-enabled-p nil)
            (check-equal 6 (ui-scroll-offset scroll-ui)
                         "adjacent mouse wheel events coalesce"))
        (clear-pending-input)))
    ;; Dialog box style closes every line and pads body rows
    (let* ((box-ui (make-ui settings :stream (make-string-output-stream)))
           (lines (ui-box-lines box-ui :user "User ❯" "hello" 40)))
      (ok (every (lambda (line) (= 40 (length (strip-ansi line)))) lines)
          "dialogue box lines have equal visible width")
      (ok (search (getf (ui-box-style box-ui) :vertical) (second lines))
          "dialogue box body has right border")
      (ok (search "hello" (second lines)) "dialogue box body rendered"))
    ;; Terminal title states and ASCII animation
    (let ((title-ui (make-ui settings :stream (make-string-output-stream))))
      (ui-set-title-state title-ui :idle)
      (check-equal ">_ Common Harness" (ui-terminal-title title-ui)
                   "idle terminal title")
      (ui-set-title-state title-ui :running)
      (ok (search ">_Common Harness | Initiate Agent Session..."
                  (ui-terminal-title title-ui))
          "running terminal title")
      (let ((first (ui-terminal-title title-ui)))
        (ui-animate-title title-ui)
        (ok (not (string= first (ui-terminal-title title-ui)))
            "terminal title ASCII animation advances"))
      (ui-set-title-state title-ui :done)
      (check-equal ">_Common Harness | Mission Accomplished."
                   (ui-terminal-title title-ui)
                   "done terminal title"))
    ;; Compact tool status lines and Ctrl+E expansion
    (let* ((tool-ui (make-ui settings :stream (make-string-output-stream)))
           (entry (make-ui-entry
                   :kind :tool
                   :text "mkdir workspace"
                   :meta (list :name "bash"
                               :summary "mkdir workspace"
                               :result nil
                               :success nil
                               :elapsed nil))))
      (setf (ui-thinking-expanded tool-ui) nil)
      (let ((lines (ui-tool-entry-lines tool-ui entry 80)))
        (ok (find-if (lambda (line)
                       (search "Executing: mkdir workspace" line))
                     lines)
            "running command compact display"))
      (setf (ui-entry-meta entry)
            (list :name "bash" :summary "mkdir workspace"
                  :arguments "{\"command\":\"mkdir workspace\"}"
                  :result "ok" :success t :elapsed 0.12d0))
      (let ((lines (ui-tool-entry-lines tool-ui entry 80)))
        (ok (find-if (lambda (line) (search "OK, 0.12s" line)) lines)
            "successful command compact display")
        (ok (find-if (lambda (line)
                       (search "Executing: mkdir workspace" line))
                     lines)
            "successful command keeps command text"))
      (setf (ui-entry-meta entry)
            (list :name "bash" :summary "mkdir workspace"
                  :arguments "{\"command\":\"mkdir workspace\"}"
                  :result "boom" :success nil :elapsed 0.34d0))
      (ok (find-if (lambda (line) (search "FAILED, 0.34s" line))
                   (ui-tool-entry-lines tool-ui entry 80))
          "failed command compact display")
      (setf (ui-thinking-expanded tool-ui) t)
      (ok (find-if (lambda (line) (search "args:" line))
                   (ui-tool-entry-lines tool-ui entry 80))
          "Ctrl+E expands tool detail"))
    ;; Plan markdown entry and TODO sidebar
    (let* ((plan-ui (make-ui settings :stream (make-string-output-stream))))
      (setf (ui-fullscreen-p plan-ui) t
            (ui-width plan-ui) 100
            (ui-height plan-ui) 28)
      (ui-set-plan
       plan-ui
       (format nil "# Ship It~%~%1. Verify tests.")
       (list (list :content "done task" :status "completed")
             (list :content "active task" :status "in_progress")
             (list :content "pending task" :status "pending"))
       :path "PLAN.md")
      (let ((output (get-output-stream-string (ui-stream plan-ui))))
        (ok (search "Plan · PLAN.md" output) "plan markdown box rendered")
        (ok (search "TODOs 1/3" output) "TODO sidebar shows completion count")
        (ok (search "~done task~" output)
            "completed TODO rendered wrapped in tildes")
        (ok (search "▸ active task" output) "active TODO rendered")
        (ok (search "○ pending task" output) "pending TODO rendered"))
      (ui-clear-plan plan-ui)
      (ok (null (ui-plan-todos plan-ui)) "plan cleared"))
    ;; Skill manager popup supports delete and load from path
    (let* ((modal-ui (make-ui settings :stream (make-string-output-stream)))
           (managed-dir (merge-pathnames "managed-skills-unit/" root))
           (managed-path (merge-pathnames "managed-one/SKILL.md" managed-dir))
           (skills (list (make-skill :name "skill0"
                                     :description "Built in"
                                     :body ""
                                     :path nil)
                         (make-skill :name "managed-one"
                                     :description "Managed skill"
                                     :body ""
                                     :path managed-path)))
           (deleted '())
           (installed '())
           (reloads 0)
           (reload-fn (lambda ()
                        (incf reloads)
                        skills)))
      (setf (ui-fullscreen-p modal-ui) t
            (ui-raw-mode-p modal-ui) t
            (ui-width modal-ui) 100
            (ui-height modal-ui) 30)
      (clear-pending-input)
      (queue-test-text
       (concatenate 'string (string #\Escape) "[B" "d" (string #\Escape)))
      (unwind-protect
          (ui-run-skills-modal
           modal-ui skills
           :managed-dir managed-dir
           :reload-fn reload-fn
           :delete-fn (lambda (skill) (push (skill-name skill) deleted))
           :install-fn (lambda (path) (push path installed) (first skills)))
        (clear-pending-input))
      (check-equal '("managed-one") deleted
                   "skills popup deletes selected managed skill")
      (ok (plusp reloads) "skills popup reloads after action")
      (let ((output (get-output-stream-string (ui-stream modal-ui))))
        (ok (search "[managed]" output) "skills popup labels managed source"))
      (clear-pending-input)
      (queue-test-text
       (concatenate 'string "a" "extra-skill-path"
                    (string #\Return) (string #\Escape)))
      (unwind-protect
          (ui-run-skills-modal
           modal-ui skills
           :managed-dir managed-dir
           :reload-fn reload-fn
           :delete-fn (lambda (skill) (declare (ignore skill)))
           :install-fn (lambda (path) (push path installed) (first skills)))
        (clear-pending-input))
      (check-equal '("extra-skill-path") installed
                   "skills popup loads skill from path"))))

(defun ui-new-feature-tests (root)
  (format t "~%-- Compute speed, ask_user, settings actions, agents, and info bar --~%")
  (let* ((settings-path (merge-pathnames "new-feature-settings.json" root))
         (settings (load-settings :settings-path settings-path))
         (ui (make-ui settings :stream (make-string-output-stream)))
         (switched nil))
    ;; Compute speed option replaces separate fast/ultrafast booleans
    (let* ((runtime (make-runtime :settings settings :ui ui
                                  :cli (make-cli :skills-dirs '())
                                  :system "" :messages nil))
           (specs (runtime-setting-specs runtime))
           (speed (find "compute_speed" specs
                        :key (lambda (spec) (getf spec :key))
                        :test #'string=)))
      (ok speed "settings popup exposes compute_speed")
      (check-equal '("standard" "fast" "ultrafast") (getf speed :options)
                   "compute_speed lists standard, fast, ultrafast")
      (ok (null (find "fast_mode" specs
                      :key (lambda (spec) (getf spec :key))
                      :test #'string=))
          "settings popup merges fast_mode into compute_speed")
      (ok (null (find "ultrafast_mode" specs
                      :key (lambda (spec) (getf spec :key))
                      :test #'string=))
          "settings popup merges ultrafast_mode into compute_speed")
      (check-equal :action
                   (getf (find "provider" specs
                               :key (lambda (spec) (getf spec :key))
                               :test #'string=)
                         :kind)
                   "provider settings row opens a chooser action")
      (check-equal :action
                   (getf (find "model" specs
                               :key (lambda (spec) (getf spec :key))
                               :test #'string=)
                         :kind)
                   "model settings row opens a chooser action"))
    (let ((items (completion-items-for-input "/settings set compute_speed ")))
      (ok (find "/settings set compute_speed fast" items
                :key #'completion-item-value :test #'string=)
          "compute_speed completion offers fast"))
    (let* ((path (merge-pathnames "compute-speed-settings.json" root))
           (speed-settings (load-settings :settings-path path)))
      (check-equal "fast" (set-settings-option speed-settings "compute_speed" "fast")
                   "set compute_speed option")
      (check-equal "fast" (settings-speed-label speed-settings)
                   "compute_speed updates speed label")
      (let ((reloaded (load-settings :settings-path path)))
        (check-equal "fast" (settings-speed-label reloaded)
                     "compute_speed persisted")
        (ok (search "compute_speed: fast" (settings-description reloaded))
            "settings description shows compute_speed")))
    ;; Role-specific boxes and bright assistant palette
    (setf (settings-dialog-style settings) "theme"
          (settings-theme settings) "nascence")
    (let ((thinking-lines (ui-box-lines ui :thinking "thinking" "deep" 40))
          (tool-lines (ui-box-lines ui :tool "Executing" "cmd" 40))
          (assistant-lines (ui-box-lines ui :assistant "Assistant" "answer" 40)))
      (ok (search "+" (first thinking-lines))
          "thinking uses ASCII box by default")
      (ok (search "+" (first tool-lines))
          "executing uses ASCII box by default")
      (ok (search "╭" (first assistant-lines))
          "assistant uses rounded box by default"))
    (let ((palette (second (assoc "nascence" *theme-palettes* :test #'string=))))
      (ok (search "1;" (getf palette :assistant))
          "assistant palette style is bold")
      (ok (getf palette :background)
          "theme defines settings background color"))
    ;; Visual line cache
    (let ((cache-ui (make-ui settings :stream (make-string-output-stream))))
      (ui-append-entry cache-ui :user "cache me")
      (let ((first-lines (ui-visual-lines cache-ui 80)))
        (ok (eq first-lines (ui-visual-lines cache-ui 80))
            "visual lines are cached")
        (ui-append-entry cache-ui :assistant "more")
        (ok (not (eq first-lines (ui-visual-lines cache-ui 80)))
            "new entries invalidate visual cache")))
    ;; Ask-user modal: select options with Up/Down, custom input, secret input
    (setf (ui-fullscreen-p ui) t
          (ui-raw-mode-p ui) t
          (ui-width ui) 80
          (ui-height ui) 24)
    (clear-pending-input)
    (queue-test-text
     (concatenate 'string (string #\Escape) "[B" (string #\Return)))
    (unwind-protect
        (check-equal "reject"
                     (ui-ask-user ui "Proceed?"
                                  :options '("approve" "reject"))
                     "ask_user selects options with Up/Down")
      (clear-pending-input))
    (clear-pending-input)
    (queue-test-text
     (concatenate 'string (string #\Escape) "[B"
                  (string #\Escape) "[B" (string #\Return)
                  "custom" (string #\Return)))
    (unwind-protect
        (check-equal "custom"
                     (ui-ask-user ui "Decision?"
                                  :options '("yes" "no") :allow-custom t)
                     "ask_user accepts a custom answer")
      (clear-pending-input))
    (clear-pending-input)
    (queue-test-text (format nil "secretpw~C" #\Return))
    (unwind-protect
        (check-equal "secretpw"
                     (ui-ask-user ui "Password?" :secret t)
                     "ask_user secret text input")
      (clear-pending-input))
    (let ((modal (make-ui-modal :kind :ask :title "Input Required"
                                :message "Password?" :items nil
                                :editing-key "answer" :edit-text "hunter2"
                                :secret t :dock :bottom)))
      (let ((text (format nil "~{~A~%~}"
                          (ui-modal-render-lines ui modal 80 24))))
        (ok (search "*******_" text) "secret ask modal masks input")
        (ok (not (search "hunter2" text)) "secret ask modal hides plaintext")))
    (let* ((tool-context (make-tool-context :settings settings :skills nil :ui ui)))
      (clear-pending-input)
      (queue-input-char #\Return)
      (unwind-protect
          (multiple-value-bind (answer success)
              (tool-ask-user (jobj "question" "Choose?"
                                   "options" (jarr "alpha" "beta")
                                   "allow_custom" :false)
                             tool-context)
            (ok (and success (string= answer "alpha"))
                "ask_user tool returns selected option"))
        (clear-pending-input)))
    ;; Bottom-docked modals and always allow
    (let* ((ask-modal (make-ui-modal :kind :ask :title "Input Required"
                                     :message "Pick" :items '("a" "b")
                                     :selected 0 :dock :bottom :allow-custom nil))
           (rows (loop repeat 10 collect "body row"))
           (modal-lines (ui-modal-render-lines ui ask-modal 40 10))
           (overlaid (ui-overlay-lines ui rows modal-lines 40 ask-modal))
           (start (- 10 (length modal-lines)))
           (placed (with-output-to-string (out)
                     (dolist (line (subseq overlaid start))
                       (write-string (strip-ansi line) out)
                       (terpri out)))))
      (ok (and (equal "body row" (strip-ansi (first overlaid)))
               (search "Pick" placed))
          "ask modal docks at the bottom"))
    (let* ((confirm-modal (make-ui-modal
                           :kind :confirm :title "Permissions Required"
                           :message "Allow write_file?" :items '("Allow" "Deny")
                           :selected 1 :dock :bottom :allow-always t))
           (rows (loop repeat 10 collect "body row"))
           (modal-lines (ui-modal-render-lines ui confirm-modal 60 10))
           (overlaid (ui-overlay-lines ui rows modal-lines 60 confirm-modal))
           (start (- 10 (length modal-lines)))
           (text (with-output-to-string (out)
                   (dolist (line overlaid)
                     (write-string (strip-ansi line) out)
                     (terpri out)))))
      (ok (search "Permissions Required" (strip-ansi (nth start overlaid)))
          "permission modal docks at the bottom")
      (ok (search "a always allow" text)
          "permission modal advertises always allow"))
    (clear-pending-input)
    (queue-input-char #\a)
    (unwind-protect
        (check-equal :always-allow
                     (ui-run-confirm-modal ui "Allow?" :return-always t :dock t)
                     "permission modal returns always allow")
      (clear-pending-input))
    (set-settings-option settings "permission_mode" "ask")
    (multiple-value-bind (allowed denial always)
        (tool-permission-check
         settings "write_file" "a.txt"
         (lambda (prompt) (declare (ignore prompt)) nil)
         :arguments-json "{\"path\":\"a.txt\"}"
         :session-allowed-fn (lambda (name) (string= name "write_file")))
      (declare (ignore always))
      (ok (and allowed (null denial))
          "session always-allow bypasses permission prompt"))
    (multiple-value-bind (allowed denial always)
        (tool-permission-check
         settings "write_file" "a.txt"
         (lambda (prompt) (declare (ignore prompt)) :always-allow)
         :arguments-json "{\"path\":\"a.txt\"}")
      (ok (and allowed (null denial) always)
          "always-allow confirmation reports always-allowed"))
    (let ((runtime (make-runtime :settings settings :ui ui
                                 :cli (make-cli :skills-dirs '())
                                 :system "" :messages nil
                                 :dialogs (list (new-dialog "dialog 1"))
                                 :current-dialog-index 0)))
      (setf (runtime-always-allowed runtime) '("write_file"))
      (handle-command runtime "/new")
      (ok (null (runtime-always-allowed runtime))
          "new conversation clears always-allow")
      (setf (runtime-always-allowed runtime) '("bash"))
      (handle-command runtime "/clean")
      (ok (null (runtime-always-allowed runtime))
          "cleaning conversation clears always-allow"))
    ;; Settings actions require confirmation before changing model/provider
    (let* ((fetched '("model-a" "model-b"))
           (*provider-model-fetcher*
             (lambda (provider &key idle-timeout)
               (declare (ignore provider idle-timeout))
               fetched))
           (runtime (make-runtime :settings settings :ui ui
                                  :cli (make-cli :skills-dirs '())
                                  :system "" :messages nil)))
      (select-settings-model settings "model-a")
      (clear-pending-input)
      (queue-test-text (concatenate 'string (string #\Return) "n"))
      (unwind-protect
          (progn
            (settings-choose-model-action runtime)
            (check-equal "model-a" (settings-model settings)
                         "cancelled model change keeps displayed model"))
        (clear-pending-input))
      (clear-pending-input)
      (queue-test-text
       (concatenate 'string (string #\Escape) "[B" (string #\Return) "y"))
      (unwind-protect
          (progn
            (settings-choose-model-action runtime)
            (check-equal "model-b" (settings-model settings)
                         "confirmed model change applies selected index"))
        (clear-pending-input))
      (select-settings-model settings "model-a")
      (let* ((names (settings-provider-names settings))
             (target (or (position "openai" names :test #'string=) 0))
             (current-index (or (position (settings-provider-name settings) names
                                          :test #'string=)
                                0))
             (steps (mod (- target current-index) (length names))))
        (clear-pending-input)
        (queue-test-text
         (concatenate
          'string
          (apply #'concat
                 (loop repeat steps
                       collect (format nil "~C[B" #\Escape)))
          (string #\Return) "y" (string #\Return)))
        (unwind-protect
            (progn
              (settings-choose-provider-action runtime)
              (check-equal "openai" (settings-provider-name settings)
                           "confirmed provider change switches provider")
              (check-equal "model-a" (settings-model settings)
                           "provider change selects model from index"))
          (clear-pending-input)))
      (let ((custom-settings (load-settings
                              :settings-path
                              (merge-pathnames "provider-cancel-settings.json" root))))
        (let ((runtime2 (make-runtime :settings custom-settings :ui ui
                                      :cli (make-cli :skills-dirs '())
                                      :system "" :messages nil)))
          (clear-pending-input)
          (queue-test-text
           (concatenate
            'string
            (apply #'concat
                   (loop repeat 1 collect (format nil "~C[B" #\Escape)))
            (string #\Return) "n"))
          (unwind-protect
              (progn
                (settings-choose-provider-action runtime2)
                (check-equal "deepseek" (settings-provider-name custom-settings)
                             "cancelled provider change keeps displayed provider"))
            (clear-pending-input)))))
    ;; Settings modal action kind
    (let ((actions '()))
      (let ((specs (list (list :key "act" :label "Act" :kind :action
                               :description "run action"
                               :getter (lambda () "x")
                               :action (lambda () (push "ran" actions))))))
        (clear-pending-input)
        (queue-input-char #\Return)
        (queue-input-char #\Escape)
        (unwind-protect
            (progn
              (ui-run-settings-modal ui specs)
              (check-equal '("ran") actions "settings action runs on Enter"))
          (clear-pending-input))))
    ;; Settings popup background and dimmed backdrop
    (let* ((stream (make-string-output-stream))
           (panel-ui (make-ui settings :stream stream)))
      (setf (ui-fullscreen-p panel-ui) t
            (ui-color panel-ui) t
            (ui-width panel-ui) 70
            (ui-height panel-ui) 20
            (ui-modal panel-ui)
            (make-ui-modal
             :kind :settings :title "Settings"
             :selected 0 :scroll 0
             :specs (list (list :key "theme" :label "Theme" :kind :choice
                                :description "theme"
                                :options '("nascence" "ocean")
                                :getter (lambda () "nascence")
                                :setter (lambda (value)
                                          (declare (ignore value)))))))
      (ui-render panel-ui)
      (let ((output (get-output-stream-string stream)))
        (ok (search (format nil "~C[~Am" #\Escape
                            (ui-theme-style panel-ui :background))
                    output)
            "settings popup renders background color")
        (ok (search (format nil "~C[2m" #\Escape) output)
            "settings popup dims background content")))
    ;; Bottom-left agent strip and Shift+Tab cycling
    (let ((bar-ui (make-ui settings :stream (make-string-output-stream))))
      (setf (ui-env-info bar-ui)
            "main · 2 commits · 1 to push | node 22.1.0")
      (let* ((line (strip-ansi (ui-info-bar-render bar-ui 110)))
             (env "main · 2 commits · 1 to push | node 22.1.0")
             (tail (subseq line (max 0 (- (length line) (length env))))))
        (ok (search "current: expert" line)
            "bottom-left shows compact current agent")
        (ok (not (search "planner" line))
            "bottom-left no longer lists every agent")
        (ok (not (search "general" line))
            "bottom-left omits other built-in agents")
        (ok (search "main · 2 commits · 1 to push" line)
            "bottom-right shows git summary")
        (ok (search "node 22.1.0" line)
            "bottom-right shows project toolchain versions")
        (check-equal env tail "toolchain info is right-aligned")
        (check-equal 110 (length line)
                     "info bar fills the terminal width")))
    (setf (settings-agent settings)
          (lookup-agent (settings-agents settings) "expert"))
    (setf (ui-agent-change-fn ui)
          (lambda (agent)
            (setf switched (agent-profile-name agent))))
    (clear-pending-input)
    (queue-test-text
     (concatenate 'string (string #\Escape) "[Z" (string #\Escape)))
    (unwind-protect
        (ui-read-line ui :completion-enabled-p nil)
      (clear-pending-input))
    (check-equal "planner" (agent-profile-name (settings-agent settings))
                 "Shift+Tab switches to the next built-in agent")
    (check-equal "planner" switched "agent change callback invoked")
    ;; Version parsing for toolchain probes
    (check-equal "22.1.0" (ui-extract-version-number "v22.1.0")
                 "node version parsed")
    (check-equal "21.0.1"
                 (ui-extract-version-number "openjdk version \"21.0.1\" 2026-01-20")
                 "java version parsed")
    (check-equal "1.22.0"
                 (ui-extract-version-number "go version go1.22.0 windows/amd64")
                 "go version parsed")
    (check-equal nil (ui-extract-version-number "no version here")
                 "missing version returns nil")))

(defun patch2-tests (root)
  (format t "~%-- Bang cd, output cleanup, project languages, clipboard, and diffs --~%")
  ;; Command output normalization
  (check-equal (format nil "    Directory: C:\\work~%~%Mode Name~%~A"
                       "d----- a.md")
               (normalize-command-output
                (format nil "~C~C~C~C    Directory: C:\\work   ~C~C~C~C~C~CMode Name~C~Cd----- a.md   ~C~C"
                        #\Return #\Newline #\Return #\Newline
                        #\Return #\Newline #\Return #\Newline #\Return #\Newline
                        #\Return #\Newline #\Return #\Newline))
               "normalize command output strips trailing spaces and extra blanks")
  ;; cd parsing
  (multiple-value-bind (target remainder matched)
      (parse-leading-cd-command "cd \"My Dir\" && echo ok")
    (ok matched "cd chain parsed")
    (check-equal "My Dir" target "cd quoted target")
    (check-equal "echo ok" remainder "cd chain remainder"))
  (multiple-value-bind (target remainder matched)
      (parse-leading-cd-command "Set-Location -Path ../next; pwd")
    (ok matched "Set-Location parsed")
    (check-equal "../next" target "Set-Location target")
    (check-equal "pwd" remainder "Set-Location remainder"))
  (multiple-value-bind (target remainder matched)
      (parse-leading-cd-command "cd")
    (ok matched "bare cd parsed")
    (check-equal "" target "bare cd targets home")
    (check-equal "" remainder "bare cd has no remainder"))
  (multiple-value-bind (target remainder matched)
      (parse-leading-cd-command "echo hello")
    (declare (ignore target remainder))
    (ok (not matched) "non-cd command not matched"))
  ;; Workspace switching
  (let* ((work (merge-pathnames "cd-work/" root))
         (sub (merge-pathnames "sub/" work))
         (original (uiop:getcwd))
         (ui (make-ui (load-settings
                       :settings-path (merge-pathnames "cd-settings.json" root))
                      :stream (make-string-output-stream)))
         (runtime (make-runtime :settings (ui-settings ui) :ui ui
                                :cli (make-cli :skills-dirs '())
                                :system "" :messages nil)))
    (ensure-directories-exist sub)
    (unwind-protect
         (progn
           (let ((before (find-package "SB-POSIX")))
             (change-process-directory work)
             (ok (eq before (find-package "SB-POSIX"))
                 "workspace change does not require SB-POSIX")
             (run-bang-command runtime "!cd sub")
             (ok (eq before (find-package "SB-POSIX"))
                 "!cd does not require SB-POSIX"))
           (ok (equal (canonical-path-key sub)
                      (canonical-path-key (uiop:getcwd)))
               "!cd changes harness workspace")
           (run-bang-command runtime "!cd -")
           (ok (equal (canonical-path-key work)
                      (canonical-path-key (uiop:getcwd)))
               "!cd - returns to previous workspace"))
      (change-process-directory original)))
  ;; Project language detection
  (let* ((node-go (merge-pathnames "proj-node-go/" root))
         (python (merge-pathnames "proj-python/" root))
         (flutter (merge-pathnames "proj-flutter/" root))
         (dart (merge-pathnames "proj-dart/" root))
         (matlab (merge-pathnames "proj-matlab/" root))
         (empty (merge-pathnames "proj-empty/" root)))
    (ensure-directories-exist node-go)
    (ensure-directories-exist python)
    (ensure-directories-exist flutter)
    (ensure-directories-exist dart)
    (ensure-directories-exist matlab)
    (ensure-directories-exist empty)
    (with-open-file (stream (merge-pathnames "package.json" node-go)
                            :direction :output :if-exists :supersede)
      (write-string "{}" stream))
    (with-open-file (stream (merge-pathnames "go.mod" node-go)
                            :direction :output :if-exists :supersede)
      (write-string "module x" stream))
    (with-open-file (stream (merge-pathnames "main.py" python)
                            :direction :output :if-exists :supersede)
      (write-string "print(1)" stream))
    (with-open-file (stream (merge-pathnames "pubspec.yaml" flutter)
                            :direction :output :if-exists :supersede)
      (write-string (format nil "dependencies:~%  flutter:~%    sdk: flutter") stream))
    (with-open-file (stream (merge-pathnames "pubspec.yaml" dart)
                            :direction :output :if-exists :supersede)
      (write-string "name: pure_dart" stream))
    (with-open-file (stream (merge-pathnames "plot.m" matlab)
                            :direction :output :if-exists :supersede)
      (write-string "x = 1;" stream))
    (check-equal '("node" "go") (ui-detect-project-languages node-go)
                 "detects node and go projects")
    (check-equal '("python") (ui-detect-project-languages python)
                 "detects python project")
    (check-equal '("flutter") (ui-detect-project-languages flutter)
                 "detects flutter project")
    (check-equal '("dart") (ui-detect-project-languages dart)
                 "detects dart project")
    (check-equal '("matlab") (ui-detect-project-languages matlab)
                 "detects matlab project")
    (ok (null (ui-detect-project-languages empty))
        "empty project reports no language environment"))
  ;; Shell output rendering without wrapped blank rows
  (let* ((settings (load-settings :settings-path (merge-pathnames "shell-format.json" root)))
         (ui (make-ui settings :stream (make-string-output-stream))))
    (setf (ui-fullscreen-p ui) t (ui-width ui) 60 (ui-height ui) 24)
    (ui-shell-result ui
                     (format nil "    Directory: C:\\x~C~C~C~CMode  Name~C~C----  ----~C~Cd-----  a.txt~C~C-a---- b.txt~C~C"
                             #\Return #\Newline #\Return #\Newline
                             #\Return #\Newline #\Return #\Newline
                             #\Return #\Newline #\Return #\Newline)
                     0 nil nil)
    (let* ((lines (mapcar #'strip-ansi (ui-feedback-visual-lines ui 60)))
           (row-hits (remove-if-not (lambda (line)
                                      (or (search "d-----" line)
                                          (search "-a----" line)))
                                    lines)))
      (check-equal 2 (length row-hits)
                   "shell table rows rendered once")
      (ok (not (find-if (lambda (line)
                          (and (search "d-----" line)
                               (search "-a----" line)))
                        lines))
          "shell table rows are not collapsed into one line")
      (ok (not (find-if (lambda (line) (search "... [truncated]" line))
                        lines))
          "shell output does not wrap trailing padding into blank rows")))
  ;; Slash commands produce compact lines without double blank runs
  (let* ((settings (load-settings :settings-path (merge-pathnames "slash-format.json" root)))
         (ui (make-ui settings :stream (make-string-output-stream)))
         (runtime (make-runtime :settings settings :ui ui
                                :cli (make-cli :skills-dirs '())
                                :system "" :messages nil
                                :dialogs (list (new-dialog "dialog 1"))
                                :current-dialog-index 0)))
    (setf (ui-fullscreen-p ui) t (ui-raw-mode-p ui) nil
          (ui-width ui) 100 (ui-height ui) 30)
    (dolist (command '("/help" "/settings show" "/provider" "/model"
                       "/agents" "/thinking" "/capabilities" "/context"
                       "/permissions" "/identity" "/skills" "/sessions"
                       "/copyright"))
      (setf (ui-feedback ui) (make-array 0 :adjustable t :fill-pointer 0))
      (ignore-errors (handle-command runtime command))
      (let* ((lines (mapcar #'strip-ansi (ui-feedback-visual-lines ui 100)))
             (double-blank
               (loop for tail on lines
                     thereis (and (rest tail)
                                  (string-empty-p (first tail))
                                  (string-empty-p (second tail))))))
        (ok (not double-blank)
            (format nil "~A has no doubled blank lines" command))
        (ok (not (find-if (lambda (line)
                            (let ((trimmed (string-right-trim
                                            '(#\Space #\Tab) line)))
                              (and (plusp (length line))
                                   (> (length line) (length trimmed)))))
                          lines))
            (format nil "~A has no trailing spaces" command)))))
  ;; Clipboard, mouse selection, Ctrl+C/Ctrl+V, bracket paste
  (let* ((settings (load-settings :settings-path (merge-pathnames "clipboard.json" root)))
         (stream (make-string-output-stream))
         (ui (make-ui settings :stream stream))
         (captured nil)
         (*clipboard-getter* (lambda () "pasted text"))
         (*clipboard-setter* (lambda (text) (setf captured text) t)))
    (setf (ui-fullscreen-p ui) t (ui-raw-mode-p ui) t
          (ui-width ui) 80 (ui-height ui) 24)
    (ui-user-message ui "hello world")
    (ui-render ui)
    (let ((row nil)
          (col nil))
      (loop for index below (length (ui-rendered-rows ui))
            while (null row)
            do (let ((position (search "hello world"
                                       (aref (ui-rendered-rows ui) index))))
                 (when position
                   (setf row index col position))))
      (ok row "selection test row located")
      (when row
        (ui-handle-mouse-event ui (list :mouse-down (1+ col) (1+ row)))
        (ui-handle-mouse-event ui (list :mouse-drag (+ col 11) (1+ row)))
        (ui-handle-mouse-event ui (list :mouse-up (+ col 11) (1+ row)))
        (check-equal "hello world" captured
                     "mouse drag selects and copies transcript text")
        (get-output-stream-string stream)
        (ui-render ui)
        (let ((highlight-output (get-output-stream-string stream)))
          (ok (search (format nil "~C[7m" #\Escape) highlight-output)
              "selection is reverse-video highlighted"))))
    ;; Ctrl+V paste then Enter
    (setf captured nil)
    (clear-pending-input)
    (queue-input-char (code-char 22))
    (queue-input-char #\Return)
    (unwind-protect
        (check-equal "pasted text" (ui-read-line ui)
                     "Ctrl+V pastes clipboard into input")
      (clear-pending-input))
    ;; Ctrl+C copies the input without clearing it
    (setf captured nil)
    (clear-pending-input)
    (queue-input-char #\a)
    (queue-input-char #\b)
    (queue-input-char #\c)
    (queue-input-char (code-char 3))
    (queue-input-char #\Return)
    (unwind-protect
        (progn
          (check-equal "abc" (ui-read-line ui)
                       "Ctrl+C keeps the input text")
          (check-equal "abc" captured "Ctrl+C copies input text"))
      (clear-pending-input))
    ;; Ctrl+C copies last message when input is empty
    (setf captured nil)
    (ui-append-entry ui :assistant "final assistant answer")
    (clear-pending-input)
    (queue-input-char (code-char 3))
    (queue-input-char #\Return)
    (unwind-protect
        (progn
          (check-equal "" (ui-read-line ui) "Ctrl+C with empty input")
          (check-equal "final assistant answer" captured
                       "Ctrl+C copies last transcript message"))
      (clear-pending-input))
    ;; Bracketed paste
    (clear-pending-input)
    (queue-test-text
     (concatenate 'string
                  (string #\Escape) "[200~bracket paste"
                  (string #\Escape) "[201~" (string #\Return)))
    (unwind-protect
        (check-equal "bracket paste" (ui-read-line ui)
                     "bracketed paste inserts text")
      (clear-pending-input))
    ;; Right-click paste into input
    (clear-pending-input)
    (unwind-protect
        (progn
          (setf (ui-input-active-p ui) t (ui-input ui) "")
          (ui-handle-mouse-event ui (list :right-click 1 1))
          (check-equal "pasted text" (ui-input ui)
                       "right-click pastes clipboard into input"))
      (setf (ui-input-active-p ui) nil)
      (clear-pending-input))
    ;; Modal prompt supports Ctrl+V
    (clear-pending-input)
    (queue-input-char (code-char 22))
    (queue-input-char #\Return)
    (unwind-protect
        (check-equal "pasted text"
                     (ui-prompt-text ui "Title" "Value")
                     "Ctrl+V pastes in modal prompt")
      (clear-pending-input))
    ;; Bracket paste parser
    (check-equal "hello"
                 (ui-read-bracketed-paste
                  (let ((ui2 (make-ui settings :stream (make-string-output-stream))))
                    (queue-test-text "hello")
                    (queue-test-text
                     (concatenate 'string (string #\Escape) "[201~"))
                    ui2))
                 "bracketed paste reader collects text")
    (clear-pending-input))
  ;; Diff metadata for write_file/edit_file and diff UI
  (let* ((settings (load-settings :settings-path (merge-pathnames "diff-ui.json" root)))
         (ui (make-ui settings :stream (make-string-output-stream)))
         (context (make-tool-context :settings settings :skills nil :ui ui))
         (file (merge-pathnames "diff-sample.txt" root))
         (tool (find-tool "write_file"))
         (edit-tool (find-tool "edit_file")))
    (setf (ui-fullscreen-p ui) t (ui-width ui) 72 (ui-color ui) t)
    (ignore-errors (delete-file file))
    (multiple-value-bind (result success warning metadata)
        (execute-tool tool
                      (encode-json (jobj "path" (uiop:native-namestring file)
                                         "content" (format nil "line1~%line2~%line3~%")))
                      context)
      (declare (ignore result warning))
      (ok success "write_file diff setup succeeds")
      (let ((diff (getf metadata :diff)))
        (ok (find-if (lambda (line) (search "--- /dev/null" line))
                     (getf diff :lines))
            "created file diff has /dev/null header")
        (ok (find-if (lambda (line) (string= "+line1" line))
                     (getf diff :lines))
            "created file diff shows inserted lines")
        (check-equal "+3 -0" (getf diff :stats)
                     "created file diff stats")))
    (multiple-value-bind (result success warning metadata)
        (execute-tool edit-tool
                      (encode-json (jobj "path" (uiop:native-namestring file)
                                         "old_string" "line2"
                                         "new_string" "line2 changed"))
                      context)
      (declare (ignore result warning))
      (ok success "edit_file diff setup succeeds")
      (let* ((diff (getf metadata :diff))
             (lines (getf diff :lines)))
        (check-equal "+1 -1" (getf diff :stats)
                     "edited file diff stats")
        (ok (find-if (lambda (line) (string= "-line2" line)) lines)
            "edited file diff shows deletion")
        (ok (find-if (lambda (line) (string= "+line2 changed" line)) lines)
            "edited file diff shows insertion")
        (let ((entry (make-ui-entry
                      :kind :tool :text "diff-sample.txt"
                      :meta (list :name "edit_file"
                                  :summary "diff-sample.txt"
                                  :success t :elapsed 0.1
                                  :diff diff))))
          (setf (ui-thinking-expanded ui) t)
          (let* ((rendered (ui-tool-entry-lines ui entry 72))
                 (plain (format nil "~{~A~%~}" (mapcar #'strip-ansi rendered)))
                 (colored (format nil "~{~A~}" rendered)))
            (ok (search "edit_file · diff-sample.txt  +1 -1" plain)
                "tool diff header shows file and stats")
            (ok (search "-line2" plain)
                "tool diff box shows deletion line")
            (ok (search "+line2 changed" plain)
                "tool diff box shows insertion line")
            (ok (search (format nil "~C[~Am" #\Escape
                                (ui-theme-style ui :error))
                        colored)
                "deletion is painted with error color")
            (ok (search (format nil "~C[~Am" #\Escape
                                (ui-theme-style ui :success))
                        colored)
                "insertion is painted with success color")
            (setf (ui-thinking-expanded ui) nil)
            (let ((collapsed (format nil "~{~A~%~}"
                                     (mapcar #'strip-ansi
                                             (ui-tool-entry-lines ui entry 72)))))
              (ok (search "+1 -1" collapsed)
                  "collapsed tool row keeps diff stats")))))))
  ;; Native Windows clipboard roundtrip (restores previous text)
  #+win32
  (let ((old (windows-clipboard-get-text)))
    (unwind-protect
         (progn
           (ok (windows-clipboard-set-text "clip-中文-😀")
               "Windows clipboard set succeeds")
           (check-equal "clip-中文-😀" (windows-clipboard-get-text)
                        "Windows clipboard roundtrips unicode"))
      (when old (ignore-errors (windows-clipboard-set-text old))))))

(defun write-session-updated (settings name timestamp)
  (let* ((path (session-file-path settings name))
         (document (read-session-document path)))
    (setf (gethash "updated" document) timestamp)
    (write-settings-file path document)))

(defun timestamp-days-ago (days)
  (multiple-value-bind (second minute hour day month year)
      (decode-universal-time (- (get-universal-time) (* days 86400)))
    (format nil "~4,'0D-~2,'0D-~2,'0D ~2,'0D:~2,'0D:~2,'0D"
            year month day hour minute second)))

(defun patch4-tests (root)
  (format t "~%-- Patch4: compact git, session storage, sidebar, header --~%")
  ;; Compact git summary format
  (check-equal "main [6e4f817] · M: 1 -1 · P:1"
               (format-git-info "main" "6e4f817" 1 0 1 1)
               "compact git summary matches requested example")
  (check-equal "main [6e4f817]"
               (format-git-info "main" "6e4f817" 0 0 0 0)
               "zero M and P are hidden")
  (check-equal "main [6e4f817] · M: 2 +3 -1"
               (format-git-info "main" "6e4f817" 2 3 1 0)
               "modified insertions/deletions rendered")
  (check-equal "main [6e4f817] · P:2"
               (format-git-info "main" "6e4f817" 0 0 0 2)
               "only push count rendered")
  (check-equal "main [6e4f817] · M: 1"
               (format-git-info "main" "6e4f817" 1 0 0 0)
               "modified count without line stats")
  (check-equal 2
               (ui-git-changed-file-count
                (format nil " M src/a.lisp~%?? new.txt~%"))
               "git porcelain changed file count")
  (multiple-value-bind (insertions deletions)
      (ui-git-diff-stats (format nil "3~C0~Csrc/a.lisp~%-~C2~Csrc/b.lisp~%"
                                 #\Tab #\Tab #\Tab #\Tab))
    (check-equal 3 insertions "git numstat insertions")
    (check-equal 2 deletions "git numstat deletions"))
  ;; Hint includes /wq
  (check-equal "/help commands · Tab completes · Shift+Tab agent · Ctrl+E expand · /wq quit"
               (ui-help-hint-line)
               "help hint names /wq as quit")
  ;; Session retention settings and cleanup
  (let* ((base (merge-pathnames "patch4-retention/" root))
         (settings-path (merge-pathnames "settings.json" base))
         (settings (load-settings :settings-path settings-path))
         (messages (list (list :role :user :text "hello"))))
    (check-equal 30 (settings-session-retention-days settings)
                 "default session retention is 30 days")
    (check-equal 7 (set-settings-option settings "session_retention_days" "7")
                 "session retention configurable")
    (let ((reloaded (load-settings :settings-path settings-path)))
      (check-equal 7 (settings-session-retention-days reloaded)
                   "session retention persists")
      (ok (search "session_retention_days: 7"
                  (settings-description reloaded))
          "settings description shows session retention"))
    (save-session settings "expired-session" messages)
    (save-session settings "fresh-session" messages)
    (write-session-updated settings "expired-session" "2000-01-01 00:00:00")
    (check-equal 1 (cleanup-expired-sessions settings)
                 "cleanup removes expired session")
    (ok (not (session-exists-p settings "expired-session"))
        "expired session deleted")
    (ok (session-exists-p settings "fresh-session")
        "fresh session kept")
    ;; Disabled retention keeps old files
    (save-session settings "disabled-session" messages)
    (write-session-updated settings "disabled-session" "2000-01-01 00:00:00")
    (set-settings-option settings "session_retention_days" "0")
    (check-equal 0 (cleanup-expired-sessions settings)
                 "retention zero disables auto cleanup")
    (ok (session-exists-p settings "disabled-session")
        "old session kept when retention disabled")
    (delete-session settings "disabled-session")
    ;; Custom one-day retention
    (set-settings-option settings "session_retention_days" "1")
    (save-session settings "two-days-old" messages)
    (write-session-updated settings "two-days-old" (timestamp-days-ago 2))
    (check-equal 1 (cleanup-expired-sessions settings)
                 "custom one-day retention deletes older session")
    (ok (not (session-exists-p settings "two-days-old"))
        "two-day-old session deleted with one-day retention")
    (ok (session-exists-p settings "fresh-session")
        "fresh session still kept with one-day retention"))
  ;; Bare /session lists history and /session cleanup works
  (let* ((base (merge-pathnames "patch4-session-list/" root))
         (settings (load-settings
                    :settings-path (merge-pathnames "settings.json" base)))
         (stream (make-string-output-stream))
         (ui (make-ui settings :stream stream))
         (runtime (make-runtime :settings settings :ui ui
                                :cli (make-cli :skills-dirs '())
                                :system "" :messages nil
                                :dialogs (list (new-dialog "dialog 1"))
                                :current-dialog-index 0
                                :session-name "active-one")))
    (save-session settings "history-one"
                  (list (list :role :user :text "old")))
    (handle-command runtime "/session")
    (let ((output (get-output-stream-string stream)))
      (ok (search "Current session: active-one" output)
          "bare /session shows current session")
      (ok (search "history-one" output)
          "bare /session lists historical conversations")
      (ok (search "Sessions (" output)
          "bare /session prints sessions list"))
    (save-session settings "expired-command"
                  (list (list :role :user :text "old")))
    (write-session-updated settings "expired-command" "2000-01-01 00:00:00")
    (handle-command runtime "/session cleanup")
    (let ((output (get-output-stream-string stream)))
      (ok (search "Removed 1 expired session file" output)
          "/session cleanup reports removed files"))
    (ok (not (session-exists-p settings "expired-command"))
        "/session cleanup deletes expired files")
    (ok (session-exists-p settings "history-one")
        "/session cleanup keeps fresh files"))
  ;; Session sidebar, Shift+Z, animation frames, and header title
  (let* ((base (merge-pathnames "patch4-sidebar/" root))
         (settings (load-settings
                    :settings-path (merge-pathnames "settings.json" base)))
         (stream (make-string-output-stream))
         (ui (make-ui settings :stream stream))
         (runtime (make-runtime :settings settings :ui ui
                                :cli (make-cli :skills-dirs '())
                                :system ""
                                :messages (list (list :role :user :text "hi"))
                                :dialogs (list (new-dialog "dialog 1"))
                                :current-dialog-index 0
                                :session-name "active-session")))
    (setf (runtime-session-name runtime) "active-session"
          (ui-session-refresh-fn ui)
          (lambda () (refresh-session-sidebar runtime)))
    (save-session settings "past-session"
                  (list (list :role :user :text "old")))
    (save-session settings "active-session"
                  (list (list :role :user :text "hi")))
    (refresh-session-sidebar runtime)
    (setf (ui-fullscreen-p ui) t
          (ui-raw-mode-p ui) t
          (ui-width ui) 100
          (ui-height ui) 24)
    (refresh-ui-status runtime)
    (let ((entries (ui-session-sidebar-entries ui)))
      (check-equal "active-session" (getf (first entries) :name)
                   "sidebar lists active session first")
      (ok (getf (first entries) :active)
          "active sidebar entry marked active")
      (ok (find "past-session" entries
                :key (lambda (entry) (getf entry :name))
                :test #'string=)
          "sidebar lists past saved session")
      (ok (not (find-if (lambda (entry)
                          (and (not (getf entry :active))
                               (string= (or (getf entry :name) "")
                                        "active-session")))
                        entries))
          "active session not duplicated in past list"))
    ;; Shift+Z toggles sidebar without inserting text
    (clear-pending-input)
    (queue-test-text "Z")
    (queue-input-char #\Return)
    (unwind-protect
         (check-equal "" (ui-read-line ui)
                      "Shift+Z toggles sidebar without inserting input")
      (clear-pending-input))
    (ok (ui-session-sidebar-visible-p ui) "Shift+Z shows session sidebar")
    (let ((header (aref (ui-rendered-rows ui) 0)))
      (ok (search "Session: active-session" header)
          "fixed header includes session title"))
    (setf (ui-busy-p ui) t)
    (dolist (frame-and-marker '(("0" "[|]") ("1" "[/]") ("2" "[-]") ("3" "[\\]")))
      (setf (ui-title-frame ui) (parse-integer (first frame-and-marker)))
      (ui-render ui)
      (ok (find-if (lambda (row)
                     (search (concat (second frame-and-marker) " active-session")
                             row))
                   (ui-rendered-rows ui))
          (format nil "running session shows ASCII frame ~A"
                  (first frame-and-marker))))
    (setf (ui-busy-p ui) nil)
    (ui-render ui)
    (ok (find-if (lambda (row) (search "[>] active-session" row))
                 (ui-rendered-rows ui))
        "idle active session uses static ASCII marker")
    (ok (find-if (lambda (row) (search "[.] past-session" row))
                 (ui-rendered-rows ui))
        "saved session uses distinct ASCII marker")
    (clear-pending-input)
    (queue-test-text "Z")
    (queue-input-char #\Return)
    (unwind-protect
         (check-equal "" (ui-read-line ui) "Shift+Z toggles sidebar off")
      (clear-pending-input))
    (ok (not (ui-session-sidebar-visible-p ui))
        "Shift+Z hides session sidebar")
    ;; Rename updates header title and sidebar
    (setf (ui-session-sidebar-visible-p ui) t)
    (refresh-session-sidebar runtime)
    (handle-command runtime "/session rename renamed-session")
    (check-equal "renamed-session" (runtime-session-name runtime)
                 "session rename updates runtime name")
    (check-equal "renamed-session" (ui-session-title ui)
                 "session rename updates header title")
    (ok (find-if (lambda (row) (search "Session: renamed-session" row))
                 (ui-rendered-rows ui))
        "renderer header reflects renamed session title")
    (ok (find-if (lambda (entry)
                   (string= (or (getf entry :name) "") "renamed-session"))
                 (ui-session-sidebar-entries ui))
        "sidebar reflects renamed session"))
  ;; Settings modal exposes retention and setting action works
  (let* ((base (merge-pathnames "patch4-settings/" root))
         (settings (load-settings
                    :settings-path (merge-pathnames "settings.json" base)))
         (ui (make-ui settings :stream (make-string-output-stream)))
         (runtime (make-runtime :settings settings :ui ui
                                :cli (make-cli :skills-dirs '())
                                :system "" :messages nil)))
    (ok (find "session_retention_days"
              (runtime-setting-specs runtime)
              :key (lambda (spec) (getf spec :key))
              :test #'string=)
        "settings popup exposes session retention"))
  ;; Windows clipboard and file tool tests remain covered in patch2-tests
  )

(defun main ()
  (let ((root (make-test-directory)))
    (unwind-protect
         (progn
           (json-tests)
           (settings-tests root)
           (skill-tests root)
           (platform-tests)
           (shell-safety-tests)
           (commands-tests root)
           (provider-catalog-tests)
           (provider-pricing-tests root)
           (currency-pricing-tests root)
           (agent-tests)
           (thinking-body-tests root)
           (auth-tests root)
           (session-tests root)
           (skill-management-tests root)
           (context-trim-tests root)
           (compression-tests root)
           (custom-settings-tests root)
           (ui-entry-tests root)
           (ui-feature-tests root)
           (ui-new-feature-tests root)
           (patch2-tests root)
           (patch4-tests root)
           (capability-tests root)
           (update-tests root)
           (let* ((settings-path (merge-pathnames "settings.json" root))
                  (settings (load-settings :settings-path settings-path))
                  (skills (multiple-value-bind (loaded warnings)
                              (load-skills (settings-skills-dirs settings))
                            (declare (ignore warnings))
                            loaded)))
             (tool-tests root settings skills)))
      (uiop:delete-directory-tree root :validate t :if-does-not-exist :ignore)))
  (if (zerop *failures*)
      (progn
        (format t "~%All unit checks passed.~%")
        0)
      (progn
        (format t "~%~D unit check(s) failed.~%" *failures*)
        1)))

(uiop:quit (main))
