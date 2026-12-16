(in-package #:common-harness)

;;;; API-key login storage. Keys are stored in a sibling credentials.json next
;;;; to the active settings file, mode 0600. Environment variables remain a
;;;; fallback for keyless/CI setups.

(defstruct credential-store
  path
  (entries (make-hash-table :test 'equal)))

(defun credential-store-get (store name)
  (gethash (string-downcase name) (credential-store-entries store)))

(defun credential-store-set (store name key)
  (setf (gethash (string-downcase name) (credential-store-entries store)) key)
  key)

(defun credential-store-remove (store name)
  (remhash (string-downcase name) (credential-store-entries store)))

(defun credential-store-names (store)
  (sort (loop for name being the hash-keys of (credential-store-entries store)
              collect name)
        #'string<))

(defun credential-store-to-json (store)
  (let ((providers (make-hash-table :test 'equal)))
    (maphash (lambda (name key)
               (setf (gethash name providers)
                     (jobj "api_key" key)))
             (credential-store-entries store))
    (jobj "providers" providers)))

(defun import-credential-entry (store path name entry)
  (unless (hash-table-p entry)
    (error 'common-harness-error
           :message (format nil "~A: provider entry ~A must be an object." path name)))
  (let ((key (jget entry "api_key")))
    (unless (and (stringp key) (plusp (length key)))
      (error 'common-harness-error
             :message (format nil "~A: provider ~A needs a non-empty api_key." path name)))
    (credential-store-set store name key)))

(defun import-credential-document (store path raw)
  (unless (hash-table-p raw)
    (error 'common-harness-error
           :message (format nil "~A must contain a JSON object." path)))
  (let ((providers (jget raw "providers")))
    (when providers
      (unless (hash-table-p providers)
        (error 'common-harness-error
               :message (format nil "~A: \"providers\" must be an object." path)))
      (maphash (lambda (name entry)
                 (import-credential-entry store path name entry))
               providers)))
  store)

(defun load-credential-store (path)
  (let ((store (make-credential-store :path path)))
    (when (probe-file path)
      (handler-case
          (import-credential-document
           store path
           (parse-json (uiop:read-file-string path :external-format :utf-8)))
        (json-error (condition)
          (error 'common-harness-error
                 :message (format nil "~A: ~A" path
                                  (common-harness-error-message condition))))))
    store))

(defun write-credential-store (store)
  (let* ((path (credential-store-path store))
         (directory (uiop:pathname-directory-pathname path))
         (temporary (merge-pathnames
                     (format nil ".~A.tmp" (file-namestring path))
                     directory))
         (text (concat (encode-json (credential-store-to-json store) :pretty t)
                       (string #\Newline))))
    (ensure-directories-exist path)
    (with-open-file (stream temporary
                            :direction :output
                            :if-exists :supersede
                            :if-does-not-exist :create
                            :external-format :utf-8)
      (write-string text stream))
    (protect-file temporary)
    (uiop:rename-file-overwriting-target temporary path))
  store)
