(require :asdf)

(let* ((script (or *load-truename* *load-pathname*))
       (scripts-directory (uiop:pathname-directory-pathname script))
       (root-directory (merge-pathnames "../" scripts-directory)))
  (handler-case
      (progn
        (asdf:load-asd (merge-pathnames "common-harness.asd" root-directory))
        (format t "Compiling Common Harness for ~A/~A with ~A ~A...~%"
                (uiop:operating-system)
                (uiop:architecture)
                (lisp-implementation-type)
                (lisp-implementation-version))
        (finish-output)
        (asdf:compile-system "common-harness" :force t)
        (asdf:load-system "common-harness")
        (format t "Compiled and loaded ~A (~A).~%"
                "common-harness"
                (asdf:component-version
                 (asdf:find-system "common-harness")))
        (finish-output))
    (error (condition)
      (format *error-output* "compile error: ~A~%" condition)
      (finish-output *error-output*)
      (uiop:quit 1))))
