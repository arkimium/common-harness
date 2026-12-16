(require :asdf)

(defparameter *build-directory*
  (uiop:pathname-directory-pathname (or *load-truename* *load-pathname*)))

(asdf:load-asd (merge-pathnames "common-harness.asd" *build-directory*))
(asdf:load-system "common-harness")

(let* ((args (uiop:command-line-arguments))
       (output-directory
         (cond
           ((and (>= (length args) 2)
                 (string= (first args) "--output"))
            (common-harness::expand-directory (second args)))
           ((and args (not (string-prefix-p "--" (first args))))
            (common-harness::expand-directory (first args)))
           (t
            (merge-pathnames "dist/" *build-directory*))))
       (filename (if (common-harness::windows-p)
                     "common-harness.exe"
                     "common-harness"))
       (output (merge-pathnames filename output-directory)))
  (flet ((entry-point ()
           (uiop:quit
            (funcall (find-symbol "MAIN" "COMMON-HARNESS")
                     (uiop:command-line-arguments)))))
    (ensure-directories-exist output)
    (format t "Building ~A (~A, SBCL ~A)~%"
            (uiop:native-namestring output)
            (common-harness::platform-tag)
            (lisp-implementation-version))
    (finish-output)
    ;; SAVE-RUNTIME-OPTIONS inhibits SBCL's runtime option parsing so
    ;; --help/--version reach the application CLI on every platform.
    (apply #'sb-ext:save-lisp-and-die
           (uiop:native-namestring output)
           :toplevel #'entry-point
           :executable t
           :save-runtime-options t
           (if (common-harness::windows-p)
               (list :application-type :console)
               nil))))
