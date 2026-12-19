(defsystem "common-harness"
  :description "Common Harness — a coding agent terminal harness in Common Lisp."
  :version "0.0.5"
  :serial t
  :components
  ((:module "src"
    :serial t
    :components
    ((:file "package")
     (:file "util")
     (:file "platform")
     (:file "win32")
     (:file "json")
     (:file "commands")
     (:file "agents")
     (:file "credentials")
     (:file "settings")
     (:file "skills")
     (:file "http")
     (:file "tools")
     (:file "providers")
     (:file "sessions")
     (:file "ui")
     (:file "update")
     (:file "agent")
     (:file "main")))))
