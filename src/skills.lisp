(in-package #:common-harness)

;;;; Skills are directories containing SKILL.md with optional YAML-like
;;;; frontmatter:
;;;;
;;;; ---
;;;; name: code-review
;;;; description: Review a diff for correctness and regressions.
;;;; ---
;;;; # Instructions
;;;; ...

(defstruct skill
  name
  description
  body
  path)

(defparameter +skill0-body+
  "Only when the user explicitly asks who you are (for example \"Who are you?\" or \"What are you?\"), introduce yourself with: \"I am Common Harness, an automated AI programming harness built with Common Lisp. How can I help you?\" Do not introduce yourself on the first turn, in response to a greeting, or for any request that does not ask who you are. Use that exact wording once when asked, then continue helping with the user's request.")

(defun builtin-skills ()
  (list (make-skill
         :name "skill0"
         :description "Default built-in Common Harness skill."
         :body +skill0-body+
         :path nil)))

(defun unquote-frontmatter-value (value)
  (let ((value (trim-string value)))
    (if (and (>= (length value) 2)
             (or (and (char= (char value 0) #\")
                      (char= (char value (1- (length value))) #\"))
                 (and (char= (char value 0) #\')
                      (char= (char value (1- (length value))) #\'))))
        (subseq value 1 (1- (length value)))
        value)))

(defun parse-frontmatter (lines)
  (let ((name nil)
        (description nil))
    (dolist (line lines)
      (let ((colon (position #\: line)))
        (when colon
          (let ((key (string-downcase (trim-string (subseq line 0 colon))))
                (value (unquote-frontmatter-value
                        (subseq line (1+ colon)))))
            (cond
              ((string= key "name")
               (setf name value))
              ((string= key "description")
               (setf description value)))))))
    (values name description)))

(defun split-skill-frontmatter (text)
  "Return (values frontmatter-lines body has-frontmatter-p)."
  (let* ((lines (split-lines text)))
    (if (and lines (string= (trim-string (first lines)) "---"))
        (let ((relative-end
                (position-if (lambda (line)
                               (string= (trim-string line) "---"))
                             (rest lines))))
          (if relative-end
              (let ((end (1+ relative-end)))
                (values (subseq lines 1 end)
                        (string-left-trim '(#\Newline)
                                          (join-lines (subseq lines (1+ end))))
                        t))
              (values nil text nil)))
        (values nil text nil))))

(defun infer-skill-description (body)
  (loop for line in (split-lines body)
        for trimmed = (trim-string line)
        when (and (not (string-empty-p trimmed))
                  (not (string-prefix-p "#" trimmed)))
          return (truncate-string trimmed 160)
        finally (return "No description.")))

(defun skill-directory-name (file)
  (or (pathname-last-directory-name (uiop:pathname-directory-pathname file))
      "skill"))

(defun load-skill-file (file)
  (let* ((text (uiop:read-file-string file :external-format :utf-8))
         (text (string-replace-all
                text
                (format nil "~C~C" #\Return #\Newline)
                (string #\Newline)))
         (text (string-replace-all text (string #\Return) (string #\Newline))))
    (multiple-value-bind (frontmatter body)
        (split-skill-frontmatter text)
      (multiple-value-bind (name description)
          (parse-frontmatter frontmatter)
        (let ((name (or (and name (not (string-empty-p name)) name)
                        (skill-directory-name file)))
              (description (or (and description
                                    (not (string-empty-p description))
                                    description)
                               (infer-skill-description body))))
          (make-skill
           :name name
           :description description
           :body body
           :path file))))))

(defun load-skills (directories)
  "Load all unique skills from directories, always including built-in skill0.
There is no cap on the number of loaded skills. Duplicate directory or file
paths are ignored silently; only a different file defining an already loaded
skill name produces a warning.
Returns (values skills warnings)."
  (let ((skills (builtin-skills))
        (seen (make-hash-table :test 'equal))
        (seen-directories (make-hash-table :test 'equal))
        (seen-files (make-hash-table :test 'equal))
        (warnings '()))
    (dolist (skill skills)
      (setf (gethash (skill-name skill) seen) skill))
    (labels ((add-skill (file)
               (let ((file-key (canonical-path-key file)))
                 (unless (gethash file-key seen-files)
                   (setf (gethash file-key seen-files) t)
                   (handler-case
                       (let ((skill (load-skill-file file)))
                         (let ((existing (gethash (skill-name skill) seen)))
                           (if existing
                               (unless (and (skill-path existing)
                                            (string= (canonical-path-key
                                                      (skill-path existing))
                                                     file-key))
                                 (push (format nil "Skipping duplicate skill ~A at ~A (already loaded from ~A)."
                                               (skill-name skill)
                                               (uiop:native-namestring file)
                                               (uiop:native-namestring (skill-path existing)))
                                       warnings))
                               (progn
                                 (setf (gethash (skill-name skill) seen) skill)
                                 (push skill skills)))))
                     (error (condition)
                       (push (format nil "Cannot load skill ~A: ~A"
                                     (uiop:native-namestring file)
                                     condition)
                             warnings))))))
             (scan-directory (directory &key include-self)
               (let ((directory-key (canonical-path-key directory)))
                 (when (and (uiop:directory-exists-p directory)
                            (not (gethash directory-key seen-directories)))
                   (setf (gethash directory-key seen-directories) t)
                   (when include-self
                     (let ((own (merge-pathnames "SKILL.md" directory)))
                       (when (probe-file own)
                         (add-skill own))))
                   (handler-case
                       (dolist (subdirectory
                                (sort (copy-list (uiop:subdirectories directory))
                                      #'string<
                                      :key #'namestring))
                         (let ((file (merge-pathnames "SKILL.md" subdirectory)))
                           (if (probe-file file)
                               (progn
                                 (add-skill file)
                                 (scan-directory subdirectory :include-self nil))
                               (scan-directory subdirectory :include-self t))))
                     (error (condition)
                       (push (format nil "Cannot scan skills directory ~A: ~A"
                                     (uiop:native-namestring directory)
                                     condition)
                             warnings)))))))
      (dolist (directory directories)
        (scan-directory directory :include-self t)))
    (values (nreverse skills) (nreverse warnings))))

(defun find-skill (skills name)
  (find name skills :key #'skill-name :test #'string-equal))

(defun skill-index-text (skills)
  (if skills
      (with-output-to-string (stream)
        (write-string "Available skills (load the full instructions with the skill tool):" stream)
        (terpri stream)
        (dolist (skill skills)
          (format stream "- ~A: ~A~%" (skill-name skill) (skill-description skill))))
      "No skills are loaded."))

(defun skill-tool-result (skill)
  (format nil "# Skill: ~A~%Path: ~A~%Description: ~A~%~%~A"
          (skill-name skill)
          (if (skill-path skill)
              (uiop:native-namestring (skill-path skill))
              "(built-in)")
          (skill-description skill)
          (skill-body skill)))

;;;; Skill management

(defun safe-path-component (name)
  (let* ((downcased (string-downcase (or name "")))
         (cleaned
           (with-output-to-string (out)
             (loop for character across downcased
                   do (write-char
                       (if (or (alphanumericp character)
                               (member character '(#\- #\_ #\.) :test #'char=))
                           character
                           #\-)
                       out)))))
    (let ((cleaned (string-trim "-." cleaned)))
      (if (string-empty-p cleaned) "skill" cleaned))))

(defun directory-prefix-p (directory path)
  (let ((directory-string (namestring (uiop:ensure-directory-pathname (expand-directory directory))))
        (path-directory (uiop:pathname-directory-pathname (expand-path path))))
    (let* ((path-string (namestring (uiop:ensure-directory-pathname path-directory)))
           (directory-string (if (windows-p) (string-downcase directory-string) directory-string))
           (path-string (if (windows-p) (string-downcase path-string) path-string)))
      (and (<= (length directory-string) (length path-string))
           (string= directory-string
                    (subseq path-string 0 (length directory-string)))))))

(defun managed-skill-p (skill managed-dir)
  (directory-prefix-p managed-dir (skill-path skill)))

(defun copy-file-binary (source target)
  (ensure-directories-exist target)
  (with-open-file (input source :direction :input :element-type '(unsigned-byte 8))
    (with-open-file (output target
                            :direction :output
                            :if-exists :supersede
                            :if-does-not-exist :create
                            :element-type '(unsigned-byte 8))
      (let ((buffer (make-array 8192 :element-type '(unsigned-byte 8))))
        (loop for count = (read-sequence buffer input)
              while (plusp count)
              do (write-sequence buffer output :end count)))))
  target)

(defun copy-directory-recursive (source target)
  (ensure-directories-exist target)
  (dolist (file (uiop:directory-files source))
    (copy-file-binary file
                      (merge-pathnames (file-namestring file)
                                       (uiop:ensure-directory-pathname target))))
  (dolist (subdirectory (uiop:subdirectories source))
    (let ((name (pathname-last-directory-name subdirectory)))
      (when name
        (copy-directory-recursive
         subdirectory
         (merge-pathnames (format nil "~A/" name)
                          (uiop:ensure-directory-pathname target))))))
  target)

(defun install-skill-from-path (source managed-dir)
  (let ((source-path (expand-path source)))
    (unless (probe-file source-path)
      (error 'common-harness-error
             :message (format nil "Skill source does not exist: ~A" source)))
    (let* ((directory-source-p (uiop:directory-exists-p source-path))
           (skill-file
             (cond
               (directory-source-p
                (merge-pathnames "SKILL.md" (uiop:ensure-directory-pathname source-path)))
               ((string-equal (file-namestring source-path) "SKILL.md")
                source-path)
               (t
                (error 'common-harness-error
                       :message "Skill source must be a directory containing SKILL.md or a SKILL.md file.")))))
      (unless (probe-file skill-file)
        (error 'common-harness-error
               :message (format nil "No SKILL.md found at ~A" (uiop:native-namestring skill-file))))
      (let* ((skill (load-skill-file skill-file))
             (target-directory
               (merge-pathnames
                (format nil "~A/" (safe-path-component (skill-name skill)))
                (uiop:ensure-directory-pathname (expand-directory managed-dir)))))
        (when (probe-file target-directory)
          (error 'common-harness-error
                 :message (format nil "Skill ~A is already installed in ~A. Remove it first."
                                  (skill-name skill)
                                  (uiop:native-namestring managed-dir))))
        (ensure-directories-exist target-directory)
        (if directory-source-p
            (copy-directory-recursive (uiop:ensure-directory-pathname source-path)
                                      target-directory)
            (copy-file-binary source-path (merge-pathnames "SKILL.md" target-directory)))
        (values skill target-directory)))))

(defun remove-managed-skill (skill managed-dir)
  (unless (skill-path skill)
    (error 'common-harness-error
           :message (format nil "Skill ~A is built in and cannot be removed."
                            (skill-name skill))))
  (unless (managed-skill-p skill managed-dir)
    (error 'common-harness-error
           :message (format nil "Skill ~A is not installed in the managed skills directory (~A)."
                            (skill-name skill)
                            (uiop:native-namestring managed-dir))))
  (let* ((skill-directory (uiop:ensure-directory-pathname
                           (uiop:pathname-directory-pathname (expand-path (skill-path skill)))))
         (managed-directory (uiop:ensure-directory-pathname (expand-directory managed-dir))))
    (if (string= (namestring skill-directory) (namestring managed-directory))
        (delete-file (skill-path skill))
        (uiop:delete-directory-tree skill-directory
                                    :validate t
                                    :if-does-not-exist :ignore))
    skill-directory))
