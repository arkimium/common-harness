(in-package #:common-harness)

(defparameter +version+ "0.0.5-patch4")
(defparameter +release-name+ "Common Harness v0.0.5-patch4 - TALOS")
(defparameter *user-agent* "common-harness/0.0.5-patch4")

;;;; Provider catalog

(defstruct provider
  name
  label
  api
  base-url
  api-key-envs
  default-model
  max-tokens-param
  echo-reasoning
  api-key-required
  headers
  credential-key
  thinking-style
  (stream-usage t)
  models
  input-cost
  output-cost
  model-costs
  capabilities
  model-capabilities
  asr-model
  tts-model
  ocr-model)

;;;; Model capabilities (search & fetch, file parsing & OCR, ASR & TTS)

(defparameter *capability-names* '("search" "fetch" "file-parse" "ocr" "asr" "tts"))

(defun normalize-capability (value)
  (let ((name (string-downcase (trim-string (format nil "~A" value)))))
    (setf name (substitute #\- #\_ name))
    (cond
      ((member name '("search" "web-search" "web-search-tool") :test #'string=) "search")
      ((member name '("fetch" "web-fetch" "web-fetch-tool" "url-fetch") :test #'string=) "fetch")
      ((member name '("file-parse" "file-parsing" "parse-file" "parse" "file") :test #'string=) "file-parse")
      ((member name '("ocr" "image-ocr") :test #'string=) "ocr")
      ((member name '("asr" "speech-to-text" "transcribe" "transcription") :test #'string=) "asr")
      ((member name '("tts" "text-to-speech" "speech" "synthesize") :test #'string=) "tts")
      (t
       (error 'settings-error
              :message (format nil "Unknown model capability ~S. Valid capabilities: ~{~A~^, ~}."
                               value *capability-names*))))))

(defun capability-keyword (name)
  (intern (string-upcase name) :keyword))

(defun capability-keyword-name (keyword)
  (string-downcase (symbol-name keyword)))

(defun parse-capability-list (values label)
  (let ((names '()))
    (flet ((add (value)
             (let ((normalized (normalize-capability value)))
               (pushnew normalized names :test #'string=))))
      (cond
        ((null values) nil)
        ((stringp values)
         (dolist (part (split-string values #\,))
           (let ((trimmed (trim-string part)))
             (dolist (word (if (find #\Space trimmed)
                               (remove "" (split-string trimmed #\Space)
                                       :test #'string=)
                               (list trimmed)))
               (unless (string-empty-p word)
                 (add word))))))
        ((vectorp values)
         (loop for item across values
               do (unless (stringp item)
                    (error 'settings-error
                           :message (format nil "~A entries must be strings." label)))
                  (add item)))
        ((listp values)
         (dolist (item values) (add item)))
        (t
         (error 'settings-error
                :message (format nil "~A must be an array of capability names." label)))))
    (mapcar #'capability-keyword (nreverse names))))

(defun parse-capability-spec (value label)
  (cond
    ((or (null value) (eq value :false) (eq value :null)) nil)
    ((eq value t) (mapcar #'capability-keyword *capability-names*))
    ((stringp value)
     (if (string-equal (trim-string value) "none")
         nil
         (parse-capability-list value label)))
    ((vectorp value) (parse-capability-list value label))
    ((hash-table-p value)
     (let ((names '()))
       (maphash
        (lambda (name enabled)
          (let ((normalized (normalize-capability name)))
            (cond
              ((eq enabled t) (pushnew normalized names :test #'string=))
              ((or (eq enabled :false) (eq enabled :null) (null enabled)) nil)
              (t (error 'settings-error
                        :message (format nil "~A.~A must be true or false."
                                         label name))))))
        value)
       (mapcar #'capability-keyword (nreverse names))))
    (t
     (error 'settings-error
            :message (format nil "~A must be a capability array, object, string, or boolean." label)))))

(defparameter *default-model-capability-rules*
  ;; Model-name fragments mapped to capabilities. Providers that expose
  ;; multimodal/search models get the corresponding tools when that model is
  ;; active; every model can be overridden per provider in settings.
  '(("gemini" :search :fetch :file-parse :ocr :asr :tts)
    ("gpt-6" :search :fetch :file-parse :ocr :asr :tts)
    ("gpt-5" :search :fetch :file-parse :ocr :asr :tts)
    ("gpt-4o" :search :fetch :file-parse :ocr :asr :tts)
    ("gpt-4.1" :search :fetch :file-parse :ocr :asr :tts)
    ("qwen" :search :fetch :file-parse :ocr :asr :tts)
    ("minimax" :search :fetch :file-parse :ocr :asr :tts)
    ("m4" :search :fetch :file-parse :ocr :asr :tts)
    ("claude" :search :fetch :file-parse :ocr)
    ("kimi" :search :fetch :file-parse :ocr)
    ("glm" :search :fetch :file-parse :ocr)
    ("grok" :search :fetch :file-parse :ocr)
    ("big-pickle" :search :fetch :file-parse :ocr)
    ("deepseek" :search :fetch :file-parse)
    ("gpt-oss" :search :fetch :file-parse)
    ("gemma" :file-parse)
    ("llama" :file-parse)))

(defun default-model-capabilities (provider-name model)
  (let* ((provider (string-downcase (or provider-name "")))
         (model-id (string-downcase (or model "")))
         (matched
           (loop for rule in *default-model-capability-rules*
                 for fragment = (first rule)
                 when (search fragment model-id)
                   return (rest rule))))
    (or matched
        (cond
          ((member provider '("openai" "google" "qwen" "minimax" "vercel") :test #'string=)
           '(:search :fetch :file-parse :ocr :asr :tts))
          ((member provider '("claude" "kimi" "kimi-cn" "zai" "xai" "github" "opencode" "openrouter")
                   :test #'string=)
           '(:search :fetch :file-parse :ocr))
          ((member provider '("deepseek" "huggingface" "nvidia") :test #'string=)
           '(:search :fetch :file-parse))
          (t nil)))))

(defun model-capabilities (provider &optional model)
  "Return the deduplicated capability keyword list for PROVIDER and MODEL."
  (let* ((provider-object (and (typep provider 'provider) provider))
         (provider-name (if provider-object
                            (provider-name provider-object)
                            (format nil "~A" provider)))
         (model-id (or model
                       (and provider-object (provider-default-model provider-object))
                       ""))
         (base (default-model-capabilities provider-name model-id))
         (provider-caps (and provider-object (provider-capabilities provider-object)))
         (wildcard (and provider-object
                        (cdr (assoc "*" (provider-model-capabilities provider-object)
                                    :test #'string=))))
         (model-caps (and provider-object
                          (cdr (assoc model-id
                                      (provider-model-capabilities provider-object)
                                      :test #'string=)))))
    (remove-duplicates (append base provider-caps wildcard model-caps)
                       :test #'eq)))

(defun settings-model-capabilities (settings)
  (model-capabilities (settings-provider settings)
                      (settings-model settings)))

(defun model-capability-p (settings capability)
  (let ((keyword (if (keywordp capability)
                     capability
                     (capability-keyword (normalize-capability capability)))))
    (not (null (member keyword (settings-model-capabilities settings)
                       :test #'eq)))))

(defparameter *default-provider-pricing*
  ;; Approximate USD prices per 1M tokens for each provider's default model.
  ;; Override with providers.<name>.pricing / model_pricing in settings.
  '(("kimi" . (0.6 . 2.5))
    ("kimi-cn" . (0.6 . 2.5))
    ("minimax" . (0.3 . 1.2))
    ("deepseek" . (0.5 . 2.0))
    ("qwen" . (0.4 . 1.2))
    ("zai" . (0.6 . 2.2))
    ("xai" . (3.0 . 15.0))
    ("nvidia" . (0.2 . 0.6))
    ("openrouter" . (1.0 . 3.0))
    ("vercel" . (2.5 . 10.0))
    ("google" . (0.1 . 0.4))
    ("opencode" . (0.2 . 0.8))
    ("claude" . (3.0 . 15.0))
    ("openai" . (2.5 . 10.0))
    ("github" . (0.0 . 0.0))
    ("huggingface" . (0.2 . 0.6))
    ("ollama" . (0.0 . 0.0))
    ("lm-studio" . (0.0 . 0.0))))

(defun default-provider-catalog ()
  (let ((providers
          (list
   (make-provider
    :name "kimi" :label "Kimi" :api "openai"
    :base-url "https://api.moonshot.ai/v1"
    :api-key-envs '("MOONSHOT_API_KEY" "KIMI_API_KEY")
    :default-model "kimi-k3.1-pro"
    :max-tokens-param "max_tokens"
    :echo-reasoning t
    :thinking-style "reasoning_effort"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "kimi-cn" :label "Kimi (China)" :api "openai"
    :base-url "https://api.moonshot.cn/v1"
    :api-key-envs '("MOONSHOT_API_KEY" "KIMI_API_KEY")
    :default-model "kimi-k3.1-pro"
    :max-tokens-param "max_tokens"
    :echo-reasoning t
    :thinking-style "reasoning_effort"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "minimax" :label "MiniMax" :api "openai"
    :base-url "https://api.minimax.io/v1"
    :api-key-envs '("MINIMAX_API_KEY")
    :default-model "MiniMax-M4"
    :max-tokens-param "max_completion_tokens"
    :echo-reasoning t
    :thinking-style "none"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "deepseek" :label "DeepSeek" :api "openai"
    :base-url "https://api.deepseek.com/v1"
    :api-key-envs '("DEEPSEEK_API_KEY")
    :default-model "deepseek-v4-pro"
    :max-tokens-param "max_tokens"
    :echo-reasoning t
    :thinking-style "reasoning_effort"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "qwen" :label "Qwen" :api "openai"
    :base-url "https://dashscope-intl.aliyuncs.com/compatible-mode/v1"
    :api-key-envs '("DASHSCOPE_API_KEY")
    :default-model "qwen3.7-plus"
    :max-tokens-param "max_tokens"
    :thinking-style "none"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "zai" :label "Z.AI GLM" :api "openai"
    :base-url "https://api.z.ai/api/paas/v4"
    :api-key-envs '("ZAI_API_KEY" "Z_AI_API_KEY" "ZHIPUAI_API_KEY")
    :default-model "glm-5.4"
    :max-tokens-param "max_tokens"
    :echo-reasoning t
    :thinking-style "zai"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "xai" :label "xAI" :api "openai"
    :base-url "https://api.x.ai/v1"
    :api-key-envs '("XAI_API_KEY")
    :default-model "grok-4.7"
    :max-tokens-param "max_tokens"
    :thinking-style "reasoning_effort"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "nvidia" :label "NVIDIA NIM" :api "openai"
    :base-url "https://integrate.api.nvidia.com/v1"
    :api-key-envs '("NVIDIA_API_KEY" "NVIDIA_NIM_API_KEY")
    :default-model "nvidia/llama-3.1-70b-instruct"
    :max-tokens-param "max_tokens"
    :thinking-style "none"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "openrouter" :label "OpenRouter" :api "openai"
    :base-url "https://openrouter.ai/api/v1"
    :api-key-envs '("OPENROUTER_API_KEY")
    :default-model "openrouter/auto"
    :max-tokens-param "max_tokens"
    :thinking-style "reasoning_effort"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "vercel" :label "Vercel AI Gateway" :api "openai"
    :base-url "https://ai-gateway.vercel.sh/v1"
    :api-key-envs '("AI_GATEWAY_API_KEY" "VERCEL_OIDC_TOKEN")
    :default-model "openai/gpt-6-astra"
    :max-tokens-param "max_completion_tokens"
    :thinking-style "reasoning_effort"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "google" :label "Google Gemini" :api "openai"
    :base-url "https://generativelanguage.googleapis.com/v1beta/openai"
    :api-key-envs '("GEMINI_API_KEY" "GOOGLE_API_KEY")
    :default-model "gemini-3.6-flash"
    :max-tokens-param "max_tokens"
    :thinking-style "reasoning_effort"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "opencode" :label "OpenCode Zen" :api "openai"
    :base-url "https://opencode.ai/inference/openai/v1"
    :api-key-envs '("OPENCODE_API_KEY")
    :default-model "big-pickle"
    :max-tokens-param "max_tokens"
    :echo-reasoning t
    :thinking-style "reasoning_effort"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "claude" :label "Anthropic Claude" :api "anthropic"
    :base-url "https://api.anthropic.com"
    :api-key-envs '("ANTHROPIC_API_KEY")
    :default-model "claude-sonnet-5"
    :max-tokens-param "max_tokens"
    :thinking-style "none"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "openai" :label "OpenAI" :api "openai"
    :base-url "https://api.openai.com/v1"
    :api-key-envs '("OPENAI_API_KEY")
    :default-model "gpt-6-astra"
    :max-tokens-param "max_completion_tokens"
    :thinking-style "reasoning_effort"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "github" :label "GitHub Copilot" :api "openai"
    :base-url "https://api.githubcopilot.com"
    :api-key-envs '("GITHUB_TOKEN" "GH_TOKEN")
    :default-model "claude-sonnet-5"
    :max-tokens-param "max_tokens"
    :thinking-style "none"
    :api-key-required t
    :headers (list (cons "Copilot-Integration-Id" "copilot-developer-cli")
                   (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "huggingface" :label "Hugging Face" :api "openai"
    :base-url "https://router.huggingface.co/v1"
    :api-key-envs '("HF_TOKEN" "HUGGING_FACE_HUB_TOKEN")
    :default-model "openai/gpt-oss-120b"
    :max-tokens-param "max_tokens"
    :thinking-style "none"
    :api-key-required t
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "ollama" :label "Ollama" :api "openai"
    :base-url "http://127.0.0.1:11434/v1"
    :api-key-envs '("OLLAMA_API_KEY")
    :default-model "gemma4:31b"
    :max-tokens-param "max_tokens"
    :thinking-style "none"
    :api-key-required nil
    :headers (list (cons "User-Agent" *user-agent*)))
   (make-provider
    :name "lm-studio" :label "LM Studio" :api "openai"
    :base-url "http://127.0.0.1:1234/v1"
    :api-key-envs nil
    :default-model "local-model"
    :max-tokens-param "max_tokens"
    :thinking-style "none"
    :api-key-required nil
    :headers (list (cons "User-Agent" *user-agent*))))))
    (dolist (provider providers)
      (let ((rates (cdr (assoc (provider-name provider)
                               *default-provider-pricing*
                               :test #'string=))))
        (when rates
          (setf (provider-input-cost provider) (car rates)
                (provider-output-cost provider) (cdr rates)))))
    providers))

(defun clone-provider (provider)
  (make-provider
   :name (provider-name provider)
   :label (provider-label provider)
   :api (provider-api provider)
   :base-url (provider-base-url provider)
   :api-key-envs (copy-list (provider-api-key-envs provider))
   :default-model (provider-default-model provider)
   :max-tokens-param (provider-max-tokens-param provider)
   :echo-reasoning (provider-echo-reasoning provider)
   :api-key-required (provider-api-key-required provider)
   :headers (copy-tree (provider-headers provider))
   :credential-key (provider-credential-key provider)
   :thinking-style (provider-thinking-style provider)
   :stream-usage (provider-stream-usage provider)
   :models (copy-list (provider-models provider))
   :input-cost (provider-input-cost provider)
   :output-cost (provider-output-cost provider)
   :model-costs (copy-tree (provider-model-costs provider))
   :capabilities (copy-list (provider-capabilities provider))
   :model-capabilities (copy-tree (provider-model-capabilities provider))
   :asr-model (provider-asr-model provider)
   :tts-model (provider-tts-model provider)
   :ocr-model (provider-ocr-model provider)))

(defun provider-api-key (provider)
  (or (provider-credential-key provider)
      (getenv-any (provider-api-key-envs provider))))

(defun provider-credential-source (provider)
  (cond
    ((provider-credential-key provider) :stored)
    ((getenv-any (provider-api-key-envs provider)) :env)
    ((provider-api-key-required provider) :missing)
    (t :none)))

(defun provider-authorized-p (provider)
  "True when the provider can be used: keyless local/custom or a key is set."
  (or (not (provider-api-key-required provider))
      (not (null (provider-api-key provider)))))

(defun provider-cost-rates (provider &optional model)
  "Return (INPUT . OUTPUT) USD per million tokens for MODEL, or NIL if unknown."
  (or (and model
           (let ((entry (assoc model (provider-model-costs provider)
                               :test #'string=)))
             (and entry (cdr entry))))
      (when (and (provider-input-cost provider)
                 (provider-output-cost provider))
        (cons (provider-input-cost provider)
              (provider-output-cost provider)))))

(defparameter *provider-aliases*
  '(("z.ai" . "zai")
    ("z-ai" . "zai")
    ("glm" . "zai")
    ("zhipu" . "zai")
    ("lmstudio" . "lm-studio")
    ("lm_studio" . "lm-studio")
    ("nvidia-nim" . "nvidia")
    ("nvidia_nim" . "nvidia")
    ("opencode-zen" . "opencode")
    ("moonshot" . "kimi")
    ("moonshot-cn" . "kimi-cn")))

(defun provider-name-list (providers)
  (sort (loop for name being the hash-keys of providers collect name)
        #'string<))

(defun lookup-provider (providers name)
  (when (stringp name)
    (let* ((key (string-downcase (trim-string name)))
           (alias (cdr (assoc key *provider-aliases* :test #'string=))))
      (or (gethash key providers)
          (and alias (gethash alias providers))))))

(defun apply-provider-override (provider override)
  (unless (hash-table-p override)
    (error 'settings-error
           :message (format nil "Provider override for ~A must be an object."
                            (provider-name provider))))
  (let ((base-url (jget override "base_url")))
    (when (and base-url (not (stringp base-url)))
      (error 'settings-error :message "provider.base_url must be a string."))
    (when (stringp base-url)
      (when (string-empty-p base-url)
        (error 'settings-error :message "provider.base_url cannot be empty."))
      (setf (provider-base-url provider) base-url)))
  (let ((model (jget override "model")))
    (when (and model (not (stringp model)))
      (error 'settings-error :message "provider.model must be a string."))
    (when (stringp model)
      (when (string-empty-p model)
        (error 'settings-error :message "provider.model cannot be empty."))
      (setf (provider-default-model provider) model)))
  (let ((api (jget override "api")))
    (when (stringp api)
      (unless (member api '("openai" "anthropic") :test #'string=)
        (error 'settings-error
               :message "provider.api must be \"openai\" or \"anthropic\"."))
      (setf (provider-api provider) api)))
  (let ((label (jget override "label")))
    (when (stringp label)
      (setf (provider-label provider) label)))
  (let* ((plural (jget override "api_key_envs" :common-harness-missing))
         (singular (jget override "api_key_env" :common-harness-missing))
         (envs (if (eq plural :common-harness-missing) singular plural)))
    (cond
      ((eq envs :common-harness-missing))
      ((eq envs :null)
       (setf (provider-api-key-envs provider) nil))
      ((stringp envs)
       (when (string-empty-p envs)
         (error 'settings-error
                :message "api_key_env cannot be empty."))
       (setf (provider-api-key-envs provider) (list envs)))
      ((vectorp envs)
       (setf (provider-api-key-envs provider)
             (loop for env across envs
                   do (unless (and (stringp env)
                                   (not (string-empty-p env)))
                        (error 'settings-error
                               :message "api_key_env entries must be non-empty strings."))
                   collect env)))
      (t
       (error 'settings-error
              :message "provider.api_key_env must be a string or array."))))
  (let ((param (jget override "max_tokens_param")))
    (when (stringp param)
      (setf (provider-max-tokens-param provider) param)))
  (let ((echo (jget override "echo_reasoning" :common-harness-missing)))
    (cond ((eq echo :common-harness-missing))
          ((eq echo t) (setf (provider-echo-reasoning provider) t))
          ((eq echo :false) (setf (provider-echo-reasoning provider) nil))
          (t (error 'settings-error
                    :message "provider.echo_reasoning must be a boolean."))))
  (let ((required (jget override "api_key_required" :common-harness-missing)))
    (cond ((eq required :common-harness-missing))
          ((eq required t) (setf (provider-api-key-required provider) t))
          ((eq required :false) (setf (provider-api-key-required provider) nil))
          (t (error 'settings-error
                    :message "provider.api_key_required must be a boolean."))))
  (let ((thinking-style (jget override "thinking_style")))
    (when thinking-style
      (unless (and (stringp thinking-style)
                   (member (string-downcase thinking-style)
                           '("reasoning_effort" "zai" "thinking" "none")
                           :test #'string=))
        (error 'settings-error
               :message "provider.thinking_style must be reasoning_effort, zai, thinking, or none."))
      (setf (provider-thinking-style provider)
            (string-downcase thinking-style))))
  (let ((stream-usage (jget override "stream_usage" :common-harness-missing)))
    (cond ((eq stream-usage :common-harness-missing))
          ((eq stream-usage t) (setf (provider-stream-usage provider) t))
          ((eq stream-usage :false) (setf (provider-stream-usage provider) nil))
          (t (error 'settings-error
                    :message "provider.stream_usage must be a boolean."))))
  (labels ((pricing-pair (object label)
             (unless (hash-table-p object)
               (error 'settings-error
                      :message (format nil "~A must be an object with input and output numbers." label)))
             (let* ((input (settings-number-or-nil object "input"))
                    (output (settings-number-or-nil object "output"))
                    (currency-value (jget object "currency"))
                    (currency
                      (cond
                        ((or (null currency-value) (eq currency-value :null)
                             (eq currency-value :common-harness-missing))
                         "USD")
                        (t
                         (or (parse-currency-code currency-value)
                             (error 'settings-error
                                    :message (format nil "~A.currency must be one of: ~{~A~^, ~}."
                                                     label *supported-currencies*)))))))
               (unless (and input output)
                 (error 'settings-error
                        :message (format nil "~A needs numeric input and output prices per 1M tokens." label)))
               (cons (currency-to-usd input currency)
                     (currency-to-usd output currency)))))
    (let ((pricing (jget override "pricing")))
      (when pricing
        (let ((pair (pricing-pair pricing "provider.pricing")))
          (setf (provider-input-cost provider) (car pair)
                (provider-output-cost provider) (cdr pair)))))
    (let ((model-pricing (jget override "model_pricing")))
      (when model-pricing
        (unless (hash-table-p model-pricing)
          (error 'settings-error :message "provider.model_pricing must be an object."))
        (let ((entries
                (loop for model being the hash-keys of model-pricing
                      collect (cons model
                                    (pricing-pair (gethash model model-pricing)
                                                  (format nil "model_pricing.~A" model))))))
          (setf (provider-model-costs provider) entries)))))
  (let ((capabilities (jget override "capabilities" :common-harness-missing)))
    (cond
      ((eq capabilities :common-harness-missing))
      ((eq capabilities :null)
       (setf (provider-capabilities provider) nil))
      (t
       (setf (provider-capabilities provider)
             (parse-capability-spec capabilities
                                    (format nil "providers.~A.capabilities"
                                            (provider-name provider)))))))
  (let ((model-capabilities (jget override "model_capabilities" :common-harness-missing)))
    (cond
      ((eq model-capabilities :common-harness-missing))
      ((eq model-capabilities :null)
       (setf (provider-model-capabilities provider) nil))
      ((hash-table-p model-capabilities)
       (setf (provider-model-capabilities provider)
             (loop for model-id being the hash-keys of model-capabilities
                   collect (cons model-id
                                 (parse-capability-spec
                                  (gethash model-id model-capabilities)
                                  (format nil "providers.~A.model_capabilities.~A"
                                          (provider-name provider) model-id))))))
      (t
       (error 'settings-error
              :message (format nil "providers.~A.model_capabilities must be an object."
                               (provider-name provider))))))
  (dolist (key '("asr_model" "tts_model" "ocr_model"))
    (let ((value (jget override key :common-harness-missing)))
      (cond
        ((eq value :common-harness-missing))
        ((eq value :null)
         (cond
           ((string= key "asr_model") (setf (provider-asr-model provider) nil))
           ((string= key "tts_model") (setf (provider-tts-model provider) nil))
           ((string= key "ocr_model") (setf (provider-ocr-model provider) nil))))
        ((stringp value)
         (when (string-empty-p value)
           (error 'settings-error
                  :message (format nil "providers.~A.~A cannot be empty."
                                   (provider-name provider) key)))
         (cond
           ((string= key "asr_model") (setf (provider-asr-model provider) value))
           ((string= key "tts_model") (setf (provider-tts-model provider) value))
           ((string= key "ocr_model") (setf (provider-ocr-model provider) value))))
        (t
         (error 'settings-error
                :message (format nil "providers.~A.~A must be a string."
                                 (provider-name provider) key))))))
  (let ((headers (jget override "headers")))
    (when headers
      (unless (hash-table-p headers)
        (error 'settings-error :message "provider.headers must be an object."))
      (maphash
       (lambda (name value)
         (unless (and (stringp name) (stringp value))
           (error 'settings-error
                  :message "provider.headers values must be strings."))
         (when (or (find #\Newline name)
                   (find #\Return name)
                   (find #\" name))
           (error 'settings-error
                  :message "provider.header names cannot contain quotes or newlines."))
         (let ((pair (assoc name (provider-headers provider) :test #'string-equal)))
           (if pair
               (setf (cdr pair) value)
               (push (cons name value) (provider-headers provider)))))
       headers)))
  provider)

(defun build-providers (raw)
  (let ((providers (make-hash-table :test 'equal)))
    (dolist (provider (default-provider-catalog))
      (setf (gethash (provider-name provider) providers)
            (clone-provider provider)))
    (let ((overrides (jget raw "providers")))
      (when overrides
        (unless (hash-table-p overrides)
          (error 'settings-error :message "\"providers\" must be an object."))
        (maphash
         (lambda (name override)
           (let* ((key (string-downcase name))
                  (provider
                    (or (gethash key providers)
                        (make-provider
                         :name key
                         :label name
                         :api "openai"
                         :base-url nil
                         :api-key-envs nil
                         :default-model nil
                         :max-tokens-param "max_tokens"
                         :api-key-required t
                         :headers nil
                         :thinking-style "none"
                         :stream-usage t))))
             (apply-provider-override provider override)
             (unless (and (provider-base-url provider)
                          (not (string-empty-p (provider-base-url provider))))
               (error 'settings-error
                      :message (format nil "Provider ~A needs a base_url." name)))
             (setf (gethash key providers) provider)))
         overrides)))
    providers))

;;;; Settings object

(defstruct settings
  path
  raw
  providers
  provider
  provider-name
  model
  identity-user
  identity-assistant
  agent
  agents
  thinking
  context-length
  permissions
  max-steps
  max-tokens
  temperature
  skills-dirs
  managed-skills-dir
  sessions-dir
  credentials-path
  credentials
  color
  theme
  currency
  dialog-style
  auto-compaction
  compression
  compression-threshold
  compression-keep-turns
  compression-max-tokens
  notices
  warnings
  hide-thinking
  http-idle-timeout
  session-sharing
  session-retention-days
  transport
  steering-mode
  follow-up-mode
  terminal-progress
  prompt-history
  fast-mode
  ultrafast-mode
  timeout
  max-output-chars)

(defun resolve-settings-path (explicit)
  (let ((from-environment (getenv-any '("COMMON_HARNESS_SETTINGS"
                                        "LISP_AGENT_SETTINGS"))))
    (cond
      ((and explicit
            (or (pathnamep explicit)
                (not (string-empty-p explicit))))
       (expand-path explicit))
      (from-environment
       (expand-path from-environment))
      ((probe-file "settings.json")
       (expand-path "settings.json"))
      (t
       (default-settings-path)))))

(defun write-settings-file (path raw)
  (ensure-directories-exist path)
  (let* ((temporary
           (merge-pathnames
            (format nil ".~A.tmp" (file-namestring path))
            (uiop:pathname-directory-pathname path)))
         (text (concat (encode-json raw :pretty t) (string #\Newline))))
    (with-open-file (stream temporary
                            :direction :output
                            :if-exists :supersede
                            :if-does-not-exist :create
                            :external-format :utf-8)
      (write-string text stream))
    (protect-file temporary)
    (move-file-overwriting-target temporary path)))

(defun default-settings-object ()
  (jobj "provider" "deepseek"
        "identity" (jobj "user" "User"
                         "assistant" "Assistant")
        "agent" (jobj "name" "expert"
                      "thinking" "high"
                      "context_length" 128000
                      "max_steps" 24
                      "max_tokens" 8192)
        "theme" "nascence"
        "currency" "USD"
        "dialog_style" "theme"
        "auto_compaction" t
        "compression" "auto"
        "compression_threshold" 70
        "compression_keep_turns" 2
        "compression_max_tokens" 1024
        "notices" t
        "warnings" t
        "hide_thinking" :false
        "http_idle_timeout" 120
        "session_sharing" :false
        "session_retention_days" 30
        "transport" "auto"
        "steering_mode" "interrupt"
        "follow_up_mode" "auto"
        "terminal_progress" t
        "permission_mode" "ask"
        "permissions" "ask"
        "prompt_history" t
        "compute_speed" "standard"
        "fast_mode" :false
        "ultrafast_mode" :false
        "tools" (jobj "timeout_seconds" 120
                      "max_output_chars" 30000)))

(defun read-settings-file (path)
  (handler-case
      (let ((value (parse-json (uiop:read-file-string path :external-format :utf-8))))
        (unless (hash-table-p value)
          (error 'settings-error
                 :message (format nil "~A must contain a JSON object." path)))
        value)
    (settings-error (condition)
      (error condition))
    (json-error (condition)
      (error 'settings-error
             :message (format nil "~A: ~A" path
                              (common-harness-error-message condition))))
    (error (condition)
      (error 'settings-error
             :message (format nil "Cannot read settings from ~A: ~A"
                              path condition)))))

(defun ensure-settings-file (path)
  (unless (probe-file path)
    (let* ((legacy (legacy-default-settings-path))
           (default (default-settings-path))
           (path-string (namestring (expand-path path)))
           (default-string (namestring (expand-path default))))
      (if (and (probe-file legacy)
               (string= path-string default-string))
          (write-settings-file path (read-settings-file legacy))
          (write-settings-file path (default-settings-object))))))

(defun settings-integer (object key default minimum)
  (let ((value (jget object key :common-harness-missing)))
    (cond
      ((or (eq value :common-harness-missing) (eq value :null))
       default)
      ((integerp value)
       (max minimum value))
      (t
       (error 'settings-error
              :message (format nil "~A must be an integer." key))))))

(defun settings-number-or-nil (object key)
  (let ((value (jget object key :common-harness-missing)))
    (cond
      ((or (eq value :common-harness-missing) (eq value :null))
       nil)
      ((or (integerp value) (floatp value))
       value)
      (t
       (error 'settings-error
              :message (format nil "~A must be a number or null." key))))))

(defun settings-boolean (object key default)
  (let ((value (jget object key :common-harness-missing)))
    (cond
      ((or (eq value :common-harness-missing) (eq value :null)) default)
      ((eq value t) t)
      ((eq value :false) nil)
      (t
       (error 'settings-error
              :message (format nil "~A must be a boolean." key))))))

(defun normalize-thinking (value)
  (let ((normalized (string-downcase (trim-string (or value "")))))
    (unless (member normalized '("low" "high" "max") :test #'string=)
      (error 'settings-error
             :message (format nil "Thinking level must be low, high, or max (got ~S)." value)))
    normalized))

(defun normalize-permissions (value)
  (let ((normalized (string-downcase (trim-string (or value "")))))
    (unless (member normalized '("ask" "allow" "readonly") :test #'string=)
      (error 'settings-error
             :message (format nil "Permissions must be allow, ask, or readonly (got ~S)." value)))
    normalized))

(defun parse-settings-permissions (raw)
  (let ((value (jget raw "permissions" :common-harness-missing)))
    (when (or (eq value :common-harness-missing) (eq value :null) (null value))
      (setf value (jget raw "permission_mode" :common-harness-missing)))
    (cond
      ((or (eq value :common-harness-missing) (eq value :null) (null value))
       "ask")
      ((stringp value)
       (normalize-permissions value))
      ((hash-table-p value)
       (normalize-permissions (or (jget value "mode") "ask")))
      (t
       (error 'settings-error
              :message "\"permissions\" must be a string or object.")))))

(defun normalize-theme (value)
  (let* ((raw (string-downcase (trim-string (or value ""))))
         (normalized (substitute #\- #\_ (substitute #\- #\Space raw)))
         (aliases '(("default" . "nascence")
                    ("github-dark" . "github")
                    ("nightowl" . "night-owl")
                    ("tokyonight" . "tokyo-night")
                    ("foundation" . "the-foundation")
                    ("rhodes" . "rhodes-island")))
         (theme (or (cdr (assoc normalized aliases :test #'string=))
                    normalized)))
    (cond
      ((member theme *theme-names* :test #'string=)
       theme)
      (t
       (error 'settings-error
              :message (format nil "Theme must be one of: ~{~A~^, ~} (got ~S)."
                               *theme-names* value))))))

(defun normalize-currency (value)
  (let ((code (parse-currency-code value)))
    (unless code
      (error 'settings-error
             :message (format nil "Currency must be one of: ~{~A~^, ~} (got ~S)."
                              *supported-currencies* value)))
    code))

(defparameter *dialog-style-names*
  '("theme" "rounded" "square" "double" "heavy" "dashed" "ascii"))

(defun normalize-dialog-style (value)
  (let ((normalized
          (string-downcase
           (substitute #\- #\_ (trim-string (format nil "~A" (or value "theme")))))))
    (unless (member normalized *dialog-style-names* :test #'string=)
      (error 'settings-error
             :message (format nil "Dialog style must be one of: ~{~A~^, ~} (got ~S)."
                              *dialog-style-names* value)))
    normalized))

(defun normalize-compression-mode (value)
  (cond
    ((eq value t) "on")
    ((or (null value) (eq value :false) (eq value :null)) "off")
    ((stringp value)
     (let ((normalized (string-downcase (trim-string value))))
       (cond
         ((string= normalized "auto") "auto")
         ((member normalized '("on" "true" "yes" "enabled" "enable" "1")
                  :test #'string=)
          "on")
         ((member normalized '("off" "false" "no" "disabled" "disable" "0")
                  :test #'string=)
          "off")
         (t
          (error 'settings-error
                 :message (format nil "Compression mode must be auto, on, or off (got ~S)."
                                  value))))))
    (t
     (error 'settings-error
            :message (format nil "Compression mode must be auto, on, or off (got ~S)."
                             value)))))

(defun parse-compression-integer (value)
  (cond
    ((integerp value) value)
    ((floatp value)
     (if (= value (truncate value)) (truncate value) nil))
    (t
     (let ((text (trim-string (format nil "~A" value))))
       (when (string-suffix-p "%" text)
         (setf text (trim-string (subseq text 0 (1- (length text))))))
       (handler-case (parse-integer text)
         (error () nil))))))

(defun normalize-compression-threshold (value)
  (let ((number (parse-compression-integer value)))
    (unless (and (integerp number) (<= 1 number 99))
      (error 'settings-error
             :message (format nil "Compression threshold must be a percentage between 1 and 99 (got ~S)."
                              value)))
    number))

(defun normalize-compression-keep-turns (value)
  (let ((number (parse-compression-integer value)))
    (unless (and (integerp number) (<= 1 number 50))
      (error 'settings-error
             :message (format nil "Compression keep_turns must be an integer between 1 and 50 (got ~S)."
                              value)))
    number))

(defun normalize-compression-max-tokens (value)
  (let ((number (parse-compression-integer value)))
    (unless (and (integerp number) (<= 64 number 16384))
      (error 'settings-error
             :message (format nil "Compression max_tokens must be an integer between 64 and 16384 (got ~S)."
                              value)))
    number))

(defun raw-first-present (raw keys)
  (dolist (key keys :common-harness-missing)
    (let ((value (jget raw key :common-harness-missing)))
      (unless (eq value :common-harness-missing)
        (return-from raw-first-present value)))))

(defun normalize-transport (value)
  (let ((normalized (string-downcase (trim-string (or value "")))))
    (unless (member normalized '("auto" "posix" "powershell" "cmd") :test #'string=)
      (error 'settings-error
             :message (format nil "Transport must be auto, posix, powershell, or cmd (got ~S)."
                              value)))
    normalized))

(defun normalize-steering-mode (value)
  (let ((normalized (string-downcase (trim-string (or value "")))))
    (unless (member normalized '("interrupt" "queue") :test #'string=)
      (error 'settings-error
             :message (format nil "Steering mode must be interrupt or queue (got ~S)." value)))
    normalized))

(defun normalize-follow-up-mode (value)
  (let ((normalized (string-downcase (trim-string (or value "")))))
    (unless (member normalized '("auto" "manual") :test #'string=)
      (error 'settings-error
             :message (format nil "Follow-up mode must be auto or manual (got ~S)." value)))
    normalized))

(defun parse-boolean-text (value)
  (cond
    ((eq value t) t)
    ((or (eq value :false) (null value) (eq value :null)) nil)
    ((stringp value)
     (let ((normalized (string-downcase (trim-string value))))
       (cond
         ((member normalized '("true" "on" "yes" "1") :test #'string=) t)
         ((member normalized '("false" "off" "no" "0") :test #'string=) nil)
         (t (error 'settings-error
                   :message (format nil "Expected true or false (got ~S)." value))))))
    (t
     (error 'settings-error
            :message (format nil "Expected true or false (got ~S)." value)))))

(defun raw-boolean-option (raw key default &optional legacy-ui-key)
  (let ((value (jget raw key :common-harness-missing)))
    (when (eq value :common-harness-missing)
      (let ((ui (jget raw "ui")))
        (when (and legacy-ui-key (hash-table-p ui))
          (setf value (jget ui legacy-ui-key :common-harness-missing)))))
    (cond
      ((or (eq value :common-harness-missing) (eq value :null)) default)
      ((eq value t) t)
      ((eq value :false) nil)
      (t (error 'settings-error
                :message (format nil "~A must be a boolean." key))))))

(defun raw-integer-option (raw key default minimum maximum)
  (let ((value (jget raw key :common-harness-missing)))
    (cond
      ((or (eq value :common-harness-missing) (eq value :null)) default)
      ((integerp value) (min maximum (max minimum value)))
      (t (error 'settings-error
                :message (format nil "~A must be an integer." key))))))

(defun raw-string-option (raw key default &optional legacy-ui-key)
  (let ((value (jget raw key :common-harness-missing)))
    (when (eq value :common-harness-missing)
      (let ((ui (jget raw "ui")))
        (when (and legacy-ui-key (hash-table-p ui))
          (setf value (jget ui legacy-ui-key :common-harness-missing)))))
    (cond
      ((or (eq value :common-harness-missing) (eq value :null)) default)
      ((stringp value) value)
      (t (error 'settings-error
                :message (format nil "~A must be a string." key))))))

(defun resolve-optional-path (raw key default &key directory)
  (let ((value (jget raw key :common-harness-missing)))
    (cond
      ((or (eq value :common-harness-missing) (eq value :null) (null value))
       default)
      ((stringp value)
       (when (string-empty-p value)
         (error 'settings-error :message (format nil "~A cannot be empty." key)))
       (if directory (expand-directory value) (expand-path value)))
      (t
       (error 'settings-error :message (format nil "~A must be a string." key))))))

(defun normalize-speed (value)
  (let ((normalized (string-downcase (trim-string (or value "")))))
    (unless (member normalized '("standard" "fast" "ultrafast") :test #'string=)
      (error 'settings-error
             :message (format nil "Compute speed must be standard, fast, or ultrafast (got ~S)." value)))
    normalized))

(defun resolve-skills-dirs (raw cli-dirs managed-skills-dir)
  (let* ((configured (jget raw "skills_dirs" :common-harness-missing))
         (base
           (cond
             ((eq configured :common-harness-missing)
              (list "./skills" (uiop:native-namestring managed-skills-dir)))
             ((eq configured :null)
              nil)
             ((stringp configured)
              (list configured))
             ((vectorp configured)
              (loop for item across configured
                    do (unless (stringp item)
                         (error 'settings-error
                                :message "skills_dirs entries must be strings."))
                    collect item))
             (t
              (error 'settings-error
                     :message "skills_dirs must be an array of strings."))))
         (all (append cli-dirs base (list (uiop:native-namestring managed-skills-dir))))
         (resolved (mapcar #'expand-directory all)))
    (remove-duplicates resolved :test #'equal :key #'canonical-path-key)))

(defun load-settings (&key settings-path provider model agent thinking
                          context-length permissions skills-dirs no-color)
  (let* ((path (resolve-settings-path settings-path)))
    (ensure-settings-file path)
    (let* ((raw (read-settings-file path))
           (providers (build-providers raw))
           (agents (build-agent-catalog raw))
           (raw-provider (let ((value (jget raw "provider")))
                           (if (stringp value) (string-downcase value) "deepseek")))
           (environment-provider (getenv-any '("COMMON_HARNESS_PROVIDER"
                                               "LISP_AGENT_PROVIDER")))
           (explicit-provider (cond
                                ((and provider (not (string-empty-p provider)))
                                 (string-downcase provider))
                                (environment-provider
                                 (string-downcase environment-provider))
                                (t nil)))
           (requested-provider (or explicit-provider raw-provider))
           (selected (lookup-provider providers requested-provider)))
      (unless selected
        (error 'settings-error
               :message (format nil "Unknown provider ~S. Available: ~{~A~^, ~}."
                                requested-provider (provider-name-list providers))))
      (let* ((top-model (let ((value (jget raw "model")))
                          (and (stringp value)
                               (not (string-empty-p value))
                               value)))
             (environment-model (getenv-any '("COMMON_HARNESS_MODEL"
                                              "LISP_AGENT_MODEL")))
             (raw-provider-selected (lookup-provider providers raw-provider))
             (model-from-file
               (if (and explicit-provider
                        raw-provider-selected
                        (not (string= (provider-name selected)
                                      (provider-name raw-provider-selected))))
                   nil
                   top-model))
             (effective-model (or model environment-model model-from-file
                                  (provider-default-model selected))))
        (unless (and effective-model (not (string-empty-p effective-model)))
          (error 'settings-error
                 :message (format nil "Provider ~A has no default model; set model in settings or pass --model."
                                  (provider-name selected))))
        (let* ((identity (jget raw "identity"))
               (identity (if (hash-table-p identity)
                             identity
                             (make-hash-table :test 'equal)))
               (user-label
                 (handler-case
                     (sanitize-label (or (let ((value (jget identity "user")))
                                           (and (stringp value) value))
                                         "User"))
                   (common-harness-error (condition)
                     (error 'settings-error :message (common-harness-error-message condition)))))
               (assistant-label
                 (handler-case
                     (sanitize-label (or (let ((value (jget identity "assistant")))
                                           (and (stringp value) value))
                                         "Assistant"))
                   (common-harness-error (condition)
                     (error 'settings-error :message (common-harness-error-message condition)))))
               (ui (jget raw "ui"))
               (agent-object (jget raw "agent"))
               (tools (jget raw "tools")))
          (when (and ui (not (hash-table-p ui)))
            (error 'settings-error :message "\"ui\" must be an object."))
          (when (and agent-object (not (hash-table-p agent-object)))
            (error 'settings-error :message "\"agent\" must be an object."))
          (when (and tools (not (hash-table-p tools)))
            (error 'settings-error :message "\"tools\" must be an object."))
          (let* ((requested-agent
                   (cond
                     ((and agent (not (string-empty-p agent))) agent)
                     ((let ((value (jget agent-object "name")))
                        (and (stringp value) (not (string-empty-p value)) value)))
                     (t "expert")))
                 (selected-agent (lookup-agent agents requested-agent)))
            (unless selected-agent
              (error 'settings-error
                     :message (format nil "Unknown agent ~S. Available: ~{~A~^, ~}."
                                      requested-agent (agent-name-list agents))))
            (let* ((raw-thinking (jget agent-object "thinking"))
                   (effective-thinking
                     (normalize-thinking
                      (cond
                        ((and thinking (not (string-empty-p thinking))) thinking)
                        ((stringp raw-thinking) raw-thinking)
                        (t "high"))))
                   (effective-permissions
                     (if (and permissions (not (string-empty-p permissions)))
                         (normalize-permissions permissions)
                         (parse-settings-permissions raw)))
                   (max-tokens (settings-integer agent-object "max_tokens" 8192 1))
                   (context-length
                     (if context-length
                         context-length
                         (settings-integer agent-object "context_length" 128000 1024))))
              (unless (and (integerp context-length) (>= context-length 1024))
                (error 'settings-error
                       :message "agent.context_length must be an integer of at least 1024."))
              (when (<= context-length max-tokens)
                (error 'settings-error
                       :message (format nil "agent.context_length (~D) must be greater than agent.max_tokens (~D)."
                                        context-length max-tokens)))
              (let* ((settings-directory (uiop:pathname-directory-pathname path))
                     (managed-skills-dir (merge-pathnames "skills/" settings-directory))
                     (credentials-path
                       (resolve-optional-path
                        raw "credentials_path"
                        (merge-pathnames "credentials.json" settings-directory)))
                     (sessions-dir
                       (resolve-optional-path
                        raw "sessions_dir"
                        (merge-pathnames "sessions/" settings-directory)
                        :directory t))
                     (credentials (load-credential-store credentials-path))
                     (theme (normalize-theme
                             (raw-string-option raw "theme" "nascence" "theme")))
                     (currency
                       (normalize-currency
                        (raw-string-option raw "currency" "USD")))
                     (dialog-style
                       (normalize-dialog-style
                        (raw-string-option raw "dialog_style" "theme")))
                     (auto-compaction
                       (raw-boolean-option raw "auto_compaction" t "auto_compaction"))
                     (compression
                       (let ((value (raw-first-present
                                     raw
                                     '("compression" "context_compression"
                                       "compression_mode"))))
                         (normalize-compression-mode
                          (if (eq value :common-harness-missing) "auto" value))))
                     (compression-threshold
                       (normalize-compression-threshold
                        (let ((value (raw-first-present
                                      raw
                                      '("compression_threshold"
                                        "context_compression_threshold"
                                        "compression_threshold_percent"
                                        "compression_percent"))))
                          (if (eq value :common-harness-missing) 70 value))))
                     (compression-keep-turns
                       (normalize-compression-keep-turns
                        (let ((value (raw-first-present
                                      raw
                                      '("compression_keep_turns"
                                        "context_compression_keep_turns"
                                        "compression_keep"))))
                          (if (eq value :common-harness-missing) 2 value))))
                     (compression-max-tokens
                       (normalize-compression-max-tokens
                        (let ((value (raw-first-present
                                      raw
                                      '("compression_max_tokens"
                                        "context_compression_max_tokens"))))
                          (if (eq value :common-harness-missing) 1024 value))))
                     (notices (raw-boolean-option raw "notices" t "notices"))
                     (warnings (raw-boolean-option raw "warnings" t "warnings"))
                     (hide-thinking
                       (raw-boolean-option raw "hide_thinking" nil "hide_thinking"))
                     (http-idle-timeout
                       (raw-integer-option raw "http_idle_timeout" 120 1 3600))
                     (session-sharing
                       (raw-boolean-option raw "session_sharing" nil "session_sharing"))
                     (session-retention-days
                       (raw-integer-option raw "session_retention_days" 30 0 36500))
                     (transport
                       (normalize-transport
                        (raw-string-option raw "transport" "auto" "transport")))
                     (steering-mode
                       (normalize-steering-mode
                        (raw-string-option raw "steering_mode" "interrupt" "steering_mode")))
                     (follow-up-mode
                       (normalize-follow-up-mode
                        (raw-string-option raw "follow_up_mode" "auto" "follow_up_mode")))
                     (terminal-progress
                       (raw-boolean-option raw "terminal_progress" t "terminal_progress"))
                     (prompt-history
                       (raw-boolean-option raw "prompt_history" t "prompt_history"))
                     (configured-speed
                       (let ((value (jget raw "compute_speed" :common-harness-missing)))
                         (if (or (eq value :common-harness-missing)
                                 (eq value :null))
                             nil
                             (normalize-speed value))))
                     (fast-mode
                       (if configured-speed
                           (not (string= configured-speed "standard"))
                           (raw-boolean-option raw "fast_mode" nil "fast_mode")))
                     (ultrafast-mode
                       (if configured-speed
                           (string= configured-speed "ultrafast")
                           (raw-boolean-option raw "ultrafast_mode" nil "ultrafast_mode"))))
                (maphash (lambda (name provider-object)
                           (let ((key (credential-store-get credentials name)))
                             (when (and key (not (string-empty-p key)))
                               (setf (provider-credential-key provider-object) key))))
                         providers)
                (let ((settings
                        (make-settings
                         :path path
                         :raw raw
                         :providers providers
                         :provider selected
                         :provider-name (provider-name selected)
                         :model effective-model
                         :identity-user user-label
                         :identity-assistant assistant-label
                         :agent selected-agent
                         :agents agents
                         :thinking effective-thinking
                         :context-length context-length
                         :permissions effective-permissions
                         :max-steps (settings-integer agent-object "max_steps" 24 1)
                         :max-tokens max-tokens
                         :temperature (settings-number-or-nil agent-object "temperature")
                         :skills-dirs (resolve-skills-dirs raw skills-dirs managed-skills-dir)
                         :managed-skills-dir managed-skills-dir
                         :sessions-dir sessions-dir
                         :credentials-path credentials-path
                         :credentials credentials
                         :color (and (not no-color)
                                      (settings-boolean ui "color" t))
                         :theme theme
                         :currency currency
                         :dialog-style dialog-style
                         :auto-compaction auto-compaction
                         :compression compression
                         :compression-threshold compression-threshold
                         :compression-keep-turns compression-keep-turns
                         :compression-max-tokens compression-max-tokens
                         :notices notices
                         :warnings warnings
                         :hide-thinking hide-thinking
                         :http-idle-timeout http-idle-timeout
                         :session-sharing session-sharing
                         :session-retention-days session-retention-days
                         :transport transport
                         :steering-mode steering-mode
                         :follow-up-mode follow-up-mode
                         :terminal-progress terminal-progress
                         :prompt-history prompt-history
                         :fast-mode fast-mode
                         :ultrafast-mode ultrafast-mode
                         :timeout (min 600 (settings-integer tools "timeout_seconds" 120 1))
                         :max-output-chars (settings-integer tools "max_output_chars" 30000 1000))))
                  settings)))))))))

(defun ensure-identity-object (raw)
  (let ((identity (jget raw "identity")))
    (unless (hash-table-p identity)
      (setf identity (make-hash-table :test 'equal))
      (setf (gethash "identity" raw) identity))
    identity))

(defun ensure-raw-object (settings key)
  (let ((raw (settings-raw settings)))
    (let ((object (jget raw key)))
      (unless (hash-table-p object)
        (setf object (make-hash-table :test 'equal))
        (setf (gethash key raw) object))
      object)))

(defun persist-settings (settings)
  (write-settings-file (settings-path settings) (settings-raw settings))
  settings)

(defun update-identity (settings user-label assistant-label)
  (let ((user (sanitize-label user-label))
        (assistant (sanitize-label assistant-label)))
    (let ((identity (ensure-identity-object (settings-raw settings))))
      (setf (gethash "user" identity) user)
      (setf (gethash "assistant" identity) assistant)
      (write-settings-file (settings-path settings) (settings-raw settings)))
    (setf (settings-identity-user settings) user)
    (setf (settings-identity-assistant settings) assistant)
    (values user assistant)))

(defun settings-provider-names (settings)
  (provider-name-list (settings-providers settings)))

(defun require-provider (settings name)
  (let ((provider (lookup-provider (settings-providers settings) name)))
    (unless provider
      (error 'settings-error
             :message (format nil "Unknown provider ~S. Available: ~{~A~^, ~}."
                              name (settings-provider-names settings))))
    provider))

(defun select-settings-provider (settings name &key keep-model)
  (let* ((provider (require-provider settings name))
         (raw (settings-raw settings)))
    (setf (settings-provider settings) provider)
    (setf (settings-provider-name settings) (provider-name provider))
    (unless keep-model
      (setf (settings-model settings) (provider-default-model provider))
      (if (provider-default-model provider)
          (setf (gethash "model" raw) (provider-default-model provider))
          (remhash "model" raw)))
    (setf (gethash "provider" raw) (provider-name provider))
    (persist-settings settings)
    provider))

(defun select-settings-model (settings model)
  (when (string-empty-p model)
    (error 'settings-error :message "Model cannot be empty."))
  (setf (settings-model settings) model)
  (setf (gethash "model" (settings-raw settings)) model)
  (persist-settings settings)
  model)

(defun select-settings-agent (settings name)
  (let ((agent-object (lookup-agent (settings-agents settings) name)))
    (unless agent-object
      (error 'settings-error
             :message (format nil "Unknown agent ~S. Available: ~{~A~^, ~}."
                              name (agent-name-list (settings-agents settings)))))
    (setf (settings-agent settings) agent-object)
    (let ((raw-agent (ensure-raw-object settings "agent")))
      (setf (gethash "name" raw-agent) (agent-profile-name agent-object)))
    (persist-settings settings)
    agent-object))

(defun set-settings-thinking (settings level)
  (let ((normalized (normalize-thinking level)))
    (setf (settings-thinking settings) normalized)
    (let ((raw-agent (ensure-raw-object settings "agent")))
      (setf (gethash "thinking" raw-agent) normalized))
    (persist-settings settings)
    normalized))

(defun set-settings-context-length (settings length)
  (let ((integer (if (integerp length)
                     length
                     (handler-case
                         (parse-integer (trim-string (format nil "~A" length)))
                       (error ()
                         (error 'settings-error :message "Context length must be an integer."))))))
    (when (< integer 1024)
      (error 'settings-error :message "Context length must be at least 1024 tokens."))
    (when (<= integer (settings-max-tokens settings))
      (error 'settings-error
             :message (format nil "Context length must be greater than max_tokens (~D)."
                              (settings-max-tokens settings))))
    (setf (settings-context-length settings) integer)
    (let ((raw-agent (ensure-raw-object settings "agent")))
      (setf (gethash "context_length" raw-agent) integer))
    (persist-settings settings)
    integer))

(defun select-settings-permissions (settings mode)
  (let ((normalized (normalize-permissions mode)))
    (setf (settings-permissions settings) normalized)
    (setf (gethash "permissions" (settings-raw settings)) normalized)
    (setf (gethash "permission_mode" (settings-raw settings)) normalized)
    (persist-settings settings)
    normalized))

(defun normalize-setting-key (key)
  (string-downcase (substitute #\_ #\- (trim-string (or key "")))))

(defun boolean-raw-value (value)
  (if value t :false))

(defun settings-speed-label (settings)
  (cond
    ((settings-ultrafast-mode settings) "ultrafast")
    ((settings-fast-mode settings) "fast")
    (t "standard")))

(defun set-settings-speed (settings speed)
  "Set compute speed (standard, fast, ultrafast) and persist compatibility flags."
  (let ((normalized (normalize-speed speed))
        (raw (settings-raw settings)))
    (setf (settings-fast-mode settings)
          (not (string= normalized "standard"))
          (settings-ultrafast-mode settings)
          (string= normalized "ultrafast"))
    (setf (gethash "compute_speed" raw) normalized
          (gethash "fast_mode" raw) (boolean-raw-value (settings-fast-mode settings))
          (gethash "ultrafast_mode" raw) (boolean-raw-value (settings-ultrafast-mode settings)))
    (persist-settings settings)
    normalized))

(defun parse-setting-boolean (value)
  (if (or (eq value t) (eq value :false) (null value) (eq value :null))
      (parse-boolean-text value)
      (parse-boolean-text value)))

(defun parse-setting-integer (value label)
  (if (integerp value)
      value
      (handler-case
          (parse-integer (trim-string (format nil "~A" value)))
        (error ()
          (error 'settings-error
                 :message (format nil "~A must be an integer." label))))))

(defun set-settings-option (settings key value)
  "Set a user-facing option by its /settings key and persist it.
Returns the normalized value."
  (let ((normalized-key (normalize-setting-key key))
        (raw (settings-raw settings)))
    (flet ((persist (raw-key stored-value)
             (setf (gethash raw-key raw) stored-value)
             (persist-settings settings)))
      (cond
        ((string= normalized-key "theme")
         (let ((theme (normalize-theme (format nil "~A" value))))
           (setf (settings-theme settings) theme)
           (persist "theme" theme)
           theme))
        ((string= normalized-key "currency")
         (let ((currency (normalize-currency value)))
           (setf (settings-currency settings) currency)
           (persist "currency" currency)
           currency))
        ((string= normalized-key "dialog_style")
         (let ((style (normalize-dialog-style value)))
           (setf (settings-dialog-style settings) style)
           (persist "dialog_style" style)
           style))
        ((string= normalized-key "transport")
         (let ((transport (normalize-transport (format nil "~A" value))))
           (setf (settings-transport settings) transport)
           (persist "transport" transport)
           transport))
        ((string= normalized-key "steering_mode")
         (let ((mode (normalize-steering-mode (format nil "~A" value))))
           (setf (settings-steering-mode settings) mode)
           (persist "steering_mode" mode)
           mode))
        ((string= normalized-key "follow_up_mode")
         (let ((mode (normalize-follow-up-mode (format nil "~A" value))))
           (setf (settings-follow-up-mode settings) mode)
           (persist "follow_up_mode" mode)
           mode))
        ((string= normalized-key "http_idle_timeout")
         (let ((timeout (parse-setting-integer value "HTTP idle timeout")))
           (unless (<= 1 timeout 3600)
             (error 'settings-error
                    :message "HTTP idle timeout must be between 1 and 3600 seconds."))
           (setf (settings-http-idle-timeout settings) timeout)
           (persist "http_idle_timeout" timeout)
           timeout))
        ((string= normalized-key "session_retention_days")
         (let ((days (parse-setting-integer value "Session retention days")))
           (unless (<= 0 days 36500)
             (error 'settings-error
                    :message "Session retention days must be between 0 and 36500 (0 disables auto-deletion)."))
           (setf (settings-session-retention-days settings) days)
           (persist "session_retention_days" days)
           days))
        ((string= normalized-key "permission_mode")
         (let ((mode (select-settings-permissions
                      settings (format nil "~A" value))))
           (persist "permission_mode" mode)
           mode))
        ((member normalized-key
                 '("compute_speed" "speed")
                 :test #'string=)
         (set-settings-speed settings (format nil "~A" value)))
        ((string= normalized-key "color")
         (let ((enabled (parse-setting-boolean value)))
           (set-settings-color settings enabled)
           enabled))
        ((member normalized-key
                 '("compression" "context_compression" "compression_mode")
                 :test #'string=)
         (let ((mode (normalize-compression-mode value)))
           (setf (settings-compression settings) mode)
           (persist "compression" mode)
           mode))
        ((member normalized-key
                 '("compression_threshold" "compression_threshold_percent"
                   "context_compression_threshold")
                 :test #'string=)
         (let ((threshold (normalize-compression-threshold value)))
           (setf (settings-compression-threshold settings) threshold)
           (persist "compression_threshold" threshold)
           threshold))
        ((member normalized-key
                 '("compression_keep_turns" "compression_keep")
                 :test #'string=)
         (let ((keep (normalize-compression-keep-turns value)))
           (setf (settings-compression-keep-turns settings) keep)
           (persist "compression_keep_turns" keep)
           keep))
        ((string= normalized-key "compression_max_tokens")
         (let ((max-tokens (normalize-compression-max-tokens value)))
           (setf (settings-compression-max-tokens settings) max-tokens)
           (persist "compression_max_tokens" max-tokens)
           max-tokens))
        ((member normalized-key
                 '("auto_compaction" "notices" "warnings" "hide_thinking"
                   "session_sharing" "terminal_progress" "prompt_history"
                   "fast_mode" "ultrafast_mode")
                 :test #'string=)
         (let ((enabled (parse-setting-boolean value)))
           (cond
             ((string= normalized-key "auto_compaction")
              (setf (settings-auto-compaction settings) enabled))
             ((string= normalized-key "notices")
              (setf (settings-notices settings) enabled))
             ((string= normalized-key "warnings")
              (setf (settings-warnings settings) enabled))
             ((string= normalized-key "hide_thinking")
              (setf (settings-hide-thinking settings) enabled))
             ((string= normalized-key "session_sharing")
              (setf (settings-session-sharing settings) enabled))
             ((string= normalized-key "terminal_progress")
              (setf (settings-terminal-progress settings) enabled))
             ((string= normalized-key "prompt_history")
              (setf (settings-prompt-history settings) enabled))
              ((string= normalized-key "fast_mode")
              (setf (settings-fast-mode settings) enabled))
             ((string= normalized-key "ultrafast_mode")
              (setf (settings-ultrafast-mode settings) enabled)))
           (persist normalized-key (boolean-raw-value enabled))
           (when (member normalized-key '("fast_mode" "ultrafast_mode")
                         :test #'string=)
             (persist "compute_speed" (settings-speed-label settings)))
           enabled))
        (t
         (error 'settings-error
                :message (format nil "Unknown setting ~S." key)))))))

(defun settings-option-value (settings key)
  (let ((normalized-key (normalize-setting-key key)))
    (cond
      ((string= normalized-key "theme") (settings-theme settings))
      ((string= normalized-key "currency") (settings-currency settings))
      ((string= normalized-key "dialog_style") (settings-dialog-style settings))
      ((string= normalized-key "auto_compaction") (settings-auto-compaction settings))
       ((member normalized-key
                '("compression" "context_compression" "compression_mode")
                :test #'string=)
        (settings-compression settings))
       ((member normalized-key
                '("compression_threshold" "compression_threshold_percent"
                  "context_compression_threshold")
                :test #'string=)
        (settings-compression-threshold settings))
       ((member normalized-key '("compression_keep_turns" "compression_keep")
                :test #'string=)
        (settings-compression-keep-turns settings))
       ((string= normalized-key "compression_max_tokens")
        (settings-compression-max-tokens settings))
       ((string= normalized-key "notices") (settings-notices settings))
      ((string= normalized-key "warnings") (settings-warnings settings))
      ((string= normalized-key "hide_thinking") (settings-hide-thinking settings))
      ((string= normalized-key "http_idle_timeout") (settings-http-idle-timeout settings))
      ((string= normalized-key "session_sharing") (settings-session-sharing settings))
      ((string= normalized-key "session_retention_days")
       (settings-session-retention-days settings))
      ((string= normalized-key "transport") (settings-transport settings))
      ((string= normalized-key "steering_mode") (settings-steering-mode settings))
      ((string= normalized-key "follow_up_mode") (settings-follow-up-mode settings))
      ((string= normalized-key "terminal_progress") (settings-terminal-progress settings))
      ((string= normalized-key "permission_mode") (settings-permissions settings))
      ((string= normalized-key "prompt_history") (settings-prompt-history settings))
      ((member normalized-key '("compute_speed" "speed") :test #'string=)
       (settings-speed-label settings))
      ((string= normalized-key "fast_mode") (settings-fast-mode settings))
      ((string= normalized-key "ultrafast_mode") (settings-ultrafast-mode settings))
      (t (error 'settings-error
                :message (format nil "Unknown setting ~S." key))))))

(defun settings-option-display (settings key)
  (let ((value (settings-option-value settings key)))
    (cond
      ((eq value t) "on")
      ((null value) "off")
      (t (format nil "~A" value)))))

(defun settings-history-path (settings)
  (merge-pathnames "history.json"
                   (uiop:pathname-directory-pathname (settings-path settings))))

(defun set-settings-max-steps (settings value)
  (let ((integer (if (integerp value)
                     value
                     (handler-case
                         (parse-integer (trim-string (format nil "~A" value)))
                       (error ()
                         (error 'settings-error :message "max_steps must be an integer."))))))
    (when (< integer 1)
      (error 'settings-error :message "max_steps must be at least 1."))
    (setf (settings-max-steps settings) integer)
    (let ((raw-agent (ensure-raw-object settings "agent")))
      (setf (gethash "max_steps" raw-agent) integer))
    (persist-settings settings)
    integer))

(defun set-settings-max-tokens (settings value)
  (let ((integer (if (integerp value)
                     value
                     (handler-case
                         (parse-integer (trim-string (format nil "~A" value)))
                       (error ()
                         (error 'settings-error :message "max_tokens must be an integer."))))))
    (when (< integer 1)
      (error 'settings-error :message "max_tokens must be at least 1."))
    (when (>= integer (settings-context-length settings))
      (error 'settings-error
             :message (format nil "max_tokens must be less than context_length (~D)."
                              (settings-context-length settings))))
    (setf (settings-max-tokens settings) integer)
    (let ((raw-agent (ensure-raw-object settings "agent")))
      (setf (gethash "max_tokens" raw-agent) integer))
    (persist-settings settings)
    integer))

(defun parse-temperature-value (value)
  (let ((trimmed (trim-string (or value ""))))
    (cond
      ((member (string-downcase trimmed) '("unset" "none" "null") :test #'string=)
       nil)
      (t
       (handler-case
           (let ((number (let ((*read-eval* nil))
                           (read-from-string trimmed))))
             (unless (or (integerp number) (floatp number))
               (error 'settings-error :message "temperature must be a number or unset."))
             number)
         (settings-error (condition) (error condition))
         (error ()
           (error 'settings-error :message "temperature must be a number or unset.")))))))

(defun set-settings-temperature (settings value)
  (let ((number (parse-temperature-value value)))
    (setf (settings-temperature settings) number)
    (let ((raw-agent (ensure-raw-object settings "agent")))
      (if number
          (setf (gethash "temperature" raw-agent) number)
          (remhash "temperature" raw-agent)))
    (persist-settings settings)
    number))

(defun set-settings-color (settings enabled)
  (setf (settings-color settings) (and enabled t))
  (let ((raw-ui (ensure-raw-object settings "ui")))
    (setf (gethash "color" raw-ui) (if enabled t :false)))
  (persist-settings settings)
  enabled)

(defun login-settings-provider (settings name key)
  (let ((provider (require-provider settings name)))
    (let ((key (trim-string (or key ""))))
      (when (string-empty-p key)
        (error 'settings-error :message "API key cannot be empty."))
      (setf (provider-credential-key provider) key)
      (credential-store-set (settings-credentials settings) (provider-name provider) key)
      (write-credential-store (settings-credentials settings))
      provider)))

(defun logout-settings-provider (settings name)
  (let* ((provider (require-provider settings name))
         (had-key (provider-credential-key provider)))
    (setf (provider-credential-key provider) nil)
    (credential-store-remove (settings-credentials settings) (provider-name provider))
    (write-credential-store (settings-credentials settings))
    (values provider had-key (getenv-any (provider-api-key-envs provider)))))

(defun settings-workspace-line ()
  (let* ((cwd-string (uiop:native-namestring (uiop:getcwd)))
         (trimmed (string-right-trim (if (windows-p) '(#\/ #\\) '(#\/))
                                     cwd-string)))
    (when (string-empty-p trimmed)
      (setf trimmed cwd-string))
    (when (and (windows-p)
               (= (length trimmed) 2)
               (char= (char trimmed 1) #\:))
      (setf trimmed (concat trimmed "\\")))
    (format nil "Workspace: ~A" trimmed)))

(defun settings-model-line (settings)
  (format nil "Model: ~A/~A in ~A with ~A thinking"
          (settings-provider-name settings)
          (or (settings-model settings) "(no model)")
          (agent-profile-name (settings-agent settings))
          (settings-thinking settings)))

(defun settings-description (settings)
  (format nil "~A~%~A~%identity: ~A (user) / ~A (assistant)~%provider: ~A~%model: ~A~%agent: ~A — ~A~%thinking: ~A~%compute_speed: ~A~%context_length: ~D~%permissions: ~A~%theme: ~A~%currency: ~A~%dialog_style: ~A~%auto_compaction: ~:[off~;on~]~%compression: ~A~%compression_threshold: ~D%~%compression_keep_turns: ~D~%compression_max_tokens: ~D~%notices: ~:[off~;on~]~%warnings: ~:[off~;on~]~%hide_thinking: ~:[off~;on~]~%http_idle_timeout: ~Ds~%session_sharing: ~:[off~;on~]~%session_retention_days: ~D~%transport: ~A~%steering_mode: ~A~%follow_up_mode: ~A~%terminal_progress: ~:[off~;on~]~%prompt_history: ~:[off~;on~]~%settings: ~A~%credentials: ~A~%sessions: ~A~%skills: ~{~A~^, ~}~%agent limits: max_steps=~D max_tokens=~D temperature=~A~%tools: timeout=~Ds max_output_chars=~D"
          (settings-workspace-line)
          (settings-model-line settings)
          (settings-identity-user settings)
          (settings-identity-assistant settings)
          (settings-provider-name settings)
          (settings-model settings)
          (agent-profile-name (settings-agent settings))
          (agent-profile-description (settings-agent settings))
          (settings-thinking settings)
          (settings-speed-label settings)
          (settings-context-length settings)
          (settings-permissions settings)
          (settings-theme settings)
          (settings-currency settings)
          (settings-dialog-style settings)
          (settings-auto-compaction settings)
          (settings-compression settings)
          (settings-compression-threshold settings)
          (settings-compression-keep-turns settings)
          (settings-compression-max-tokens settings)
          (settings-notices settings)
          (settings-warnings settings)
          (settings-hide-thinking settings)
          (settings-http-idle-timeout settings)
          (settings-session-sharing settings)
          (settings-session-retention-days settings)
          (settings-transport settings)
          (settings-steering-mode settings)
          (settings-follow-up-mode settings)
          (settings-terminal-progress settings)
          (settings-prompt-history settings)
          (uiop:native-namestring (settings-path settings))
          (uiop:native-namestring (settings-credentials-path settings))
          (uiop:native-namestring (settings-sessions-dir settings))
          (mapcar #'uiop:native-namestring (settings-skills-dirs settings))
          (settings-max-steps settings)
          (settings-max-tokens settings)
          (if (settings-temperature settings)
              (format nil "~A" (settings-temperature settings))
              "unset")
          (settings-timeout settings)
          (settings-max-output-chars settings)))
