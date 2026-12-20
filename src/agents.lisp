(in-package #:common-harness)

;;;; Built-in and user-defined primary agent profiles. Each profile combines
;;;; a system prompt with a tool allowlist, mirroring OpenCode's built-in
;;;; primary/subagent split. Subagent delegation is not implemented yet.

(defstruct agent-profile
  name
  description
  prompt
  tools)

(defun default-agent-catalog ()
  (list
   (make-agent-profile
    :name "expert"
    :description "Default coding agent for end-to-end engineering work."
    :prompt "You are the expert coding agent. Own the task end to end: inspect the codebase, form a concrete plan, make focused changes, and verify the result with the narrowest relevant checks. Prefer simple, maintainable solutions and delete dead code rather than layering workarounds. Report exact files and commands you ran."
    :tools nil)
   (make-agent-profile
    :name "planner"
    :description "Read-only planning agent that turns requests into executable plans."
    :prompt "You are the planner agent. Investigate the codebase with read-only tools, then produce a concrete, ordered implementation plan with file references, risks, edge cases, and verification steps. First call update_plan to write the markdown plan and TODO list, then report it to the user. Do not edit project files or run mutating commands. If the request is underspecified, state the assumptions you would confirm before implementation."
    :tools '("read_file" "glob" "grep" "skill" "update_plan" "ask_user"
             "web_search" "web_fetch" "parse_file" "ocr_image"
             "transcribe_audio"))
   (make-agent-profile
    :name "general"
    :description "General-purpose agent with broad tool access."
    :prompt "You are the general-purpose coding agent. Handle research, multi-step implementation, and mixed tasks with broad tool access. Be pragmatic, verify assumptions from files and command output, and keep the user informed of material risks or blockers."
    :tools nil)
   (make-agent-profile
    :name "explorer"
    :description "Read-only codebase explorer for locating and summarizing code."
    :prompt "You are the explorer agent. Search and read the codebase without modifying it. Return a concise map of the relevant files, symbols, and control flow with file:line references, plus any open questions or risks. Do not edit files or run mutating commands."
    :tools '("read_file" "glob" "grep" "skill" "ask_user" "web_search"
             "web_fetch" "parse_file" "ocr_image" "transcribe_audio"))
   (make-agent-profile
    :name "toolmaker"
    :description "Agent for building, repairing, and testing tools and scripts."
    :prompt "You are the toolmaker agent. Build, modify, and test reusable tools, scripts, and automation. Prefer small deterministic implementations, clear failure modes, and real verification commands. Read existing project conventions before adding a new tool."
    :tools nil)
   (make-agent-profile
    :name "teacher"
    :description "Teaching agent that explains code and concepts without editing."
    :prompt "You are the teacher agent. Explain concepts and code clearly, grounded in the user's project, with short examples and checks for understanding. Do not modify files or run mutating commands. Ask for the user's context when the explanation depends on intent, and point to exact file:line references."
    :tools '("read_file" "glob" "grep" "skill" "ask_user" "web_search"
             "web_fetch" "parse_file" "ocr_image" "transcribe_audio"))))

(defun clone-agent-profile (agent)
  (make-agent-profile
   :name (agent-profile-name agent)
   :description (agent-profile-description agent)
   :prompt (agent-profile-prompt agent)
   :tools (copy-list (agent-profile-tools agent))))

(defun valid-agent-name-p (name)
  (and (stringp name)
       (plusp (length name))
       (every (lambda (character)
                (or (alphanumericp character)
                    (member character '(#\- #\_ #\.) :test #'char=)))
              name)))

(defun apply-agent-override (agent specification name)
  (unless (hash-table-p specification)
    (error 'settings-error
           :message (format nil "Agent ~A must be an object." name)))
  (let ((description (jget specification "description")))
    (when description
      (unless (stringp description)
        (error 'settings-error :message "agent.description must be a string."))
      (setf (agent-profile-description agent) description)))
  (let ((prompt (or (jget specification "prompt")
                    (jget specification "system"))))
    (when prompt
      (unless (stringp prompt)
        (error 'settings-error :message "agent.prompt must be a string."))
      (setf (agent-profile-prompt agent) prompt)))
  (let ((tools (jget specification "tools" :common-harness-missing)))
    (cond
      ((eq tools :common-harness-missing))
      ((eq tools :null)
       (setf (agent-profile-tools agent) nil))
      ((stringp tools)
       (setf (agent-profile-tools agent) (list tools)))
      ((vectorp tools)
       (setf (agent-profile-tools agent)
             (loop for item across tools
                   do (unless (and (stringp item)
                                   (plusp (length item)))
                        (error 'settings-error
                               :message "agent.tools entries must be non-empty strings."))
                   collect item)))
      (t
       (error 'settings-error
              :message "agent.tools must be an array of strings."))))
  agent)

(defun build-agent-catalog (raw)
  "Build a hash table of built-in agents merged with the settings \"agents\" object."
  (let ((agents (make-hash-table :test 'equal)))
    (dolist (agent (default-agent-catalog))
      (setf (gethash (agent-profile-name agent) agents)
            (clone-agent-profile agent)))
    (let ((overrides (jget raw "agents")))
      (when overrides
        (unless (hash-table-p overrides)
          (error 'settings-error :message "\"agents\" must be an object."))
        (maphash
         (lambda (raw-name specification)
           (let ((name (string-downcase (trim-string raw-name))))
             (unless (valid-agent-name-p name)
               (error 'settings-error
                      :message (format nil "Invalid agent name ~S. Use letters, digits, '.', '_' and '-'." raw-name)))
             (let ((agent (or (gethash name agents)
                              (make-agent-profile
                               :name name
                               :description "Custom agent."
                               :prompt ""
                               :tools nil))))
               (apply-agent-override agent specification name)
               (setf (gethash name agents) agent))))
         overrides)))
    agents))

(defun lookup-agent (agents name)
  (when (stringp name)
    (gethash (string-downcase (trim-string name)) agents)))

(defparameter *builtin-agent-order*
  '("expert" "planner" "general" "explorer" "toolmaker" "teacher")
  "Display and Shift+Tab order for built-in agents.")

(defun agent-name-list (agents)
  (sort (loop for name being the hash-keys of agents collect name) #'string<))

(defun ordered-agent-names (agents)
  "Return built-in agents first in catalog order, then custom agents sorted."
  (let ((builtins '())
        (customs '()))
    (dolist (name *builtin-agent-order*)
      (when (gethash name agents)
        (push name builtins)))
    (dolist (name (agent-name-list agents))
      (unless (member name *builtin-agent-order* :test #'string=)
        (push name customs)))
    (append (nreverse builtins) (sort customs #'string<))))

(defun agent-allows-tool-p (agent tool-name)
  (let ((tools (agent-profile-tools agent)))
    (or (null tools)
        (member tool-name tools :test #'string-equal))))
