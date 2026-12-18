(in-package #:common-harness)

(defstruct tool-call
  id
  name
  arguments)

(defstruct chat-turn
  text
  reasoning
  tool-calls
  usage)

(defvar *tool-call-counter* 0)

(defun next-tool-call-id ()
  (format nil "call_~D" (incf *tool-call-counter*)))

(defun request-url (provider)
  (let ((base (string-right-trim "/" (provider-base-url provider))))
    (cond
      ((string= (provider-api provider) "openai")
       (if (string-suffix-p "/chat/completions" base)
           base
           (concat base "/chat/completions")))
      ((string= (provider-api provider) "anthropic")
       (cond
         ((string-suffix-p "/messages" base) base)
         ((string-suffix-p "/v1" base) (concat base "/messages"))
         (t (concat base "/v1/messages"))))
      (t
       (error 'provider-error
              :message (format nil "Unsupported provider API ~S."
                               (provider-api provider)))))))

(defun provider-auth-headers (provider &key (accept "application/json") content-type)
  (let ((key (provider-api-key provider)))
    (when (and (provider-api-key-required provider)
               (not key))
      (let ((envs (provider-api-key-envs provider)))
        (error 'provider-error
               :message (if envs
                            (format nil "Missing API key for ~A. Set one of: ~{~A~^, ~}, or use /login ~A."
                                    (provider-label provider) envs (provider-name provider))
                            (format nil "Missing API key for ~A. Use /login ~A."
                                    (provider-label provider) (provider-name provider))))))
    (append
     (when content-type
       (list (cons "Content-Type" content-type)))
     (list (cons "Accept" accept))
     (when (string= (provider-api provider) "anthropic")
       (list (cons "anthropic-version" "2023-06-01")))
     (when key
       (list (if (string= (provider-api provider) "anthropic")
                 (cons "x-api-key" key)
                 (cons "Authorization" (concat "Bearer " key)))))
     (provider-headers provider))))

(defun request-headers (provider)
  (provider-auth-headers provider
                         :accept "text/event-stream"
                         :content-type "application/json"))

(defun models-url (provider)
  (let ((base (string-right-trim "/" (provider-base-url provider))))
    (cond
      ((string= (provider-api provider) "anthropic")
       (let ((base (if (string-suffix-p "/messages" base)
                       (subseq base 0 (- (length base) (length "/messages")))
                       base)))
         (if (string-suffix-p "/v1" base)
             (concat base "/models")
             (concat base "/v1/models"))))
      (t
       (let ((base (if (string-suffix-p "/chat/completions" base)
                       (subseq base 0 (- (length base) (length "/chat/completions")))
                       base)))
         (concat base "/models"))))))

(defvar *provider-model-fetcher* nil
  "Optional replacement for FETCH-PROVIDER-MODELS (bound by tests).")

(defun fetch-provider-models (provider &key (idle-timeout 30))
  "Query the provider's model listing endpoint, returning model IDs in API order."
  (let ((value (http-get-json (models-url provider)
                              (provider-auth-headers provider
                                                     :accept "application/json")
                              :idle-timeout idle-timeout)))
    (let ((data (and (hash-table-p value) (jget value "data")))
          (seen (make-hash-table :test 'equal))
          (models '()))
      (when (vectorp data)
        (loop for item across data
              for id = (cond
                         ((stringp item) item)
                         ((hash-table-p item)
                          (let ((identifier (jget item "id")))
                            (and (stringp identifier) identifier)))
                         (t nil))
              do (when (and id (not (string-empty-p id))
                            (not (gethash id seen)))
                   (setf (gethash id seen) t)
                   (push id models))))
      (nreverse models))))

(defun verify-provider-api-key (provider key &key (idle-timeout 30))
  "Verify KEY against PROVIDER by fetching its LLM index.
Returns the model list on success. Signals PROVIDER-ERROR on failure; a
PROVIDER-ERROR-STATUS of 401 or 403 means the key was rejected."
  (let ((candidate (clone-provider provider)))
    (setf (provider-credential-key candidate) key)
    (funcall (or *provider-model-fetcher* #'fetch-provider-models)
             candidate :idle-timeout idle-timeout)))

(defun provider-auth-failure-p (condition)
  (and (typep condition 'provider-error)
       (member (provider-error-status condition) '(401 403))))

(defun merge-usage (base extra)
  (cond
    ((null base) extra)
    ((null extra) base)
    (t
     (let ((merged (make-hash-table :test 'equal)))
       (maphash (lambda (key value) (setf (gethash key merged) value)) base)
       (maphash (lambda (key value) (setf (gethash key merged) value)) extra)
       merged))))


(defun usage-input-tokens (usage)
  (if (hash-table-p usage)
      (let ((value (or (jget usage "prompt_tokens")
                       (jget usage "input_tokens"))))
        (if (integerp value) value 0))
      0))

(defun usage-output-tokens (usage)
  (if (hash-table-p usage)
      (let ((value (or (jget usage "completion_tokens")
                       (jget usage "output_tokens"))))
        (if (integerp value) value 0))
      0))

(defun usage-cost (provider model usage)
  "Estimated USD cost for USAGE using provider/model pricing, or NIL if unpriced."
  (let ((rates (and usage (provider-cost-rates provider model))))
    (when rates
      (+ (* (usage-input-tokens usage)
            (/ (float (car rates) 1.0d0) 1000000.0d0))
         (* (usage-output-tokens usage)
            (/ (float (cdr rates) 1.0d0) 1000000.0d0))))))

(defun text-join (parts)
  (apply #'concat (nreverse parts)))

;;;; OpenAI Chat Completions format

(defun openai-tool-calls-json (calls)
  (coerce
   (loop for call in calls
         collect (jobj "id" (tool-call-id call)
                       "type" "function"
                       "function" (jobj "name" (tool-call-name call)
                                        "arguments" (tool-call-arguments call))))
   'simple-vector))

(defun openai-assistant-message (message provider)
  (let* ((text (plist-value message :text))
         (reasoning (plist-value message :reasoning))
         (calls (plist-value message :tool-calls))
         (object (jobj "role" "assistant"
                       "content" (if (and (stringp text)
                                          (plusp (length text)))
                                     text
                                     :null))))
    (when (and (provider-echo-reasoning provider)
               (stringp reasoning)
               (plusp (length reasoning)))
      (setf (gethash "reasoning_content" object) reasoning))
    (when calls
      (setf (gethash "tool_calls" object)
            (openai-tool-calls-json calls)))
    object))

(defun openai-message-json (message provider)
  (case (plist-value message :role)
    (:user
     (jobj "role" "user" "content" (plist-value message :text)))
    (:assistant
     (openai-assistant-message message provider))
    (:tool
     (jobj "role" "tool"
           "tool_call_id" (plist-value message :id)
           "content" (plist-value message :content)))
    (t
     (error 'provider-error
            :message (format nil "Unknown internal message role ~S."
                             (plist-value message :role))))))

(defun openai-tools-json (tools)
  (coerce
   (loop for tool in tools
         collect (jobj "type" "function"
                       "function" (jobj "name" (tool-name tool)
                                        "description" (tool-description tool)
                                        "parameters" (tool-parameters tool))))
   'simple-vector))

(defun apply-openai-thinking (body provider settings)
  (let ((level (settings-thinking settings))
        (style (provider-thinking-style provider)))
    (cond
      ((string= style "reasoning_effort")
       (setf (gethash "reasoning_effort" body) level))
      ((string= style "thinking")
       (setf (gethash "thinking" body) (jobj "type" "enabled")))
      ((string= style "zai")
       (setf (gethash "thinking" body) (jobj "type" "enabled"))
       (setf (gethash "reasoning_effort" body) level))
      (t nil)))
  body)

(defun openai-request-body (provider settings system messages tools)
  (let* ((messages-with-system
           (cons (jobj "role" "system" "content" system)
                 (loop for message in messages
                       collect (openai-message-json message provider))))
         (body (jobj "model" (settings-model settings)
                     "messages" (coerce messages-with-system 'simple-vector)
                     "stream" t)))
    (when tools
      (setf (gethash "tools" body) (openai-tools-json tools)))
    (let ((max-tokens-parameter (provider-max-tokens-param provider)))
      (when (and max-tokens-parameter (settings-max-tokens settings))
        (setf (gethash max-tokens-parameter body)
              (settings-max-tokens settings))))
    (when (settings-temperature settings)
      (setf (gethash "temperature" body)
            (settings-temperature settings)))
    (when (provider-stream-usage provider)
      (setf (gethash "stream_options" body)
            (jobj "include_usage" t)))
    (apply-openai-thinking body provider settings)
    body))

(defun openai-consume-delta (delta calls order text-parts reasoning-parts on-text
                             on-reasoning)
  (let ((content (jget delta "content")))
    (when (and (stringp content) (plusp (length content)))
      (push content text-parts)
      (funcall on-text content)))
  (let ((reasoning (or (jget delta "reasoning_content")
                       (jget delta "reasoning"))))
    (when (and (stringp reasoning) (plusp (length reasoning)))
      (push reasoning reasoning-parts)
      (when on-reasoning
        (funcall on-reasoning reasoning))))
  (let ((tool-calls (jget delta "tool_calls")))
    (when (vectorp tool-calls)
      (loop for item across tool-calls
            for index = (or (jget item "index") 0)
            for function = (jget item "function")
            do (let ((call (gethash index calls)))
                 (unless call
                   (setf call (make-tool-call :id "" :name "" :arguments ""))
                   (setf (gethash index calls) call)
                   (push index order))
                 (let ((identifier (jget item "id"))
                       (name (jget function "name"))
                       (arguments (jget function "arguments")))
                   (when (and (stringp identifier)
                              (plusp (length identifier)))
                     (setf (tool-call-id call) identifier))
                   (when (and (stringp name) (plusp (length name)))
                     (setf (tool-call-name call) name))
                   (cond
                     ((stringp arguments)
                      (setf (tool-call-arguments call)
                            (concat (tool-call-arguments call) arguments)))
                     ((hash-table-p arguments)
                      (setf (tool-call-arguments call)
                            (concat (tool-call-arguments call)
                                    (encode-json arguments))))))))))
  (values order text-parts reasoning-parts))

(defun openai-consume-full-message (message calls order text-parts reasoning-parts
                                    on-text on-reasoning)
  (let ((content (jget message "content")))
    (when (and (stringp content) (plusp (length content)))
      (push content text-parts)
      (funcall on-text content)))
  (let ((reasoning (or (jget message "reasoning_content")
                       (jget message "reasoning"))))
    (when (and (stringp reasoning) (plusp (length reasoning)))
      (push reasoning reasoning-parts)
      (when on-reasoning
        (funcall on-reasoning reasoning))))
  (let ((tool-calls (jget message "tool_calls")))
    (when (vectorp tool-calls)
      (loop for item across tool-calls
            for index from 0
            for function = (jget item "function")
            do (let ((call (make-tool-call
                            :id (or (let ((identifier (jget item "id")))
                                      (and (stringp identifier) identifier))
                                    (next-tool-call-id))
                            :name (or (let ((name (jget function "name")))
                                        (and (stringp name) name))
                                      "")
                            :arguments
                            (let ((arguments (jget function "arguments")))
                              (cond ((stringp arguments) arguments)
                                    ((hash-table-p arguments)
                                     (encode-json arguments))
                                    (t ""))))))
                 (setf (gethash index calls) call)
                 (push index order)))))
  (values order text-parts reasoning-parts))

(defun finalize-openai-calls (calls order)
  (loop for index in (sort (copy-list order) #'<)
        for call = (gethash index calls)
        do (when (string-empty-p (tool-call-id call))
             (setf (tool-call-id call) (next-tool-call-id)))
           (when (string-empty-p (tool-call-name call))
             (error 'provider-error
                    :message "Model returned a tool call without a function name."))
           (when (string-empty-p (tool-call-arguments call))
             (setf (tool-call-arguments call) "{}"))
        collect call))

(defun openai-turn (provider settings system messages tools on-text
                    &key on-reasoning)
  (let ((calls (make-hash-table :test 'eql))
        (order '())
        (text-parts '())
        (reasoning-parts '())
        (usage nil))
    (flet ((handle (data)
             (when (hash-table-p data)
               (let ((message (error-object-message data)))
                 (when message
                   (error 'provider-error :message message)))
               (let ((event-usage (jget data "usage")))
                 (when (hash-table-p event-usage)
                   (setf usage (merge-usage usage event-usage))))
               (let ((choices (jget data "choices")))
                 (when (and (vectorp choices) (plusp (length choices)))
                   (let* ((choice (aref choices 0))
                          (delta (jget choice "delta"))
                          (message (jget choice "message")))
                     (cond
                       ((hash-table-p delta)
                        (multiple-value-setq (order text-parts reasoning-parts)
                          (openai-consume-delta delta calls order
                                                text-parts reasoning-parts
                                                on-text on-reasoning)))
                       ((hash-table-p message)
                        (multiple-value-setq (order text-parts reasoning-parts)
                          (openai-consume-full-message message calls order
                                                       text-parts reasoning-parts
                                                       on-text on-reasoning))))))))))
      (post-json-stream (request-url provider)
                        (encode-json (openai-request-body provider settings
                                                          system messages tools))
                        (request-headers provider)
                        #'handle
                        :idle-timeout (settings-http-idle-timeout settings)))
    (let* ((tool-calls (finalize-openai-calls calls order))
           (text (text-join text-parts))
           (reasoning (text-join reasoning-parts)))
      (make-chat-turn :text text
                      :reasoning reasoning
                      :tool-calls tool-calls
                      :usage usage))))

;;;; Anthropic Messages format

(defun parse-tool-arguments-object (arguments)
  (handler-case
      (let ((value (parse-json (if (string-empty-p arguments) "{}" arguments))))
        (if (hash-table-p value) value (make-hash-table :test 'equal)))
    (error ()
      (make-hash-table :test 'equal))))

(defun anthropic-assistant-content (message)
  (let ((blocks '())
        (text (plist-value message :text))
        (calls (plist-value message :tool-calls)))
    (when (and (stringp text) (plusp (length text)))
      (push (jobj "type" "text" "text" text) blocks))
    (dolist (call calls)
      (push (jobj "type" "tool_use"
                  "id" (tool-call-id call)
                  "name" (tool-call-name call)
                  "input" (parse-tool-arguments-object
                           (tool-call-arguments call)))
            blocks))
    (coerce (nreverse blocks) 'simple-vector)))

(defun anthropic-messages-json (messages)
  (let* ((messages (coerce messages 'simple-vector))
         (result '())
         (index 0)
         (count (length messages)))
    (loop while (< index count)
          for message = (aref messages index)
          for role = (plist-value message :role)
          do (case role
               (:user
                (push (jobj "role" "user"
                            "content" (plist-value message :text))
                      result)
                (incf index))
               (:assistant
                (push (jobj "role" "assistant"
                            "content" (anthropic-assistant-content message))
                      result)
                (incf index))
               (:tool
                (let ((blocks '()))
                  (loop while (and (< index count)
                                   (eq (plist-value (aref messages index) :role)
                                       :tool))
                        for tool-message = (aref messages index)
                        do (push (jobj "type" "tool_result"
                                       "tool_use_id" (plist-value tool-message :id)
                                       "content" (plist-value tool-message :content))
                                 blocks)
                           (incf index))
                  (push (jobj "role" "user"
                              "content" (coerce (nreverse blocks) 'simple-vector))
                        result)))
               (t
                (error 'provider-error
                       :message (format nil "Unknown internal message role ~S." role)))))
    (coerce (nreverse result) 'simple-vector)))

(defun anthropic-tools-json (tools)
  (coerce
   (loop for tool in tools
         collect (jobj "name" (tool-name tool)
                       "description" (tool-description tool)
                       "input_schema" (tool-parameters tool)))
   'simple-vector))

(defun anthropic-thinking-budget (settings)
  (let ((max-tokens (settings-max-tokens settings)))
    (when (> max-tokens 1024)
      (let ((wanted (cond
                      ((string= (settings-thinking settings) "low") 1024)
                      ((string= (settings-thinking settings) "high") 4096)
                      (t 8192))))
        (min wanted (max 1024 (- max-tokens 256)))))))

(defun anthropic-request-body (settings system messages tools)
  (let* ((budget (anthropic-thinking-budget settings))
         (body (jobj "model" (settings-model settings)
                     "max_tokens" (settings-max-tokens settings)
                     "system" system
                     "messages" (anthropic-messages-json messages)
                     "stream" t)))
    (when tools
      (setf (gethash "tools" body) (anthropic-tools-json tools)))
    (when budget
      (setf (gethash "thinking" body)
            (jobj "type" "enabled" "budget_tokens" budget)))
    (when (and (settings-temperature settings) (not budget))
      (setf (gethash "temperature" body) (settings-temperature settings)))
    body))

(defun anthropic-block (blocks index)
  (or (gethash index blocks)
      (setf (gethash index blocks)
            (jobj "type" "unknown" "partial" '() "initial" nil))))

(defun anthropic-full-turn (data on-text &optional on-reasoning)
  (let ((text-parts '())
        (reasoning-parts '())
        (calls '()))
    (let ((content (jget data "content")))
      (when (vectorp content)
        (loop for block across content
              for type = (jget block "type")
              do (cond
                   ((equal type "text")
                    (let ((text (jget block "text")))
                      (when (and (stringp text) (plusp (length text)))
                        (push text text-parts)
                        (funcall on-text text))))
                   ((equal type "thinking")
                    (let ((text (jget block "thinking")))
                      (when (and (stringp text) (plusp (length text)))
                        (push text reasoning-parts)
                        (when on-reasoning
                          (funcall on-reasoning text)))))
                   ((equal type "tool_use")
                    (let* ((input (jget block "input"))
                           (input (if (hash-table-p input)
                                      input
                                      (make-hash-table :test 'equal))))
                      (push (make-tool-call
                             :id (or (let ((identifier (jget block "id")))
                                       (and (stringp identifier) identifier))
                                     (next-tool-call-id))
                             :name (or (let ((name (jget block "name")))
                                         (and (stringp name) name))
                                       "")
                             :arguments (encode-json input))
                            calls)))))))
    (make-chat-turn :text (text-join text-parts)
                    :reasoning (text-join reasoning-parts)
                    :tool-calls (nreverse calls)
                    :usage (jget data "usage"))))

(defun anthropic-turn (provider settings system messages tools on-text
                       &key on-reasoning)
  (let ((blocks (make-hash-table :test 'eql))
        (order '())
        (text-parts '())
        (reasoning-parts '())
        (usage nil)
        (full-turn nil))
    (flet ((handle (data)
             (when (hash-table-p data)
               (let ((type (jget data "type"))
                     (error-message (error-object-message data)))
                 (when error-message
                   (error 'provider-error :message error-message))
                 (cond
                   ((equal type "error")
                    (error 'provider-error
                           :message (or (error-object-message data)
                                        "Anthropic returned an error event.")))
                   ((equal type "message_start")
                    (let* ((message (jget data "message"))
                           (event-usage (jget message "usage")))
                      (when (hash-table-p event-usage)
                        (setf usage (merge-usage usage event-usage)))))
                   ((equal type "content_block_start")
                    (let* ((index (jget data "index"))
                           (content-block (jget data "content_block"))
                           (block (anthropic-block blocks index))
                           (block-type (jget content-block "type")))
                      (setf (gethash "type" block) block-type)
                      (cond
                        ((equal block-type "tool_use")
                         (let ((call (make-tool-call
                                      :id (or (let ((identifier (jget content-block "id")))
                                                (and (stringp identifier) identifier))
                                              (next-tool-call-id))
                                      :name (or (let ((name (jget content-block "name")))
                                                  (and (stringp name) name))
                                                "")
                                      :arguments "")))
                           (setf (gethash "call" block) call)
                           (setf (gethash "initial" block)
                                 (jget content-block "input"))
                           (push index order)))
                        ((equal block-type "text")
                         (let ((text (jget content-block "text")))
                           (when (and (stringp text) (plusp (length text)))
                             (push text text-parts)
                             (funcall on-text text))))
                        ((equal block-type "thinking")
                         (let ((text (jget content-block "thinking")))
                           (when (and (stringp text) (plusp (length text)))
                             (push text reasoning-parts)
                             (when on-reasoning
                               (funcall on-reasoning text))))))))
                   ((equal type "content_block_delta")
                    (let* ((index (jget data "index"))
                           (delta (jget data "delta"))
                           (block (anthropic-block blocks index))
                           (delta-type (jget delta "type")))
                      (cond
                        ((equal delta-type "text_delta")
                         (let ((text (jget delta "text")))
                           (when (and (stringp text) (plusp (length text)))
                             (push text text-parts)
                             (funcall on-text text))))
                        ((equal delta-type "input_json_delta")
                         (let ((partial (jget delta "partial_json")))
                           (when (stringp partial)
                             (push partial (gethash "partial" block)))))
                        ((equal delta-type "thinking_delta")
                         (let ((text (jget delta "thinking")))
                           (when (and (stringp text) (plusp (length text)))
                             (push text reasoning-parts)
                             (when on-reasoning
                               (funcall on-reasoning text)))))
                        (t nil))))
                   ((equal type "message_delta")
                    (let ((event-usage (jget data "usage")))
                      (when (hash-table-p event-usage)
                        (setf usage (merge-usage usage event-usage)))))
                   ((or (equal type "message_stop")
                        (equal type "ping"))
                    nil)
                   ((or (null type)
                        (and (stringp type) (string-empty-p type)))
                    (when (vectorp (jget data "content"))
                      (setf full-turn
                            (anthropic-full-turn data on-text on-reasoning))))
                   (t nil))))))
      (post-json-stream (request-url provider)
                        (encode-json (anthropic-request-body settings system messages tools))
                        (request-headers provider)
                        #'handle
                        :idle-timeout (settings-http-idle-timeout settings)))
    (or (and full-turn
            (let ((usage (merge-usage usage (chat-turn-usage full-turn))))
              (when usage
                (setf (chat-turn-usage full-turn) usage)))
            full-turn)
        (let ((tool-calls
                (loop for index in (sort (copy-list order) #'<)
                      for block = (gethash index blocks)
                      for call = (gethash "call" block)
                      for partial = (apply #'concat
                                           (nreverse (gethash "partial" block)))
                      for initial = (gethash "initial" block)
                      do (when (string-empty-p (tool-call-name call))
                           (error 'provider-error
                                  :message "Anthropic returned a tool_use block without a name."))
                         (setf (tool-call-arguments call)
                               (cond
                                 ((not (string-empty-p partial)) partial)
                                 ((and (hash-table-p initial)
                                       (plusp (hash-table-count initial)))
                                  (encode-json initial))
                                 (t "{}")))
                      collect call)))
          (make-chat-turn :text (text-join text-parts)
                          :reasoning (text-join reasoning-parts)
                          :tool-calls tool-calls
                          :usage usage)))))

;;;; Entry point

(defun chat (provider settings system messages tools on-text
            &key on-reasoning)
  (let ((turn
          (handler-case
              (cond
                ((string= (provider-api provider) "openai")
                 (openai-turn provider settings system messages tools on-text
                              :on-reasoning on-reasoning))
                ((string= (provider-api provider) "anthropic")
                 (anthropic-turn provider settings system messages tools on-text
                                 :on-reasoning on-reasoning))
                (t
                 (error 'provider-error
                        :message (format nil "Unsupported provider API ~S."
                                         (provider-api provider)))))
            (harness-interrupted (condition)
              (error condition))
            (provider-error (condition)
              (error condition))
            (error (condition)
              (error 'provider-error
                     :message (format nil "~A request failed: ~A"
                                      (provider-label provider)
                                      condition))))))
    (when (and (string-empty-p (chat-turn-text turn))
               (null (chat-turn-tool-calls turn)))
      (error 'provider-error
             :message (format nil "~A returned no text and no tool calls."
                              (provider-label provider))))
    turn))
