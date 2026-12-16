(require :asdf)

(let* ((script (or *load-truename* *load-pathname*))
       (directory (uiop:pathname-directory-pathname script)))
  (asdf:load-asd (merge-pathnames "common-harness.asd" directory))
  (asdf:load-system "common-harness")
  (let ((source-root (find-symbol "*SOURCE-ROOT*" "COMMON-HARNESS")))
    (when source-root
      (set source-root directory)))
  (uiop:quit
   (funcall (find-symbol "MAIN" "COMMON-HARNESS")
            (uiop:command-line-arguments))))
