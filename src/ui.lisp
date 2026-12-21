(in-package #:common-harness)

;;;; Structured TUI entries. Each entry is rendered as its own separated block
;;;; so user messages, assistant text, thinking, commands, and CLI notices are
;;;; visually distinct.

(defstruct ui-entry
  kind
  text
  meta)

(defstruct ui-modal
  kind
  title
  message
  items
  selected
  scroll
  editing-key
  edit-text
  digit-buffer
  specs
  error-message
  help
  dock
  secret
  allow-always
  allow-custom)

(defstruct (ui (:constructor %make-ui))
  settings
  stream
  color
  header-printed
  fullscreen-p
  raw-mode-p
  terminal-state
  width
  height
  last-size-check
  resize-clear-p
  context-used
  session-cost
  usage-visible-p
  input
  input-cursor
  input-label
  input-active-p
  completion-enabled-p
  completion-matches
  completion-cycle
  completion-cycle-index
  scroll-offset
  rendering-p
  suppress-render-p
  entries
  current-assistant-entry
  current-thinking-entry
  current-tool-entry
  current-tool-name
  thinking-expanded
  busy-p
  reasoning-open-p
  message-history
  message-history-index
  message-history-draft
  modal
  update-status
  feedback
  plan-todos
  plan-markdown
  plan-path
  terminal-title
  title-state
  title-frame
  pending-events
  visual-cache
  visual-cache-width
  visual-cache-key
  visual-version
  env-info
  env-versions-cache
  env-versions-key
  env-probe-started-p
  env-probe-time
  agent-change-fn
  session-title
  session-sidebar-visible-p
  session-sidebar-entries
  session-refresh-fn
  selection-start-row
  selection-start-col
  selection-end-row
  selection-end-col
  selection-active-p
  selection-dragging-p
  selection-dragged-p
  rendered-rows)

#+sb-thread
(defvar *ui-render-mutex*
  (sb-thread:make-mutex :name "common-harness-ui-render"))

(defun make-ui (settings &key (stream *standard-output*))
  (let ((ui
          (%make-ui
           :settings settings
           :stream stream
           :color (and (settings-color settings)
                       (interactive-stream-p stream)
                       (not (uiop:getenv "NO_COLOR")))
           :header-printed nil
           :fullscreen-p nil
           :raw-mode-p nil
           :terminal-state nil
           :width 80
           :height 24
           :last-size-check 0
           :resize-clear-p nil
           :context-used 0
           :session-cost nil
           :usage-visible-p t
           :input ""
           :input-cursor 0
           :input-label nil
           :input-active-p nil
           :completion-enabled-p nil
           :completion-matches nil
           :completion-cycle nil
           :completion-cycle-index 0
           :scroll-offset 0
           :rendering-p nil
           :suppress-render-p nil
           :entries (make-array 0 :adjustable t :fill-pointer 0)
           :feedback (make-array 0 :adjustable t :fill-pointer 0)
           :current-assistant-entry nil
           :current-thinking-entry nil
           :current-tool-entry nil
           :current-tool-name nil
           :thinking-expanded (not (settings-hide-thinking settings))
           :busy-p nil
           :reasoning-open-p nil
           :message-history '()
           :message-history-index nil
           :message-history-draft nil
           :modal nil
           :plan-todos nil
           :plan-markdown nil
           :plan-path nil
           :terminal-title nil
           :title-state :idle
           :title-frame 0
           :pending-events nil
           :visual-cache nil
           :visual-cache-width 0
           :visual-cache-key nil
           :visual-version 0
           :env-info ""
           :env-versions-cache :unset
           :env-versions-key nil
           :env-probe-started-p nil
           :env-probe-time nil
           :agent-change-fn nil
           :session-title "(unsaved)"
           :session-sidebar-visible-p nil
           :session-sidebar-entries nil
           :session-refresh-fn nil
           :selection-start-row nil
           :selection-start-col nil
           :selection-end-row nil
           :selection-end-col nil
           :selection-active-p nil
           :selection-dragging-p nil
           :selection-dragged-p nil
           :rendered-rows nil)))
    ui))

(defparameter *terminal-title-idle* ">_ Common Harness")
(defparameter *terminal-title-running* ">_Common Harness | Initiate Agent Session...")
(defparameter *terminal-title-done* ">_Common Harness | Mission Accomplished.")
(defparameter *terminal-title-frames* '(" [|]" " [/]" " [-]" " [\\]"))
(defparameter *session-sidebar-frames* '("|" "/" "-" "\\"))

(defun ui-title-output-enabled-p (ui)
  (let ((stream (ui-stream ui)))
    (or (interactive-stream-p stream)
        #+(and sbcl win32)
        (eq stream *standard-output*))))

(defun ui-clean-title (title)
  (let ((text (strip-ansi (or title ""))))
    (with-output-to-string (out)
      (loop for character across text
            do (cond
                 ((member character '(#\Return #\Newline #\Tab))
                  (write-char #\Space out))
                 ((< (char-code character) 32))
                 (t (write-char character out)))))))

(defun ui-write-terminal-title-now (ui clean)
  (let ((written nil))
    #+(and sbcl win32)
    (when (eq (ui-stream ui) *standard-output*)
      (when (ignore-errors (windows-set-console-title clean))
        (setf written t)))
    (unless written
      (when (interactive-stream-p (ui-stream ui))
        (ignore-errors
          (write-string
           (format nil "~C]2;~A~C" #\Escape clean #\Bell)
           (ui-stream ui))
          (finish-output (ui-stream ui)))))))

(defun ui-set-terminal-title (ui title)
  (let ((clean (ui-clean-title title)))
    (setf (ui-terminal-title ui) clean)
    (when (ui-title-output-enabled-p ui)
      #+sb-thread
      (sb-thread:with-mutex (*ui-render-mutex*)
        (ui-write-terminal-title-now ui clean))
      #-sb-thread
      (ui-write-terminal-title-now ui clean))
    clean))

(defun ui-running-title (ui)
  (concat *terminal-title-running*
          (nth (mod (ui-title-frame ui)
                    (length *terminal-title-frames*))
               *terminal-title-frames*)))

(defun ui-set-title-state (ui state)
  "Set the terminal title state: :idle, :running, or :done."
  (setf (ui-title-state ui) state
        (ui-title-frame ui) 0)
  (ui-set-terminal-title
   ui
   (case state
     (:running (ui-running-title ui))
     (:done *terminal-title-done*)
     (otherwise *terminal-title-idle*)))
  ui)

(defun ui-animate-title (ui)
  "Advance the ASCII title animation while a dialogue is running."
  (when (eq (ui-title-state ui) :running)
    (incf (ui-title-frame ui))
    (ui-set-terminal-title ui (ui-running-title ui)))
  (ui-terminal-title ui))

;;;; Themes

(defun theme-color-style (hex &key bold background)
  "Convert a #RRGGBB hex color to an ANSI truecolor SGR style string."
  (let* ((digits (string-left-trim '(#\#) (trim-string hex)))
         (red (parse-integer digits :start 0 :end 2 :radix 16))
         (green (parse-integer digits :start 2 :end 4 :radix 16))
         (blue (parse-integer digits :start 4 :end 6 :radix 16)))
    (format nil "~:[~;1;~]~D;2;~D;~D;~D"
            bold (if background 48 38) red green blue)))

(defun theme-hex-palette (&key accent user assistant thinking tool border
                               muted warning error success input status welcome
                               header user-border assistant-border box-style
                               background)
  (append
   (list :accent (theme-color-style accent :bold t)
         :user (theme-color-style user)
         :assistant (theme-color-style assistant :bold t)
         :thinking (theme-color-style thinking)
         :tool (theme-color-style tool)
         :border (theme-color-style border)
         :muted (theme-color-style muted)
         :warning (theme-color-style warning :bold t)
         :error (theme-color-style error :bold t)
         :success (theme-color-style success)
         :input (theme-color-style input)
         :status (theme-color-style status)
         :welcome (theme-color-style welcome :bold t)
         :header (theme-color-style (or header welcome) :bold t)
         :user-border (theme-color-style (or user-border user) :bold t)
         :assistant-border (theme-color-style (or assistant-border assistant) :bold t)
         :box-style (or box-style "rounded"))
   (when background
     (list :background (theme-color-style background :background t)))))

(defparameter *option-page-size* 10
  "Number of rows moved by PgUp/PgDn in vertical option lists.")

(defparameter *theme-palettes*
  (list
   (list "nascence"
         (list :accent "1;36" :user "1;36"
               :assistant (theme-color-style "#F4B6FF" :bold t)
               :thinking (theme-color-style "#4E7C82")
               :tool (theme-color-style "#6B7280")
               :border "2" :muted "2" :warning "1;33" :error "1;31"
               :success "32" :input "1;37" :status "1" :welcome "1;36"
               :header "1;36" :user-border "1;36"
               :assistant-border (theme-color-style "#F4B6FF" :bold t)
               :box-style "rounded"
               :background (theme-color-style "#0F1419" :background t)))
   (list "ocean"
         (list :accent "1;34" :user "1;34"
               :assistant (theme-color-style "#8CE8FF" :bold t)
               :thinking (theme-color-style "#3D6E99")
               :tool (theme-color-style "#5B6B80")
               :border "34" :muted "2" :warning "1;33" :error "1;31"
               :success "32" :input "1;37" :status "1" :welcome "1;36"
               :header "1;36" :user-border "1;34"
               :assistant-border (theme-color-style "#8CE8FF" :bold t)
               :box-style "rounded"
               :background (theme-color-style "#0B1622" :background t)))
   (list "forest"
         (list :accent "1;32" :user "1;32"
               :assistant (theme-color-style "#E3EF8A" :bold t)
               :thinking (theme-color-style "#4F7A4F")
               :tool (theme-color-style "#5E6E5E")
               :border "32" :muted "2" :warning "1;33" :error "1;31"
               :success "32" :input "1;37" :status "1" :welcome "1;32"
               :header "1;32" :user-border "1;32"
               :assistant-border (theme-color-style "#E3EF8A" :bold t)
               :box-style "rounded"
               :background (theme-color-style "#0E1A12" :background t)))
   (list "amber"
         (list :accent "1;33" :user "1;33"
               :assistant (theme-color-style "#FFB8E8" :bold t)
               :thinking (theme-color-style "#8C6B3F")
               :tool (theme-color-style "#7A6A58")
               :border "33" :muted "2" :warning "1;33" :error "1;31"
               :success "32" :input "1;37" :status "1" :welcome "1;33"
               :header "1;33" :user-border "1;33"
               :assistant-border (theme-color-style "#FFB8E8" :bold t)
               :box-style "rounded"
               :background (theme-color-style "#1C150C" :background t)))
   (list "mono"
         (list :accent "" :user "" :assistant "" :thinking "" :tool "" :border ""
               :muted "" :warning "" :error "" :success "" :input "" :status ""
               :welcome "" :header "" :user-border "" :assistant-border ""
               :box-style "ascii" :background ""))
   (list "light"
         (list :accent "34" :user "34"
               :assistant (theme-color-style "#9C27B0" :bold t)
               :thinking (theme-color-style "#6B7280")
               :tool (theme-color-style "#737373")
               :border "90" :muted "90" :warning "33" :error "31"
               :success "32" :input "30" :status "30" :welcome "34"
               :header "34" :user-border "34"
               :assistant-border (theme-color-style "#9C27B0" :bold t)
               :box-style "square"
               :background (theme-color-style "#F4F4F5" :background t)))
   (list "github"
         (theme-hex-palette
          :accent "#58A6FF" :user "#79C0FF" :assistant "#E6D0FF"
          :thinking "#6E7681" :tool "#737B86" :border "#6E7681"
          :muted "#8B949E" :warning "#D29922" :error "#F85149"
          :success "#3FB950" :input "#F0F6FC" :status "#C9D1D9"
          :welcome "#58A6FF" :box-style "square" :background "#0D1117"))
   (list "dracula"
         (theme-hex-palette
          :accent "#BD93F9" :user "#8BE9FD" :assistant "#FF9DE2"
          :thinking "#4F5680" :tool "#4F5680" :border "#6272A4"
          :muted "#6272A4" :warning "#FFB86C" :error "#FF5555"
          :success "#50FA7B" :input "#F8F8F2" :status "#F8F8F2"
          :welcome "#BD93F9" :box-style "double" :background "#282A36"))
   (list "gruvbox"
         (theme-hex-palette
          :accent "#FE8019" :user "#83A598" :assistant "#F0B0C0"
          :thinking "#7C7668" :tool "#7C7668" :border "#928374"
          :muted "#928374" :warning "#FABD2F" :error "#FB4934"
          :success "#B8BB26" :input "#EBDBB2" :status "#EBDBB2"
          :welcome "#FE8019" :box-style "heavy" :background "#282828"))
   (list "iceberg"
         (theme-hex-palette
          :accent "#84A0C6" :user "#89B8C2" :assistant "#C9B8FF"
          :thinking "#525870" :tool "#525870" :border "#6B7089"
          :muted "#6B7089" :warning "#E2A478" :error "#E27878"
          :success "#B4BE82" :input "#C6C8D1" :status "#C6C8D1"
          :welcome "#84A0C6" :box-style "rounded" :background "#161821"))
   (list "moonfly"
         (theme-hex-palette
          :accent "#80A0FF" :user "#79DAC8" :assistant "#E6B0FF"
          :thinking "#777777" :tool "#777777" :border "#949494"
          :muted "#949494" :warning "#E3C78A" :error "#FF5454"
          :success "#8CC85F" :input "#C8C8C8" :status "#C8C8C8"
          :welcome "#80A0FF" :box-style "double" :background "#1C1D22"))
   (list "night-owl"
         (theme-hex-palette
          :accent "#82AAFF" :user "#7FDBCA" :assistant "#DCBCFF"
          :thinking "#4F6368" :tool "#4F6368" :border "#637777"
          :muted "#637777" :warning "#ECC48D" :error "#EF5350"
          :success "#ADDB67" :input "#D6DEEB" :status "#D6DEEB"
          :welcome "#82AAFF" :box-style "rounded" :background "#011627"))
   (list "nightly"
         (theme-hex-palette
          :accent "#8AB4F8" :user "#7CE0E8" :assistant "#DDC8FF"
          :thinking "#4F5A68" :tool "#4F5A68" :border "#6B7280"
          :muted "#6B7280" :warning "#F4C95D" :error "#F07178"
          :success "#A6E3A1" :input "#E6E6E6" :status "#E6E6E6"
          :welcome "#8AB4F8" :box-style "dashed" :background "#0B1021"))
   (list "tokyo-night"
         (theme-hex-palette
          :accent "#7AA2F7" :user "#7DCFFF" :assistant "#D6BCFF"
          :thinking "#454E72" :tool "#454E72" :border "#565F89"
          :muted "#565F89" :warning "#E0AF68" :error "#F7768E"
          :success "#9ECE6A" :input "#C0CAF5" :status "#C0CAF5"
          :welcome "#7AA2F7" :box-style "square" :background "#1A1B26"))
   (list "afterglow"
         (theme-hex-palette
          :accent "#6C99BB" :user "#7DD6CF" :assistant "#D48ABB"
          :thinking "#5C5C5C" :tool "#5C5C5C" :border "#707070"
          :muted "#707070" :warning "#E5B567" :error "#AC4142"
          :success "#7E8E50" :input "#D0D0D0" :status "#D0D0D0"
          :welcome "#6C99BB" :box-style "heavy" :background "#212121"))
   (list "the-foundation"
         (theme-hex-palette
          :accent "#002FA7" :user "#F0F4FA" :assistant "#E8CA7C"
          :thinking "#4D5B80" :tool "#4D5B80" :border "#002FA7"
          :muted "#6C7B9E" :warning "#CDB272" :error "#BC1C26"
          :success "#CDB272" :input "#F0F4FA" :status "#F0F4FA"
          :welcome "#002FA7" :box-style "double" :background "#0A1638"))
   (list "endfield"
         (theme-hex-palette
          :accent "#F2C900" :user "#D6DCE5" :assistant "#FFDF66"
          :thinking "#48525F" :tool "#48525F" :border "#5C687A"
          :muted "#5C687A" :warning "#F2C900" :error "#BC1C26"
          :success "#D6DCE5" :input "#D6DCE5" :status "#F2C900"
          :welcome "#F2C900" :box-style "heavy" :background "#1B1F26"))
   (list "rhodes-island"
         (theme-hex-palette
          :accent "#4FC3F7" :user "#FFFFFF" :assistant "#FFE066"
          :thinking "#6B7F8C" :tool "#6B7F8C" :border "#4FC3F7"
          :muted "#8FA3B0" :warning "#FFD100" :error "#FF5252"
          :success "#4FC3F7" :input "#FFFFFF" :status "#FFFFFF"
          :welcome "#4FC3F7" :box-style "rounded" :background "#101820")))
  "Theme palettes keyed by canonical theme name.")

(defparameter *dialog-box-styles*
  '(("rounded" . (:top-left "╭" :top-right "╮" :bottom-left "╰"
                 :bottom-right "╯" :horizontal "─" :vertical "│"))
    ("square" . (:top-left "┌" :top-right "┐" :bottom-left "└"
                :bottom-right "┘" :horizontal "─" :vertical "│"))
    ("double" . (:top-left "╔" :top-right "╗" :bottom-left "╚"
                :bottom-right "╝" :horizontal "═" :vertical "║"))
    ("heavy" . (:top-left "┏" :top-right "┓" :bottom-left "┗"
               :bottom-right "┛" :horizontal "━" :vertical "┃"))
    ("dashed" . (:top-left "┌" :top-right "┐" :bottom-left "└"
                :bottom-right "┘" :horizontal "┄" :vertical "┆"))
    ("ascii" . (:top-left "+" :top-right "+" :bottom-left "+"
               :bottom-right "+" :horizontal "-" :vertical "|")))
  "Named dialog box styles used by user/AI transcript boxes and modals.")

(defun ui-box-style-name (ui)
  (let* ((settings (ui-settings ui))
         (configured (and settings (settings-dialog-style settings))))
    (if (and configured (not (string= configured "theme")))
        configured
        (let* ((theme (and settings (settings-theme settings)))
               (palette (second (assoc (or theme "nascence") *theme-palettes*
                                       :test #'string=)))
               (style (getf palette :box-style)))
          (or style "rounded")))))

(defun ui-box-style (ui)
  (or (cdr (assoc (ui-box-style-name ui) *dialog-box-styles* :test #'string=))
      (cdr (assoc "rounded" *dialog-box-styles* :test #'string=))))

(defun ui-box-style-for-role (ui role)
  "Return the dialog box style for ROLE. Explicit dialog_style settings apply
to every role; by default (dialog_style = theme) thinking and executing use
ASCII boxes while assistant replies use rounded boxes."
  (let* ((settings (ui-settings ui))
         (configured (and settings (settings-dialog-style settings))))
    (cond
      ((and configured (not (string= configured "theme")))
       (ui-box-style ui))
      ((member role '(:thinking :tool))
       (cdr (assoc "ascii" *dialog-box-styles* :test #'string=)))
      ((eq role :assistant)
       (cdr (assoc "rounded" *dialog-box-styles* :test #'string=)))
      (t (ui-box-style ui)))))

(defun ui-theme-style (ui role)
  (let* ((theme (and (ui-settings ui) (settings-theme (ui-settings ui))))
         (palette (second (assoc (or theme "nascence") *theme-palettes*
                                 :test #'string=))))
    (or (getf palette role)
        (case role
          (:header (getf palette :welcome))
          (:user-border (getf palette :user))
          (:assistant-border (getf palette :assistant))
          (t nil))
        (getf palette :muted) "2")))

(defun paint-role (ui role text)
  (if (ui-color ui)
      (let ((style (ui-theme-style ui role)))
        (if (string-empty-p style)
            text
            (format nil "~C[~Am~A~C[0m" #\Escape style text #\Escape)))
      text))

(defun paint (ui text &rest codes)
  (if (ui-color ui)
      (let* ((key (format nil "~{~A~^;~}" codes))
             (mapped
               (cond
                 ((or (string= key "1;36") (string= key "36")) (ui-theme-style ui :accent))
                 ((string= key "1;35") (ui-theme-style ui :assistant))
                 ((string= key "1;33") (ui-theme-style ui :warning))
                 ((string= key "1;31") (ui-theme-style ui :error))
                 ((string= key "32") (ui-theme-style ui :success))
                 ((string= key "2") (ui-theme-style ui :muted))
                 ((string= key "1") (ui-theme-style ui :status))
                 (t (format nil "~{~A~^;~}" codes)))))
        (if (string-empty-p mapped)
            text
            (format nil "~C[~Am~A~C[0m"
                    #\Escape mapped text #\Escape)))
      text))

(defun ui-write-raw (ui text)
  #+(and sbcl win32)
  (when (and (windows-console-active-p)
             (eq (ui-stream ui) *standard-output*)
             (windows-console-write text))
    (return-from ui-write-raw nil))
  (write-string text (ui-stream ui))
  (finish-output (ui-stream ui)))

;;;; ANSI helpers and line wrapping

(defun ansi-sequence-end (string index)
  (let ((length (length string)))
    (if (and (< (1+ index) length)
             (char= (char string (1+ index)) #\[))
        (loop for position from (+ index 2) below length
              for character = (char string position)
              when (<= #x40 (char-code character) #x7E)
                return (1+ position)
              finally (return length))
        (min length (1+ index)))))

(defun wrap-ansi-line (line width)
  "Wrap LINE to WIDTH visible columns, preserving SGR escape sequences."
  (let* ((width (max 1 width))
         (lines '())
         (chunks '())
         (visible 0)
         (active '()))
    (labels ((begin-line ()
               (setf chunks
                     (if active
                         (list (apply #'concat (reverse active)))
                         nil)
                     visible 0))
             (finish-line ()
               (let ((text (if chunks
                               (apply #'concat (nreverse chunks))
                               "")))
                 (when (and active (plusp (length text)))
                   (setf text (concat text (format nil "~C[0m" #\Escape))))
                 (push text lines)
                 (setf chunks nil)
                 (begin-line))))
      (loop with index = 0
            while (< index (length line))
            for character = (char line index)
            do (cond
                 ((char= character #\Escape)
                  (let* ((end (ansi-sequence-end line index))
                         (sequence (subseq line index end)))
                    (push sequence chunks)
                    (if (string= sequence (format nil "~C[0m" #\Escape))
                        (setf active nil)
                        (push sequence active))
                    (setf index end)))
                 ((char= character #\Tab)
                  (loop repeat 4
                        do (when (>= visible width)
                             (finish-line))
                           (push " " chunks)
                           (incf visible))
                  (incf index))
                 (t
                  (when (>= visible width)
                    (finish-line))
                  (push (string character) chunks)
                  (incf visible)
                  (incf index))))
      (let ((text (if chunks
                      (apply #'concat (nreverse chunks))
                      "")))
        (if (or (plusp visible) (null lines))
            (progn
              (when (and active (plusp (length text)))
                (setf text (concat text (format nil "~C[0m" #\Escape))))
              (push text lines))
            (when (null lines)
              (push "" lines))))
      (nreverse lines))))

;;;; Terminal state and size

(defun terminal-size ()
  (let ((parsed nil))
    #+(and sbcl win32)
    (setf parsed (windows-console-terminal-size))
    #+(and sbcl (not win32))
    (when (and (unix-p) (find-executable "stty"))
      (handler-case
          (let ((output (uiop:run-program "stty size < /dev/tty"
                                          :output :string
                                          :error-output :string
                                          :ignore-error-status t)))
            (when (and output (stringp output))
              (let* ((parts (split-string (trim-string output) #\Space))
                     (rows (ignore-errors (parse-integer (first parts))))
                     (columns (ignore-errors (parse-integer (second parts)))))
                (when (and rows columns
                           (> rows 0) (> columns 0))
                  (setf parsed (cons rows columns))))))
        (error () nil)))
    (cond
      (parsed parsed)
      (t
       (let ((rows (or (ignore-errors
                           (parse-integer (or (uiop:getenv "LINES") "")))
                       24))
             (columns (or (ignore-errors
                              (parse-integer (or (uiop:getenv "COLUMNS") "")))
                          80)))
         (cons (max 6 rows) (max 20 columns)))))))

(defun ui-sync-terminal-size (ui &key (force nil))
  "Refresh UI width/height from the terminal. Returns true when size changed."
  (when (and (ui-fullscreen-p ui) (ui-raw-mode-p ui))
    (let* ((now (get-internal-real-time))
           (interval (* (if (windows-p) 0.05 0.2)
                        internal-time-units-per-second)))
      (when (or force (> (- now (ui-last-size-check ui)) interval))
        (setf (ui-last-size-check ui) now)
        (let ((size (terminal-size)))
          (unless (and (= (car size) (ui-height ui))
                       (= (cdr size) (ui-width ui)))
            (setf (ui-height ui) (car size)
                  (ui-width ui) (cdr size)
                  (ui-resize-clear-p ui) t)
            t))))))

#+(and sbcl (not win32))
(defun terminal-raw-enter ()
  (handler-case
      (let* ((original (sb-posix:tcgetattr 0))
             (raw (sb-posix:tcgetattr 0)))
        (setf (sb-posix:termios-lflag raw)
              (logand (sb-posix:termios-lflag raw)
                      (lognot (logior sb-posix:echo
                                      sb-posix:icanon
                                      sb-posix:isig))))
        (sb-posix:tcsetattr 0 sb-posix:tcsanow raw)
        original)
    (error () nil)))

#+(and sbcl (not win32))
(defun terminal-raw-leave (state)
  (when state
    (handler-case
        (sb-posix:tcsetattr 0 sb-posix:tcsanow state)
      (error () nil))))

#+(and sbcl win32)
(defun terminal-raw-enter ()
  (windows-console-raw-enter))

#+(and sbcl win32)
(defun terminal-raw-leave (state)
  (windows-console-raw-leave state))

#-sbcl
(defun terminal-raw-enter ()
  (when (and (unix-p) (find-executable "stty"))
    (handler-case
        (let ((saved
                (trim-string
                 (uiop:run-program "stty -g < /dev/tty"
                                   :output :string
                                   :error-output :string
                                   :ignore-error-status t))))
          (when (and saved (plusp (length saved)))
            (uiop:run-program
             "stty -echo -icanon -isig min 1 time 0 < /dev/tty"
             :output :string
             :error-output :string
             :ignore-error-status t)
            saved))
      (error () nil))))

#-sbcl
(defun terminal-raw-leave (state)
  (when (and state (unix-p) (find-executable "stty"))
    (handler-case
        (uiop:run-program
         (format nil "stty '~A' < /dev/tty" state)
         :output :string
         :error-output :string
         :ignore-error-status t)
      (error () nil))))

(defun ui-fullscreen-capable-p (ui)
  (and (interactive-stream-p *standard-input*)
       (interactive-stream-p (ui-stream ui))))

(defun ui-enter-fullscreen (ui)
  (when (ui-fullscreen-capable-p ui)
    (let ((state (terminal-raw-enter)))
      (setf (ui-terminal-state ui) state
            (ui-raw-mode-p ui) (not (null state))))
    (let ((size (terminal-size)))
      (setf (ui-height ui) (car size)
            (ui-width ui) (cdr size)
            (ui-last-size-check ui) (get-internal-real-time)))
    (setf (ui-fullscreen-p ui) t)
    (clear-pending-input)
    (ui-write-raw ui
                 (concat (format nil "~C[?1049h~C[2J~C[H~C[?25l"
                                  #\Escape #\Escape #\Escape #\Escape)
                          (when (and (ui-raw-mode-p ui) (not (windows-p)))
                            (format nil "~C[?1000h~C[?1002h~C[?1006h~C[?2004h"
                                    #\Escape #\Escape #\Escape #\Escape))))
    (setf (ui-scroll-offset ui) 0)))

(defun ui-leave-fullscreen (ui)
  (when (ui-fullscreen-p ui)
    (setf (ui-fullscreen-p ui) nil
          (ui-input-active-p ui) nil
          (ui-completion-matches ui) nil
          (ui-modal ui) nil
          (ui-busy-p ui) nil)
    (ignore-errors
      (ui-write-raw ui
                    (concat                             (when (not (windows-p))
                              (format nil "~C[?2004l~C[?1006l~C[?1002l~C[?1000l"
                                      #\Escape #\Escape #\Escape #\Escape))
                            (format nil "~C[0m~C[?25h~C[?1049l"
                                    #\Escape #\Escape #\Escape))))
    (terminal-raw-leave (ui-terminal-state ui))
    (setf (ui-raw-mode-p ui) nil
          (ui-terminal-state ui) nil)))

;;;; Structured transcript entries

(defun ui-entries-push (ui entry)
  (vector-push-extend entry (ui-entries ui))
  entry)

(defun ui-append-entry (ui kind text &optional meta)
  (incf (ui-visual-version ui))
  (let ((entries (ui-entries ui)))
    (if (and (eq kind :raw)
             (plusp (length entries))
             (eq (ui-entry-kind (aref entries (1- (length entries)))) :raw))
        (let ((existing (aref entries (1- (length entries)))))
          (setf (ui-entry-text existing)
                (concat (ui-entry-text existing) (or text "")))
          existing)
        (ui-entries-push ui (make-ui-entry :kind kind
                                           :text (or text "")
                                           :meta meta)))))

(defun ui-append-feedback (ui kind text &optional meta)
  "Append a system/notification entry to the non-conversation feedback area."
  (let ((entries (ui-feedback ui)))
    (if (and (eq kind :raw)
             (plusp (length entries))
             (eq (ui-entry-kind (aref entries (1- (length entries)))) :raw))
        (let ((existing (aref entries (1- (length entries)))))
          (setf (ui-entry-text existing)
                (concat (ui-entry-text existing) (or text "")))
          existing)
        (let ((entry (make-ui-entry :kind kind
                                    :text (or text "")
                                    :meta meta)))
          (vector-push-extend entry entries)
          entry))))

(defun ui-clear-feedback (ui)
  (setf (ui-feedback ui) (make-array 0 :adjustable t :fill-pointer 0))
  (when (ui-fullscreen-p ui)
    (ui-render ui)))

(defun ui-clear-transcript (ui)
  (incf (ui-visual-version ui))
  (setf (ui-entries ui) (make-array 0 :adjustable t :fill-pointer 0)
        (ui-feedback ui) (make-array 0 :adjustable t :fill-pointer 0)
        (ui-current-assistant-entry ui) nil
        (ui-current-thinking-entry ui) nil
        (ui-current-tool-entry ui) nil
        (ui-scroll-offset ui) 0)
  (when (ui-fullscreen-p ui)
    (ui-render ui)))

(defun ui-write (ui control-string &rest arguments)
  (let ((text (apply #'format nil control-string arguments)))
    (if (ui-fullscreen-p ui)
        (progn
          (ui-append-feedback ui :raw (strip-ansi text))
          (ui-render ui))
        (progn
          (write-string text (ui-stream ui))
          (finish-output (ui-stream ui))))))

(defun ui-command-echo (ui text)
  "Show a locally executed command outside the conversation transcript."
  (when (ui-fullscreen-p ui)
    (ui-append-feedback ui :raw (concat "❯ " (strip-ansi text)))
    (ui-render ui)))

(defun ui-fresh-line (ui)
  (if (ui-fullscreen-p ui)
      (ui-render ui)
      (fresh-line (ui-stream ui))))

(defun ui-info (ui control-string &rest arguments)
  (when (settings-notices (ui-settings ui))
    (let ((text (strip-ansi (apply #'format nil control-string arguments))))
      (if (ui-fullscreen-p ui)
          (progn
            (ui-append-feedback ui :notice text)
            (ui-render ui))
          (progn
            (ui-fresh-line ui)
            (ui-write ui "~A~%"
                      (paint ui text "2")))))))

(defun ui-warning (ui control-string &rest arguments)
  (when (settings-warnings (ui-settings ui))
    (let ((text (strip-ansi (apply #'format nil control-string arguments))))
      (if (ui-fullscreen-p ui)
          (progn
            (ui-append-feedback ui :warning text)
            (ui-render ui))
          (progn
            (ui-fresh-line ui)
            (ui-write ui "~A ~A~%"
                      (paint ui "warning:" "1;33")
                      text))))))

(defun ui-error (ui control-string &rest arguments)
  (let ((text (strip-ansi (apply #'format nil control-string arguments))))
    (if (ui-fullscreen-p ui)
        (progn
          (ui-append-feedback ui :error text)
          (ui-render ui))
        (progn
          (ui-fresh-line ui)
          (ui-write ui "~A ~A~%"
                    (paint ui "error:" "1;31")
                    text)))))

(defun ui-close-reasoning (ui)
  (when (ui-reasoning-open-p ui)
    (fresh-line (ui-stream ui))
    (finish-output (ui-stream ui))
    (setf (ui-reasoning-open-p ui) nil)))

(defun ui-skill-summary-line (skills)
  (let ((skills (or skills (builtin-skills))))
    (cond
      ((= (length skills) 1)
       (skill-name (first skills)))
      ((>= (length skills) 2)
       (format nil "~D skills loaded" (length skills)))
      (t "No skills loaded"))))

(defun ui-help-hint-line ()
  "/help commands · Tab completes · Shift+Tab agent · Ctrl+E expand · /wq quit")

(defun ui-banner (ui &optional skills)
  (let ((settings (ui-settings ui))
        (skill-line (ui-skill-summary-line skills)))
    (if (ui-fullscreen-p ui)
        (progn
          (ui-append-entry ui :hint skill-line)
          (ui-append-entry ui :hint (ui-help-hint-line))
          (ui-render ui))
        (progn
          (ui-fresh-line ui)
          (ui-write ui "~A~%"
                    (paint-role ui :header +release-name+))
          (ui-write ui "~A~%"
                    (paint-role ui :muted
                                (strip-ansi (settings-workspace-line))))
          (ui-write ui "~A~%"
                    (paint-role ui :muted
                                (strip-ansi (settings-model-line settings))))
          (ui-write ui "~A~%"
                    (paint-role ui :accent skill-line))
          (ui-write ui "~A~%~%"
                    (paint-role ui :muted (ui-help-hint-line)))))))

(defun ui-prompt (ui)
  (unless (ui-fullscreen-p ui)
    (ui-fresh-line ui)
    (ui-write ui "~A ❯ "
              (paint ui (settings-identity-user (ui-settings ui)) "1;36"))))

(defun ui-user-prompt-label (ui)
  (format nil "~A ❯ " (settings-identity-user (ui-settings ui))))

(defun ui-user-message (ui text)
  (if (ui-fullscreen-p ui)
      (progn
        (ui-append-entry ui :user (strip-ansi text))
        (setf (ui-scroll-offset ui) 0)
        (ui-render ui))
      (progn
        (ui-fresh-line ui)
        (ui-write ui "~A ❯ ~A~%"
                  (paint ui (settings-identity-user (ui-settings ui)) "1;36")
                  (strip-ansi text)))))

(defun ui-restore-messages (ui messages)
  "Render saved conversation messages into the fullscreen transcript."
  (when (and (ui-fullscreen-p ui) messages)
    (dolist (message messages)
      (case (plist-value message :role)
        (:user
         (ui-append-entry ui :user
                          (strip-ansi (or (plist-value message :text) ""))))
        (:assistant
         (let ((reasoning (plist-value message :reasoning))
               (text (plist-value message :text)))
           (when (and (stringp reasoning) (plusp (length reasoning)))
             (ui-append-entry ui :thinking (strip-ansi reasoning)))
           (when (and (stringp text) (plusp (length text)))
             (ui-append-entry ui :assistant (strip-ansi text)))))
        (:tool
         (let ((content (or (plist-value message :content) "")))
           (ui-append-entry
            ui :tool content
            (list :name (or (plist-value message :name) "tool")
                  :summary (first-line content)
                  :result content
                  :success t
                  :elapsed 0.0d0))))))
    (setf (ui-scroll-offset ui) 0)
    (ui-render ui)))

(defun ui-begin-assistant-turn (ui)
  (setf (ui-header-printed ui) nil
        (ui-current-assistant-entry ui) nil
        (ui-current-thinking-entry ui) nil
        (ui-current-tool-entry ui) nil
        (ui-current-tool-name ui) nil
        (ui-reasoning-open-p ui) nil))

(defun ui-begin-model-step (ui)
  "Start a separate transcript block for each model/tool step."
  (setf (ui-current-assistant-entry ui) nil
        (ui-current-thinking-entry ui) nil
        (ui-current-tool-entry ui) nil
        (ui-current-tool-name ui) nil))

(defun ui-ensure-assistant-entry (ui)
  (or (ui-current-assistant-entry ui)
      (let ((entry (ui-append-entry ui :assistant "")))
        (setf (ui-current-assistant-entry ui) entry)
        entry)))

(defun ui-ensure-assistant-header (ui)
  (unless (ui-header-printed ui)
    (let ((settings (ui-settings ui)))
      (ui-fresh-line ui)
      (ui-write ui "~A ~A~%"
                (paint ui (settings-identity-assistant settings) "1;35")
                (paint ui (strip-ansi
                           (format nil "· ~A/~A"
                                   (settings-provider-name settings)
                                   (settings-model settings)))
                       "2"))
      (setf (ui-header-printed ui) t))))

(defun ui-assistant-text (ui text)
  (unless (string-empty-p text)
    (if (ui-fullscreen-p ui)
        (let ((entry (ui-ensure-assistant-entry ui)))
          (setf (ui-entry-text entry)
                (concat (ui-entry-text entry) (strip-ansi text)))
          (incf (ui-visual-version ui))
          (ui-render ui))
        (progn
          (ui-close-reasoning ui)
          (ui-ensure-assistant-header ui)
          (ui-write ui "~A" (strip-ansi text))))))

(defun ui-assistant-reasoning (ui text)
  (unless (string-empty-p text)
    (if (ui-fullscreen-p ui)
        (let ((entry (or (ui-current-thinking-entry ui)
                         (let ((created (ui-append-entry ui :thinking "")))
                           (setf (ui-current-thinking-entry ui) created)
                           created))))
          (setf (ui-entry-text entry)
                (concat (ui-entry-text entry) (strip-ansi text)))
          (incf (ui-visual-version ui))
          (ui-render ui))
        (unless (settings-hide-thinking (ui-settings ui))
          (unless (ui-reasoning-open-p ui)
            (ui-fresh-line ui)
            (ui-write ui "~A"
                      (paint ui "thinking: " "2"))
            (setf (ui-reasoning-open-p ui) t))
          (ui-write ui "~A" (strip-ansi text))))))

(defun ui-tool-call (ui tool-name summary &key arguments)
  (setf (ui-current-tool-name ui) tool-name)
  (if (ui-fullscreen-p ui)
      (progn
        (let ((entry (ui-append-entry
                      ui :tool summary
                      (list :name tool-name
                            :summary summary
                            :arguments arguments
                            :result nil
                            :success nil
                            :elapsed nil))))
          (setf (ui-current-tool-entry ui) entry))
        (ui-render ui))
      (progn
        (ui-close-reasoning ui)
        (ui-ensure-assistant-header ui)
        (ui-fresh-line ui)
        (if (string= tool-name "bash")
            (ui-write ui "  ~A~%"
                      (paint ui
                             (format nil "Executing: ~A"
                                     (first-line (strip-ansi summary)))
                             "2"))
            (ui-write ui "  ~A ~A~%"
                      (paint ui "⚙" "2")
                      (paint ui (if (string-empty-p summary)
                                    tool-name
                                    (format nil "~A · ~A" tool-name
                                            (first-line (strip-ansi summary))))
                             "2"))))))

(defun ui-tool-result (ui success result elapsed &key metadata)
  (let* ((first-line (first-line (strip-ansi result)))
         (summary (truncate-string first-line 120))
         (diff (getf metadata :diff))
         (diff-lines (getf diff :lines)))
    (if (ui-fullscreen-p ui)
        (let ((entry (or (ui-current-tool-entry ui)
                         (ui-append-entry ui :tool "command"))))
          (setf (ui-entry-meta entry)
                (list :name (or (getf (ui-entry-meta entry) :name) "tool")
                      :summary (or (getf (ui-entry-meta entry) :summary) "")
                      :arguments (getf (ui-entry-meta entry) :arguments)
                      :result result
                      :success success
                      :elapsed elapsed
                      :diff diff))
          (incf (ui-visual-version ui))
          (ui-render ui))
        (progn
          (ui-close-reasoning ui)
          (if (string= (or (ui-current-tool-name ui) "") "bash")
              (ui-write ui "    ~A~%"
                        (paint ui
                               (format nil "~A, ~A~@[ · ~A~]"
                                       (if success "OK" "FAILED")
                                       (format-seconds elapsed)
                                       (unless success first-line))
                               (if success "32" "31")))
              (let ((status (if success
                                (paint ui "ok" "32")
                                (paint ui "failed" "31"))))
                (ui-write ui "    ~A ~A ~A~%"
                          (paint ui "↳" "2")
                          status
                          (paint ui (format nil "~A · ~A"
                                            summary
                                            (format-seconds elapsed))
                                 "2"))))
          (when (and diff-lines (ui-thinking-expanded ui))
            (dolist (line diff-lines)
              (let ((code (cond
                            ((string-prefix-p "+++" line) "1;36")
                            ((string-prefix-p "---" line) "1;36")
                            ((string-prefix-p "@@" line) "1;36")
                            ((string-prefix-p "+" line) "32")
                            ((string-prefix-p "-" line) "31")
                            ((string-prefix-p "..." line) "2")
                            (t "2"))))
                (ui-write ui "    ~A~%"
                          (paint ui (truncate-string line 240) code)))))))))

(defun ui-assistant-end (ui)
  (if (ui-fullscreen-p ui)
      (progn
        (setf (ui-current-assistant-entry ui) nil
              (ui-current-thinking-entry ui) nil
              (ui-current-tool-entry ui) nil
              (ui-current-tool-name ui) nil)
        (ui-render ui))
      (progn
        (ui-close-reasoning ui)
        (when (ui-header-printed ui)
          (ui-fresh-line ui)
          (setf (ui-header-printed ui) nil)))))

(defun ui-shell-result (ui output exit-code truncated-p timed-out-p)
  (let ((text (normalize-command-output (and output (strip-ansi output)))))
    (if (ui-fullscreen-p ui)
        (let ((body (with-output-to-string (out)
                      (when (and text (plusp (length text)))
                        (write-string text out))
                      (when truncated-p
                        (write-string "\n[output truncated]" out))
                      (cond
                        (timed-out-p
                         (format out "\nShell command timed out (exit ~A)."
                                 (or exit-code "?")))
                        ((and (integerp exit-code) (not (zerop exit-code)))
                         (format out "\nShell exit code ~D." exit-code))))))
          (ui-append-feedback ui :shell body)
          (ui-render ui))
        (progn
          (ui-close-reasoning ui)
          (ui-fresh-line ui)
          (when (and text (plusp (length text)))
            (ui-write ui "~A" text)
            (unless (char= (char text (1- (length text))) #\Newline)
              (ui-fresh-line ui)))
          (when truncated-p
            (ui-warning ui "Shell output truncated."))
          (cond
            (timed-out-p
             (ui-error ui "Shell command timed out (exit ~A)." (or exit-code "?")))
            ((and (integerp exit-code) (not (zerop exit-code)))
             (ui-info ui "Shell exit code ~D." exit-code)))
          (ui-fresh-line ui)))))

;;;; Status bar and entry rendering

(defun format-compact-tokens (count)
  (let ((count (or count 0)))
    (cond
      ((>= count 1000000)
       (let ((value (/ count 1000000.0d0)))
         (format nil "~,1FM" value)))
      ((>= count 1000)
       (let* ((value (/ count 1000.0d0))
              (rendered (format nil "~,1F" value)))
         (if (string-suffix-p ".0" rendered)
             (concat (subseq rendered 0 (- (length rendered) 2)) "K")
             (concat rendered "K"))))
      (t (format nil "~D" count)))))

(defun format-cost-value (cost &key (currency "USD"))
  (if (null cost)
      "n/a"
      (format nil "~A~,6F" (currency-symbol currency) cost)))

(defun format-usd-cost (cost currency)
  "Format a USD cost converted into CURRENCY."
  (if (null cost)
      "n/a"
      (format-cost-value (usd-to-currency cost currency) :currency currency)))

(defun ui-status-parts (ui)
  "Return (values left right) for the bottom info bar."
  (let* ((settings (ui-settings ui))
         (provider-object (settings-provider settings))
         (provider (settings-provider-name settings))
         (model (or (settings-model settings) "(no model)"))
         (used (or (ui-context-used ui) 0))
         (limit (settings-context-length settings))
         (cost (format-usd-cost (ui-session-cost ui)
                                (settings-currency settings)))
         (speed (settings-speed-label settings))
         (busy-prefix (if (and (ui-busy-p ui)
                               (ui-fullscreen-p ui)
                               (settings-terminal-progress settings))
                          "● " ""))
         (authorized (and provider-object
                           (provider-authorized-p provider-object)))
         (show-usage (and authorized (ui-usage-visible-p ui)))
         (left (if (not authorized)
                   "not logged in • run /login to get started"
                   (format nil "~A~A/~A • ~A • ~A"
                           busy-prefix provider model
                           (settings-thinking settings) speed)))
         (right (if show-usage
                    (format nil "~A/~A ~A"
                            (format-compact-tokens used)
                            (format-compact-tokens limit)
                            cost)
                    "")))
    (values left right)))

(defun ui-status-line (ui)
  (multiple-value-bind (left right) (ui-status-parts ui)
    (if (string-empty-p right)
        left
        (format nil "~A · ~A" left right))))

(defun ui-status-bar-render (ui width)
  (multiple-value-bind (left right) (ui-status-parts ui)
    (let* ((left-raw (truncate-string left (max 1 (- width (1+ (length right))))))
           (gap (max 1 (- width (length left-raw) (length right)))))
      (concat (paint-role ui :border left-raw)
              (make-string gap :initial-element #\Space)
              (paint-role ui :muted right)))))

;;;; Bottom info bar: agent strip (left) and git/toolchain info (center)

(defparameter *toolchain-version-probes*
  '(("node" ("node") ("--version") 2.0)
    ("python" ("python" "python3") ("--version") 2.0)
    ("java" ("java") ("-version") 2.0)
    ("go" ("go") ("version") 2.0)
    ("rust" ("rustc") ("--version") 2.0)
    ("ruby" ("ruby") ("--version") 2.0)
    ("php" ("php") ("--version") 2.0)
    ("swift" ("swift") ("--version") 2.0)
    ("dart" ("dart") ("--version") 2.0)
    ("flutter" ("flutter") ("--version") 4.0)
    ("matlab" ("matlab") ("-batch" "disp(version)") 4.0))
  "Ordered toolchain probes: (label executable-candidates arguments timeout).")

(defun ui-extract-version-number (text)
  (when (stringp text)
    (let* ((trimmed (trim-string text))
           (text (subseq trimmed 0 (min (length trimmed) 400)))
           (length (length text)))
      (loop for start below length
            when (digit-char-p (char text start))
              do (let ((end start))
                   (loop while (and (< end length)
                                    (or (digit-char-p (char text end))
                                        (char= (char text end) #\.)))
                         do (incf end))
                   (let ((token (string-right-trim "."
                                                   (subseq text start end))))
                     (when (and (find #\. token)
                                (plusp (length token)))
                       (return-from ui-extract-version-number
                         (truncate-string token 16)))))))))

(defun ui-probe-command-output (program arguments &key (timeout 2.0))
  "Run PROGRAM with ARGUMENTS and return combined output, or NIL on failure.
Uses a private timeout watchdog so background probes never interfere with the
active turn interrupt state."
  (handler-case
      (let* ((process (uiop:launch-program
                       (cons program
                             (mapcar (lambda (argument)
                                       (format nil "~A" argument))
                                     arguments))
                       :input :stream
                       :output :stream
                       :error-output :output
                       :external-format '(:utf-8 :replacement #\?)))
             (watchdog nil)
             (output ""))
        (unwind-protect
             (progn
               (ignore-errors (close (uiop:process-info-input process)))
               #+sb-thread
               (setf watchdog
                     (sb-thread:make-thread
                      (lambda ()
                        (sleep timeout)
                        (when (uiop:process-alive-p process)
                          (ignore-errors
                            (uiop:terminate-process process :urgent t))))
                      :name "common-harness-probe-timeout"))
               (let ((stream (uiop:process-info-output process))
                     (buffer (make-string 4096))
                     (chunks '())
                     (kept 0))
                 (loop for count = (read-sequence buffer stream)
                       while (plusp count)
                       do (when (< kept 32768)
                            (let ((take (min count (- 32768 kept))))
                              (push (subseq buffer 0 take) chunks)
                              (incf kept take))))
                 (ignore-errors (close stream))
                 (setf output (apply #'concat (nreverse chunks)))
                 (ignore-errors (uiop:wait-process process))))
          (when watchdog
            #+sb-thread
            (when (sb-thread:thread-alive-p watchdog)
              (ignore-errors (sb-thread:terminate-thread watchdog))))
          (ignore-errors (uiop:terminate-process process :urgent t)))
        (when (plusp (length output))
          output))
    (error () nil)))

(defun ui-git-raw-output (git directory &rest arguments)
  (let ((output (ui-probe-command-output
                 (uiop:native-namestring git)
                 (append (list "-C"
                               (uiop:native-namestring
                                (uiop:ensure-directory-pathname directory)))
                         arguments)
                 :timeout 2.0)))
    (when output
      (strip-ansi output))))

(defun ui-git-output (git directory &rest arguments)
  (let ((output (apply #'ui-git-raw-output git directory arguments)))
    (when output
      (let ((line (first-line (trim-string output))))
        (when (plusp (length line))
          line)))))

(defun ui-git-changed-file-count (porcelain-output)
  (count-if (lambda (line)
              (not (string-empty-p (trim-string line))))
            (split-lines (or porcelain-output ""))))

(defun ui-git-diff-stats (numstat-output)
  "Return (values insertions deletions) from `git diff --numstat` output."
  (let ((insertions 0)
        (deletions 0))
    (dolist (line (split-lines (or numstat-output "")))
      (let* ((trimmed (trim-string line))
             (fields (split-string trimmed #\Tab)))
        (when (>= (length fields) 2)
          (let ((added (ignore-errors (parse-integer (first fields))))
                (removed (ignore-errors (parse-integer (second fields)))))
            (when added (incf insertions added))
            (when removed (incf deletions removed))))))
    (values insertions deletions)))

(defun format-git-info (branch short-sha changed-count insertions deletions ahead)
  "Format compact git state: `branch [sha] · M: N +I -D · P:A`, hiding zero
working-tree changes and zero pending pushes."
  (let ((parts '()))
    (when (or (and branch (plusp (length branch))) short-sha)
      (push (if short-sha
                (format nil "~A [~A]" (or branch "HEAD") short-sha)
                (or branch "HEAD"))
            parts))
    (when (and changed-count (plusp changed-count))
      (push (format nil "M: ~D~@[ +~D~]~@[ -~D~]"
                    changed-count
                    (and insertions (plusp insertions) insertions)
                    (and deletions (plusp deletions) deletions))
            parts))
    (when (and ahead (plusp ahead))
      (push (format nil "P:~D" ahead) parts))
    (when parts
      (format nil "~{~A~^ · ~}" (nreverse parts)))))

(defun ui-git-summary (&optional (directory (uiop:getcwd)))
  "Return a compact git summary for DIRECTORY, or NIL."
  (let ((git (find-executable "git")))
    (when git
      (let ((inside (ui-git-output git directory "rev-parse" "--is-inside-work-tree")))
        (when (and inside (string= (string-downcase inside) "true"))
          (let* ((branch (or (ui-git-output git directory
                                            "rev-parse" "--abbrev-ref" "HEAD")
                             "HEAD"))
                 (short-sha (ui-git-output git directory
                                           "rev-parse" "--short" "HEAD"))
                 (changed-count
                   (ui-git-changed-file-count
                    (ui-git-raw-output git directory "status" "--porcelain")))
                 (numstat (ui-git-raw-output git directory "diff" "--numstat" "HEAD")))
            (multiple-value-bind (insertions deletions)
                (ui-git-diff-stats numstat)
              (let* ((ahead-text (ui-git-output git directory
                                                "rev-list" "--count"
                                                "@{upstream}..HEAD"))
                     (ahead (ignore-errors (parse-integer (or ahead-text "")))))
                (format-git-info branch short-sha changed-count
                                 insertions deletions ahead)))))))))

(defun ui-file-names-with-suffix (names suffixes)
  (some (lambda (name)
          (some (lambda (suffix)
                  (let ((position (- (length name) (length suffix))))
                    (and (>= position 0)
                         (string= name suffix :start1 position))))
                suffixes))
        names))

(defun ui-workspace-file-names (directory include-children)
  (let* ((directory (uiop:ensure-directory-pathname directory))
         (ignored '(".git" "node_modules" "vendor" "venv" ".venv" "build"
                    "dist" "target" "out" ".idea" ".vscode" "__pycache__"))
         (names (handler-case
                    (mapcar (lambda (path)
                              (string-downcase (file-namestring path)))
                            (uiop:directory-files directory))
                  (error () nil))))
    (when include-children
      (dolist (subdirectory (ignore-errors (uiop:subdirectories directory)))
        (let* ((parts (pathname-directory subdirectory))
               (sub-name (and parts (string-downcase (car (last parts))))))
          (unless (member sub-name ignored :test #'string=)
            (dolist (name (handler-case
                              (mapcar (lambda (path)
                                        (string-downcase (file-namestring path)))
                                      (uiop:directory-files subdirectory))
                            (error () nil)))
              (push name names))))))
    names))

(defun ui-file-contains-text-p (path needle)
  (handler-case
      (when (probe-file path)
        (let* ((content
                 (with-open-file (stream path
                                         :external-format '(:utf-8 :replacement #\?))
                   (let ((string (make-string (file-length stream))))
                     (let ((count (read-sequence string stream)))
                       (subseq string 0 count)))))
               (needle (string-downcase needle))
               (lower (string-downcase content))
               (length (length lower))
               (needle-length (length needle)))
          (loop for position from 0 to (- length needle-length)
                thereis (string= lower needle :start1 position))))
    (error () nil)))

(defun ui-detect-project-languages (&optional (directory (uiop:getcwd)))
  "Return the toolchain labels relevant to DIRECTORY based on project files."
  (let* ((directory (uiop:ensure-directory-pathname directory))
         (root (ui-workspace-file-names directory nil))
         (all (ui-workspace-file-names directory t))
         (labels '())
         (pubspec (merge-pathnames "pubspec.yaml" directory))
         (flutter-p (and (probe-file pubspec)
                         (ui-file-contains-text-p pubspec "flutter"))))
    (flet ((root-file-p (&rest names)
             (some (lambda (name)
                     (member (string-downcase name) root :test #'string=))
                   names))
           (any-file-p (&rest names)
             (some (lambda (name)
                     (member (string-downcase name) all :test #'string=))
                   names))
           (suffix-p (&rest suffixes)
             (ui-file-names-with-suffix all suffixes))
           (add (label condition)
             (when condition
               (push label labels))))
      (add "node"
           (or (root-file-p "package.json" "package-lock.json" "yarn.lock"
                            "pnpm-lock.yaml" "bun.lockb" "tsconfig.json"
                            ".nvmrc")
               (suffix-p ".js" ".mjs" ".cjs" ".ts" ".tsx" ".jsx")))
      (add "python"
           (or (root-file-p "pyproject.toml" "requirements.txt" "setup.py"
                            "setup.cfg" "pipfile" "poetry.lock" "uv.lock"
                            "environment.yml")
               (suffix-p ".py")))
      (add "java"
           (or (root-file-p "pom.xml" "build.gradle" "build.gradle.kts"
                            "settings.gradle" "settings.gradle.kts" "gradlew")
               (suffix-p ".java")))
      (add "go"
           (or (root-file-p "go.mod" "go.work")
               (suffix-p ".go")))
      (add "rust"
           (or (root-file-p "cargo.toml" "cargo.lock")
               (suffix-p ".rs")))
      (add "ruby"
           (or (root-file-p "gemfile" "rakefile" ".ruby-version")
               (suffix-p ".rb" ".gemspec")))
      (add "php"
           (or (root-file-p "composer.json" "composer.lock")
               (suffix-p ".php")))
      (add "swift"
           (or (root-file-p "package.swift")
               (suffix-p ".swift")))
      (add "flutter" flutter-p)
      (add "dart"
           (and (not flutter-p)
                (or (root-file-p "pubspec.yaml")
                    (suffix-p ".dart"))))
      (add "matlab"
           (or (suffix-p ".m" ".mlx")
               (any-file-p "startup.m"))))
    (loop for probe in *toolchain-version-probes*
          for label = (first probe)
          when (member label labels :test #'string=)
            collect label)))

(defun ui-toolchain-versions-for (labels)
  "Return installed versions for the toolchains in LABELS."
  (let ((entries '()))
    (dolist (probe *toolchain-version-probes*)
      (let* ((label (first probe))
             (candidates (second probe))
             (arguments (third probe))
             (timeout (fourth probe))
             (executable (some #'find-executable candidates)))
        (when (and (member label labels :test #'string=) executable)
          (let* ((output (ui-probe-command-output
                          (uiop:native-namestring executable)
                          arguments
                          :timeout timeout))
                 (version (ui-extract-version-number output)))
            (when version
              (push (format nil "~A ~A" label version) entries))))))
    (format nil "~{~A~^ · ~}" (nreverse entries))))

(defun ui-toolchain-versions ()
  "Return installed versions for the current workspace's project languages."
  (ui-toolchain-versions-for (ui-detect-project-languages)))

(defun ui-collect-environment-info (ui &key refresh-versions
                                          (directory (uiop:getcwd)))
  (let* ((directory (uiop:ensure-directory-pathname directory))
         (git (ui-git-summary directory))
         (languages (ui-detect-project-languages directory))
         (cache-key (cons (canonical-path-key directory) languages))
         (versions
           (if (or refresh-versions
                   (not (equal cache-key (ui-env-versions-key ui)))
                   (eq (ui-env-versions-cache ui) :unset))
               (let ((computed (ui-toolchain-versions-for languages)))
                 (setf (ui-env-versions-cache ui) computed
                       (ui-env-versions-key ui) cache-key)
                 computed)
               (ui-env-versions-cache ui)))
         (parts (remove-if #'string-empty-p (list git versions))))
    (format nil "~{~A~^ | ~}" parts)))

(defun ui-start-environment-probe (ui &key (force nil) (refresh-versions nil))
  "Refresh the git/toolchain info in the background and redraw when ready."
  (let ((now (get-internal-real-time))
        (minimum-interval (* 5 internal-time-units-per-second))
        (directory (uiop:getcwd)))
    (when (and (ui-fullscreen-p ui)
               (or force (not (ui-env-probe-started-p ui)))
               (or force
                   (null (ui-env-probe-time ui))
                   (> (- now (ui-env-probe-time ui)) minimum-interval)))
      (setf (ui-env-probe-started-p ui) t
            (ui-env-probe-time ui) now)
      #+sb-thread
      (sb-thread:make-thread
       (lambda ()
         (let ((info (ignore-errors
                       (ui-collect-environment-info
                        ui :refresh-versions refresh-versions
                           :directory directory))))
           (when (and info
                      (equal (canonical-path-key directory)
                             (canonical-path-key (uiop:getcwd))))
             (setf (ui-env-info ui) info)
             (when (ui-fullscreen-p ui)
               (ui-render ui)))))
       :name "common-harness-environment-probe")
      #-sb-thread
      (let ((info (ignore-errors
                    (ui-collect-environment-info
                     ui :refresh-versions refresh-versions
                        :directory directory))))
        (when info
          (setf (ui-env-info ui) info))))))

(defun ui-agents-plain-text (ui)
  (let* ((settings (ui-settings ui))
         (current (and settings
                       (agent-profile-name (settings-agent settings)))))
    (format nil "current: ~A" (or current "?"))))

(defun ui-agents-painted-text (ui)
  (let* ((settings (ui-settings ui))
         (current (and settings
                       (agent-profile-name (settings-agent settings)))))
    (concat (paint-role ui :muted "current: ")
            (paint-role ui :accent (or current "?")))))

(defun ui-fit-info-text (text limit)
  (let ((limit (max 0 limit)))
    (cond
      ((<= (length text) limit) text)
      ((<= limit 1) (subseq text 0 limit))
      (t (concat (subseq text 0 (1- limit)) "…")))))

(defun ui-info-bar-render (ui width)
  (let* ((width (max 20 width))
         (left-plain (ui-agents-plain-text ui))
         (max-left (min width (max 1 (floor (* width 0.35)))))
         (left-len (min (length left-plain) max-left))
         (left (if (> (length left-plain) max-left)
                   (paint-role ui :muted
                               (ui-fit-info-text left-plain max-left))
                   (ui-agents-painted-text ui)))
         (right-full (strip-ansi (or (ui-env-info ui) "")))
         (available (max 0 (- width left-len 1)))
         (right-plain (if (> (length right-full) available)
                          (ui-fit-info-text right-full available)
                          right-full))
         (right-len (length right-plain)))
    (if (plusp right-len)
        (concat left
                (make-string (max 1 (- width left-len right-len))
                             :initial-element #\Space)
                (paint-role ui :status right-plain))
        left)))

(defun ui-wrap-plain (text width)
  (let ((lines '())
        (logical-lines (split-lines (strip-ansi (or text "")))))
    (loop while (and (cdr logical-lines)
                     (string-empty-p (car (last logical-lines))))
          do (setf logical-lines (butlast logical-lines)))
    (dolist (logical logical-lines)
      (dolist (wrapped (wrap-ansi-line
                        (string-right-trim '(#\Space #\Tab #\Return) logical)
                        (max 1 width)))
        (push (string-right-trim '(#\Space #\Tab) wrapped) lines)))
    (if lines (nreverse lines) (list ""))))

(defun ui-border-role (role)
  (case role
    (:user :user-border)
    (:assistant :assistant-border)
    (:welcome :header)
    (t :border)))

(defun ui-box-lines (ui role header text width &key (prefix nil))
  (let* ((style (ui-box-style-for-role ui role))
         (top-left (getf style :top-left))
         (top-right (getf style :top-right))
         (bottom-left (getf style :bottom-left))
         (bottom-right (getf style :bottom-right))
         (horizontal (getf style :horizontal))
         (vertical (getf style :vertical))
         (box-width (max 20 width))
         (inner-width (max 1 (- box-width 2)))
         (body-prefix (or prefix (concat vertical " ")))
         (prefix-width (length (strip-ansi body-prefix)))
         (suffix (concat " " vertical))
         (suffix-width (length (strip-ansi suffix)))
         (inner (max 1 (- box-width prefix-width suffix-width)))
         (wrapped (ui-wrap-plain text inner))
         (border-role (ui-border-role role))
         (label (truncate-string (format nil "~A" header)
                                 (max 0 (- inner-width 3))))
         (fill (max 0 (- inner-width 3 (length label))))
         (top (concat (paint-role ui border-role
                                  (concat top-left horizontal " "))
                      (paint-role ui role label)
                      (paint-role ui border-role " ")
                      (paint-role ui border-role
                                  (make-string fill
                                               :initial-element
                                               (char horizontal 0)))
                      (paint-role ui border-role top-right)))
         (lines (list top)))
    (dolist (line wrapped)
      (let* ((visible (length (strip-ansi line)))
             (pad (make-string (max 0 (- inner visible))
                               :initial-element #\Space)))
        (push (concat (paint-role ui border-role body-prefix)
                      (paint-role ui role line)
                      pad
                      (paint-role ui border-role suffix))
              lines)))
    (push (paint-role ui border-role
                      (concat bottom-left
                              (make-string (max 0 (- box-width 2))
                                           :initial-element (char horizontal 0))
                              bottom-right))
          lines)
    (nreverse lines)))

(defun ui-diff-line-role (line)
  (cond
    ((string-prefix-p "+++" line) :accent)
    ((string-prefix-p "---" line) :accent)
    ((string-prefix-p "@@" line) :accent)
    ((string-prefix-p "+" line) :success)
    ((string-prefix-p "-" line) :error)
    ((string-prefix-p "..." line) :muted)
    (t :tool)))

(defun ui-diff-box-lines (ui header lines width)
  (let* ((style (ui-box-style-for-role ui :tool))
         (top-left (getf style :top-left))
         (top-right (getf style :top-right))
         (bottom-left (getf style :bottom-left))
         (bottom-right (getf style :bottom-right))
         (horizontal (getf style :horizontal))
         (vertical (getf style :vertical))
         (box-width (max 20 width))
         (inner-width (max 1 (- box-width 4)))
         (label (truncate-string (format nil "~A" header)
                                 (max 0 (- inner-width 3))))
         (fill (max 0 (- inner-width 1 (length label))))
         (top (concat (paint-role ui :border
                                  (concat top-left horizontal " "))
                      (paint-role ui :tool label)
                      (paint-role ui :border " ")
                      (paint-role ui :border
                                  (make-string fill
                                               :initial-element
                                               (char horizontal 0)))
                      (paint-role ui :border top-right)))
         (result (list top)))
    (dolist (logical lines)
      (let ((role (ui-diff-line-role logical)))
        (dolist (wrapped (ui-wrap-plain logical inner-width))
          (let* ((visible (length (strip-ansi wrapped)))
                 (pad (make-string (max 0 (- inner-width visible))
                                   :initial-element #\Space)))
            (push (concat (paint-role ui :border (concat vertical " "))
                          (paint-role ui role wrapped)
                          pad
                          (paint-role ui :border (concat " " vertical)))
                  result)))))
    (push (paint-role ui :border
                      (concat bottom-left
                              (make-string (max 0 (- box-width 2))
                                           :initial-element (char horizontal 0))
                              bottom-right))
          result)
    (nreverse result)))

(defun ui-tool-entry-lines (ui entry width)
  (let* ((meta (ui-entry-meta entry))
         (name (or (getf meta :name) "tool"))
         (summary (or (getf meta :summary) (ui-entry-text entry) ""))
         (first-summary (first-line (strip-ansi summary)))
         (result (getf meta :result))
         (success (getf meta :success))
         (elapsed (getf meta :elapsed))
         (diff (getf meta :diff))
         (diff-lines (getf diff :lines))
         (diff-stats (getf diff :stats))
         (finished-p (numberp elapsed))
         (bash-p (string= name "bash"))
         (expanded (ui-thinking-expanded ui))
         (vertical (getf (ui-box-style-for-role ui :tool) :vertical))
         (prefix (concat vertical " "))
         (line (cond
                 (bash-p
                  (if (string-empty-p first-summary)
                      "Executing"
                      (format nil "Executing · ~A" first-summary)))
                 ((string-empty-p summary) name)
                 (t (format nil "~A · ~A" name first-summary))))
         (line-with-stats
           (if (and diff-stats finished-p)
               (format nil "~A  ~A" line diff-stats)
               line)))
    (if expanded
        (if (and diff-lines finished-p)
            (ui-diff-box-lines ui (concat "⚙ " line-with-stats)
                               diff-lines width)
            (let* ((status (if finished-p
                               (format nil "~A, ~A"
                                       (if success "OK" "FAILED")
                                       (format-seconds elapsed))
                               "Executing"))
                   (body (with-output-to-string (out)
                           (when (getf meta :arguments)
                             (format out "args: ~A~%"
                                     (truncate-string
                                      (strip-ansi (getf meta :arguments)) 400)))
                           (if finished-p
                               (format out "~A~%↳ ~A"
                                       status
                                       (truncate-string
                                        (first-line (strip-ansi (or result "")))
                                        180))
                               (format out "~A: ~A"
                                       status
                                       (if (string-empty-p first-summary)
                                           name
                                           first-summary))))))
              (ui-box-lines ui :tool (if bash-p line (concat "⚙ " line))
                            body width)))
        (let* ((status-text
                 (when finished-p
                   (format nil "~A, ~A · "
                           (if success "OK" "FAILED")
                           (format-seconds elapsed))))
               (prefix-text
                 (concat (paint-role ui :border prefix)
                         (if finished-p
                             (concat
                              (paint-role ui
                                          (if success :success :error)
                                          (subseq status-text 0
                                                  (- (length status-text) 3)))
                              (paint-role ui :muted " · "))
                             "")))
               (body-text
                 (cond
                   (bash-p (concat "Executing: " first-summary))
                   (finished-p (concat "⚙ " line-with-stats))
                   (t (concat "Executing " line))))
               (available (max 1 (- width
                                    (length (strip-ansi prefix-text))))))
          (list (concat prefix-text
                        (paint-role ui :tool
                                    (truncate-string body-text available))))))))

(defun ui-entry-render-lines (ui entry width)
  (let* ((settings (ui-settings ui))
         (kind (ui-entry-kind entry))
         (text (ui-entry-text entry)))
    (case kind
      (:welcome
       (ui-box-lines ui :welcome
                     (or (getf (ui-entry-meta entry) :label) "skill0")
                     text width))
      (:hint
       (list (paint-role ui :border (truncate-string text width))))
      (:user
       (ui-box-lines ui :user
                     (format nil "~A ❯" (settings-identity-user settings))
                     text width))
      (:assistant
       (ui-box-lines ui :assistant
                     (format nil "~A · ~A/~A"
                             (settings-identity-assistant settings)
                             (settings-provider-name settings)
                             (or (settings-model settings) "(no model)"))
                     text width))
      (:plan
       (ui-box-lines ui :welcome
                     (or (getf (ui-entry-meta entry) :label) "Plan")
                     text width))
      (:thinking
       (let ((vertical (getf (ui-box-style-for-role ui :thinking) :vertical)))
         (if (ui-thinking-expanded ui)
             (ui-box-lines ui :thinking
                           "thinking · Ctrl+E to collapse"
                           text width
                           :prefix (concat vertical " "))
             (let ((count (length (strip-ansi text))))
               (list (paint-role
                      ui :muted
                      (truncate-string
                       (format nil "~A thinking · ~D chars hidden · Ctrl+E to expand"
                               vertical count)
                       width)))))))
      (:tool
       (ui-tool-entry-lines ui entry width))
      (:shell
       (ui-box-lines ui :tool "shell" text width))
      (:notice
       (loop for logical in (split-lines text)
             for first-line-p = t then nil
             append (ui-wrap-plain
                     (if (string-empty-p logical)
                         ""
                         (concat (if first-line-p "  • " "    ") logical))
                     width)))
      (:warning
       (mapcar (lambda (line)
                 (paint-role ui :warning (concat "  ⚠ " line)))
               (ui-wrap-plain text (max 1 (- width 4)))))
      (:error
       (mapcar (lambda (line)
                 (paint-role ui :error (concat "  ✗ " line)))
               (ui-wrap-plain text (max 1 (- width 4)))))
      (:raw
       (mapcar (lambda (line)
                 (if (string-empty-p line)
                     ""
                     (paint-role ui :muted (concat "  " line))))
               (ui-wrap-plain text (max 1 (- width 2)))))
      (t
       (ui-wrap-plain text width)))))

(defun ui-current-visual-cache-key (ui)
  (let ((settings (ui-settings ui)))
    (list (ui-thinking-expanded ui)
          (ui-color ui)
          (ui-visual-version ui)
          (and settings
               (list (settings-theme settings)
                     (settings-dialog-style settings)
                     (settings-identity-user settings)
                     (settings-identity-assistant settings)
                     (settings-provider-name settings)
                     (settings-model settings))))))

(defun ui-compute-visual-lines (ui width)
  (let ((lines '())
        (count (length (ui-entries ui))))
    (loop for index below count
          for entry = (aref (ui-entries ui) index)
          do (let ((rendered (ui-entry-render-lines ui entry width)))
               (dolist (line rendered)
                 (push line lines)))
             (when (and (not (eq (ui-entry-kind entry) :raw))
                        (< index (1- count)))
               (push "" lines)))
    (nreverse lines)))

(defun ui-visual-lines (ui width)
  "Return rendered conversation lines, reusing the cached wrapping when neither
the transcript nor the render-affecting UI state changed."
  (let ((width (max 1 width))
        (key (ui-current-visual-cache-key ui)))
    (if (and (= width (ui-visual-cache-width ui))
             (equal key (ui-visual-cache-key ui)))
        (ui-visual-cache ui)
        (let ((lines (ui-compute-visual-lines ui width)))
          (setf (ui-visual-cache ui) lines
                (ui-visual-cache-width ui) width
                (ui-visual-cache-key ui) key)
          lines))))

(defun ui-plan-entry (ui)
  (loop for index below (length (ui-entries ui))
        for entry = (aref (ui-entries ui) index)
        when (eq (ui-entry-kind entry) :plan)
          return entry))

(defun ui-set-plan (ui markdown todos &key path)
  "Update the plan markdown and right-column TODO list."
  (let ((todos (copy-list todos)))
    (setf (ui-plan-todos ui) todos
          (ui-plan-markdown ui) markdown
          (ui-plan-path ui) path)
    (when (and (ui-fullscreen-p ui)
               (stringp markdown)
               (not (string-empty-p markdown)))
      (let ((entry (or (ui-plan-entry ui)
                       (ui-append-entry ui :plan ""))))
        (setf (ui-entry-text entry) markdown
              (ui-entry-meta entry)
              (list :label (if path
                               (format nil "Plan · ~A" path)
                               "Plan")))
        (incf (ui-visual-version ui))))
    (when (ui-fullscreen-p ui)
      (ui-render ui))
    ui))

(defun ui-clear-plan (ui)
  "Remove the current plan markdown and TODO sidebar."
  (setf (ui-plan-todos ui) nil
        (ui-plan-markdown ui) nil
        (ui-plan-path ui) nil)
  (let* ((old (ui-entries ui))
         (kept (loop for index below (length old)
                     for entry = (aref old index)
                     unless (eq (ui-entry-kind entry) :plan)
                       collect entry))
         (new (make-array (length kept) :adjustable t :fill-pointer (length kept))))
    (loop for entry in kept for index from 0
          do (setf (aref new index) entry))
    (setf (ui-entries ui) new)
    (incf (ui-visual-version ui)))
  (when (ui-fullscreen-p ui)
    (ui-render ui))
  nil)

(defun ui-todo-sidebar-lines (ui width)
  "Render the right-hand TODO column for the current plan."
  (let ((todos (ui-plan-todos ui))
        (width (max 12 width))
        (lines '())
        (capacity (max 1 (- (ui-height ui) 6))))
    (when todos
      (let* ((done (count-if (lambda (todo)
                               (string= (getf todo :status) "completed"))
                             todos))
            (horizontal (char (getf (ui-box-style ui) :horizontal) 0)))
        (push (paint-role ui :accent
                          (truncate-string
                           (format nil "TODOs ~D/~D" done (length todos))
                           width))
              lines)
        (push (paint-role ui :border
                          (make-string (max 1 (min width 18))
                                       :initial-element horizontal))
              lines)
        (let ((shown 0))
          (dolist (todo todos)
            (when (< shown capacity)
              (let* ((content (or (getf todo :content) ""))
                     (status (or (getf todo :status) "pending"))
                     (completed (string= status "completed"))
                     (active (string= status "in_progress"))
                     (display (cond
                                (completed (concat "~" content "~"))
                                (active (concat "▸ " content))
                                (t (concat "○ " content))))
                     (wrapped (ui-wrap-plain display
                                             (max 1 (- width 2)))))
                (dolist (line wrapped)
                  (when (< shown capacity)
                    (push (paint-role ui
                                      (cond (completed :muted)
                                            (active :accent)
                                            (t :tool))
                                      (truncate-string
                                       (concat " " line) width))
                          lines)
                    (incf shown))))))
          (when (< shown (length todos))
            (push (paint-role ui :muted
                              (truncate-string
                               (format nil " … +~D more"
                                       (- (length todos) shown))
                               width))
                  lines)))))
    (nreverse lines)))

(defun ui-session-sidebar-lines (ui width)
  "Render the left-hand Session column: active/running session first, then
saved historical conversations. Running sessions use an ASCII spinner."
  (let* ((width (max 14 width))
         (entries (ui-session-sidebar-entries ui))
         (capacity (max 1 (- (ui-height ui) 7)))
         (horizontal (char (getf (ui-box-style ui) :horizontal) 0))
         (frames *session-sidebar-frames*)
         (frame (nth (mod (max 0 (or (ui-title-frame ui) 0))
                          (length frames))
                     frames))
         (lines '()))
    (push (paint-role ui :accent
                      (truncate-string (format nil "Sessions ~D" (length entries))
                                       width))
          lines)
    (push (paint-role ui :border
                      (make-string (max 1 (min width 18))
                                   :initial-element horizontal))
          lines)
    (if (null entries)
        (push (paint-role ui :muted
                          (truncate-string " (no sessions)" width))
              lines)
        (let ((shown 0))
          (dolist (entry entries)
            (when (< shown capacity)
              (let* ((name (or (getf entry :name) "(unsaved)"))
                     (active (getf entry :active))
                     (running (and active (ui-busy-p ui)))
                     (prefix (cond
                               (running (format nil "[~A] " frame))
                               (active "[>] ")
                               (t "[.] ")))
                     (role (cond
                             (running :accent)
                             (active :accent)
                             (t :muted))))
                (push (paint-role ui role
                                  (truncate-string (concat prefix name) width))
                      lines)
                (incf shown))))
          (when (< shown (length entries))
            (push (paint-role ui :muted
                              (truncate-string
                               (format nil " ... +~D more"
                                       (- (length entries) shown))
                               width))
                  lines))))
    (nreverse lines)))

(defun ui-feedback-visual-lines (ui width)
  "Render system/notification entries shown outside the conversation transcript."
  (let ((lines '())
        (count (length (ui-feedback ui))))
    (loop for index below count
          for entry = (aref (ui-feedback ui) index)
          do (let ((rendered (ui-entry-render-lines ui entry width)))
               (dolist (line rendered)
                 (push line lines)))
             (when (and (not (eq (ui-entry-kind entry) :raw))
                        (< index (1- count)))
               (push "" lines)))
    (nreverse lines)))

;;;; Completion rendering and input state

(defun ui-completion-line (ui item width &key selected)
  (let* ((label (completion-item-label item))
         (description (completion-item-description item))
         (text (if (string-empty-p description)
                   (format nil "~A ~A" (if selected "▸" " ") label)
                   (format nil "~A ~A — ~A"
                           (if selected "▸" " ") label description))))
    (paint-role ui (if selected :accent :muted)
                (strip-ansi (truncate-string text width)))))

(defun ui-completion-display-lines (ui width max-lines)
  (let* ((cycle (ui-completion-cycle ui))
         (matches (or cycle (ui-completion-matches ui))))
    (when (and (ui-completion-enabled-p ui)
               (ui-input-active-p ui)
               matches
               (> max-lines 0))
      (let* ((total (length matches))
             (selected (if (and cycle
                                (< (ui-completion-cycle-index ui) total))
                           (ui-completion-cycle-index ui)
                           0))
             (visible (if (> total max-lines) (max 1 (1- max-lines)) max-lines))
             (start (if (> total visible)
                        (max 0 (min (- total visible)
                                    (- selected (floor visible 2))))
                        0))
             (end (min total (+ start visible)))
             (lines
               (loop for index from start below end
                     for item = (nth index matches)
                     collect (ui-completion-line ui item width
                                                 :selected (= index selected)))))
        (if (> total visible)
            (append lines
                    (list (paint-role
                           ui :muted
                           (strip-ansi
                            (truncate-string
                             (format nil "  … ~D more · Tab cycles"
                                     (- total visible))
                             width)))))
            lines)))))

(defun ui-input-render-values (ui width)
  "Return (values line cursor-column-1-based)."
  (let* ((style (ui-box-style ui))
         (label (concat (getf style :top-left)
                        (getf style :horizontal)
                        " "
                        (ui-user-prompt-label ui)))
         (label (if (> (length label) (max 1 (- width 2)))
                    (subseq label 0 (max 1 (- width 2)))
                    label))
         (prefix-visible (length label))
         (input (ui-input ui))
         (cursor (min (max 0 (ui-input-cursor ui)) (length input)))
         (available (max 1 (- width prefix-visible)))
         (start (if (> cursor available) (- cursor available) 0))
         (end (min (length input) (+ start available)))
         (visible-input (subseq input start end))
         (cursor-column (+ prefix-visible (1+ (- cursor start)))))
    (values (concat (paint-role ui :input label)
                    visible-input)
            (min width (max 1 cursor-column)))))

(defun ui-update-completions (ui)
  (setf (ui-completion-matches ui)
        (when (and (ui-completion-enabled-p ui)
                   (ui-input-active-p ui))
          (completion-items-for-input (ui-input ui)))))

(defun ui-reset-completion-cycle (ui)
  (setf (ui-completion-cycle ui) nil
        (ui-completion-cycle-index ui) 0))

(defun ui-set-input (ui text &optional cursor)
  (setf (ui-input ui) text
        (ui-input-cursor ui) (or cursor (length text))))

(defun ui-cycle-completion (ui direction)
  (let* ((matches (or (ui-completion-cycle ui)
                      (completion-items-for-input (ui-input ui))))
         (count (length matches)))
    (when (plusp count)
      (let ((index (mod (+ (ui-completion-cycle-index ui) direction) count)))
        (setf (ui-completion-cycle ui) matches
              (ui-completion-cycle-index ui) index)
        (ui-set-input ui (completion-item-value (nth index matches)))))))

(defun ui-complete-input (ui)
  (let* ((input (ui-input ui))
         (matches (completion-items-for-input input))
         (cycle (ui-completion-cycle ui)))
    (cond
      ((and cycle
            (plusp (length cycle))
            (string= input
                     (completion-item-value
                      (nth (ui-completion-cycle-index ui) cycle))))
       (ui-cycle-completion ui 1))
      ((null matches) nil)
      ((= (length matches) 1)
       (let* ((item (first matches))
              (completed (concat (completion-item-value item)
                                 (completion-item-suffix item))))
         (ui-set-input ui completed)
         (ui-reset-completion-cycle ui)))
      (t
       (let ((common (longest-common-prefix
                      (mapcar #'completion-item-value matches))))
         (cond
           ((and (> (length common) (length input))
                 (not (char= (char common (1- (length common))) #\Space)))
            (ui-set-input ui common)
            (ui-reset-completion-cycle ui))
           (cycle
            (ui-cycle-completion ui 1))
           (t
            (setf (ui-completion-cycle ui) matches
                  (ui-completion-cycle-index ui) 0)
            (ui-set-input ui (completion-item-value (first matches))))))))))

(defun ui-delete-char-backward (ui)
  (let ((cursor (ui-input-cursor ui)))
    (when (> cursor 0)
      (let ((input (ui-input ui)))
        (setf (ui-input ui)
              (concat (subseq input 0 (1- cursor))
                      (subseq input cursor))
              (ui-input-cursor ui) (1- cursor))
        (ui-reset-completion-cycle ui)))))

(defun ui-delete-char-forward (ui)
  (let ((input (ui-input ui))
        (cursor (ui-input-cursor ui)))
    (when (< cursor (length input))
      (setf (ui-input ui)
            (concat (subseq input 0 cursor)
                    (subseq input (1+ cursor))))
      (ui-reset-completion-cycle ui))))

(defun ui-delete-word-backward (ui)
  (let* ((input (ui-input ui))
         (cursor (ui-input-cursor ui))
         (position cursor))
    (loop while (and (> position 0)
                     (char= (char input (1- position)) #\Space))
          do (decf position))
    (loop while (and (> position 0)
                     (not (char= (char input (1- position)) #\Space)))
          do (decf position))
    (when (< position cursor)
      (setf (ui-input ui)
            (concat (subseq input 0 position)
                    (subseq input cursor))
            (ui-input-cursor ui) position)
      (ui-reset-completion-cycle ui))))

(defun ui-insert-char (ui character)
  (let* ((input (ui-input ui))
         (cursor (ui-input-cursor ui)))
    (setf (ui-input ui)
          (concat (subseq input 0 cursor)
                  (string character)
                  (subseq input cursor))
          (ui-input-cursor ui) (1+ cursor))
    (ui-reset-completion-cycle ui)))

(defun ui-scroll-conversation (ui delta)
  (let* ((width (max 20 (ui-width ui)))
         (lines (length (ui-visual-lines ui width)))
         (body-height (max 1 (- (ui-height ui) 3)))
         (max-offset (max 0 (- lines body-height))))
    (setf (ui-scroll-offset ui)
          (max 0 (min max-offset (+ (ui-scroll-offset ui) delta))))))

(defun ui-toggle-thinking-expanded (ui)
  (setf (ui-thinking-expanded ui) (not (ui-thinking-expanded ui)))
  (incf (ui-visual-version ui))
  (ui-render ui)
  (ui-thinking-expanded ui))

(defun ui-set-update-status (ui text)
  (setf (ui-update-status ui) text)
  (ui-render ui))

(defun ui-set-history (ui history)
  (setf (ui-message-history ui) (copy-list history)
        (ui-message-history-index ui) nil
        (ui-message-history-draft ui) nil))

(defun ui-history-navigate (ui direction)
  (let* ((history (ui-message-history ui))
         (length (length history))
         (index (ui-message-history-index ui)))
    (when (plusp length)
      (cond
        ((null index)
         (when (< direction 0)
           (let ((new-index (1- length)))
             (setf (ui-message-history-draft ui) (ui-input ui)
                   (ui-message-history-index ui) new-index)
             (ui-set-input ui (nth new-index history))
             (ui-reset-completion-cycle ui)
             t)))
        (t
         (let ((new-index (+ index direction)))
           (cond
             ((< new-index 0)
              (ui-set-input ui (nth 0 history))
              (setf (ui-message-history-index ui) 0)
              t)
             ((>= new-index length)
              (ui-set-input ui (or (ui-message-history-draft ui) ""))
              (setf (ui-message-history-index ui) nil
                    (ui-message-history-draft ui) nil)
              t)
             (t
              (ui-set-input ui (nth new-index history))
              (setf (ui-message-history-index ui) new-index)
              (ui-reset-completion-cycle ui)
              t))))))))

;;;; Clipboard and transcript selection

(defvar *clipboard-getter* nil
  "Test override returning clipboard text.")
(defvar *clipboard-setter* nil
  "Test override accepting clipboard text and returning success.")

(defun ui-base64-encode (string)
  (let* ((alphabet "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
         (bytes (handler-case
                    #+sbcl (sb-ext:string-to-octets (or string "") :external-format :utf-8)
                    #-sbcl (map '(vector (unsigned-byte 8))
                                (lambda (character)
                                  (logand (char-code character) #xFF))
                                (or string ""))
                  (error () #())))
         (length (length bytes)))
    (with-output-to-string (out)
      (loop for index from 0 below length by 3
            for remaining = (- length index)
            for b1 = (aref bytes index)
            for b2 = (and (> remaining 1) (aref bytes (1+ index)))
            for b3 = (and (> remaining 2) (aref bytes (+ index 2)))
            for triple = (+ (ash b1 16)
                            (if b2 (ash b2 8) 0)
                            (or b3 0))
            do (write-char (char alphabet (logand (ash triple -18) 63)) out)
               (write-char (char alphabet (logand (ash triple -12) 63)) out)
               (if b2
                   (write-char (char alphabet (logand (ash triple -6) 63)) out)
                   (write-char #\= out))
               (if b3
                   (write-char (char alphabet (logand triple 63)) out)
                   (write-char #\= out)))))
)

(defun ui-clipboard-command-get ()
  #+(and sbcl win32) nil
  #-(and sbcl win32)
  (handler-case
      (cond
        ((find-executable "pbpaste")
         (ui-probe-command-output
          (uiop:native-namestring (find-executable "pbpaste")) nil :timeout 1.5))
        ((find-executable "wl-paste")
         (ui-probe-command-output
          (uiop:native-namestring (find-executable "wl-paste"))
          '("--no-newline") :timeout 1.5))
        ((find-executable "xclip")
         (ui-probe-command-output
          (uiop:native-namestring (find-executable "xclip"))
          '("-selection" "clipboard" "-o") :timeout 1.5))
        ((find-executable "xsel")
         (ui-probe-command-output
          (uiop:native-namestring (find-executable "xsel"))
          '("--clipboard" "--output") :timeout 1.5))
        (t nil))
    (error () nil)))

(defun ui-clipboard-write-command (program arguments text)
  #-(and sbcl win32)
  (handler-case
      (let ((process (uiop:launch-program
                      (cons (uiop:native-namestring program) arguments)
                      :input :stream
                      :output :stream
                      :error-output :output
                      :external-format '(:utf-8 :replacement #\?))))
        (unwind-protect
             (progn
               (let ((input (uiop:process-info-input process)))
                 (write-string (or text "") input)
                 (finish-output input)
                 (close input))
               (ignore-errors (close (uiop:process-info-output process)))
               (let ((code (uiop:wait-process process)))
                 (and (integerp code) (zerop code))))
          (ignore-errors (close (uiop:process-info-input process))))
        )
    (error () nil)))

(defun ui-clipboard-command-set (text)
  #+(and sbcl win32) nil
  #-(and sbcl win32)
  (let ((program nil)
        (arguments nil))
    (cond
      ((setf program (find-executable "pbcopy"))
       (setf arguments nil))
      ((setf program (find-executable "wl-copy"))
       (setf arguments nil))
      ((setf program (find-executable "xclip"))
       (setf arguments '("-selection" "clipboard" "-i")))
      ((setf program (find-executable "xsel"))
       (setf arguments '("--clipboard" "--input"))))
    (and program (ui-clipboard-write-command program arguments text))))

(defun ui-osc52-copy (ui text)
  (handler-case
      (progn
        (ui-write-raw ui
                      (format nil "~C]52;c;~A~C\\"
                              #\Escape (ui-base64-encode text) #\Escape))
        t)
    (error () nil)))

(defun ui-clipboard-get-text ()
  (if *clipboard-getter*
      (ignore-errors (funcall *clipboard-getter*))
      #+(and sbcl win32) (windows-clipboard-get-text)
      #-(and sbcl win32) (ui-clipboard-command-get)))

(defun ui-clipboard-set-text (text &optional ui)
  (if *clipboard-setter*
      (ignore-errors (funcall *clipboard-setter* text))
      #+(and sbcl win32) (windows-clipboard-set-text text)
      #-(and sbcl win32)
      (or (ui-clipboard-command-set text)
          (and ui (ui-osc52-copy ui text)))))

(defun ui-normalize-paste-text (text)
  (let* ((text (or text ""))
         (text (string-replace-all
                text (format nil "~C~C" #\Return #\Newline) (string #\Newline)))
         (text (string-replace-all text (string #\Return) (string #\Newline)))
         (text (string-replace-all text (string #\Tab) "    "))
         (text (string-trim '(#\Newline) text)))
    (map 'string (lambda (character)
                   (if (char= character #\Newline) #\Space character))
         text)))

(defun ui-insert-string-into-input (ui text)
  (let* ((inserted (ui-normalize-paste-text text))
         (input (ui-input ui))
         (cursor (min (max 0 (ui-input-cursor ui)) (length input))))
    (when (plusp (length inserted))
      (setf (ui-input ui)
            (concat (subseq input 0 cursor)
                    inserted
                    (subseq input cursor))
            (ui-input-cursor ui) (+ cursor (length inserted)))
      (ui-reset-completion-cycle ui))
    inserted))

(defun ui-modal-edit-append (modal text)
  (let ((inserted (ui-normalize-paste-text text)))
    (when (plusp (length inserted))
      (setf (ui-modal-edit-text modal)
            (concat (or (ui-modal-edit-text modal) "") inserted)))
    inserted))

(defun ui-modal-clipboard-event (ui modal event)
  "Handle clipboard keys while a modal text field is active."
  (cond
    ((eq event :ctrl-v)
     (let ((text (ui-clipboard-get-text)))
       (when text
         (ui-modal-edit-append modal text))
       t))
    ((and (consp event) (eq (first event) :paste))
     (ui-modal-edit-append modal (second event))
     t)
    ((and (consp event) (eq (first event) :right-click))
     (let ((text (ui-clipboard-get-text)))
       (when text
         (ui-modal-edit-append modal text))
       t))
    ((eq event :ctrl-c)
     (let ((text (or (ui-modal-edit-text modal) "")))
       (when (plusp (length text))
         (ui-clipboard-set-text text ui))
       text))
    (t nil)))

(defun ui-clear-selection (ui)
  (setf (ui-selection-start-row ui) nil
        (ui-selection-start-col ui) nil
        (ui-selection-end-row ui) nil
        (ui-selection-end-col ui) nil
        (ui-selection-active-p ui) nil
        (ui-selection-dragging-p ui) nil
        (ui-selection-dragged-p ui) nil))

(defun ui-selection-normalized (ui)
  (when (and (ui-selection-active-p ui)
             (integerp (ui-selection-start-row ui))
             (integerp (ui-selection-start-col ui))
             (integerp (ui-selection-end-row ui))
             (integerp (ui-selection-end-col ui)))
    (let ((r1 (ui-selection-start-row ui))
          (c1 (ui-selection-start-col ui))
          (r2 (ui-selection-end-row ui))
          (c2 (ui-selection-end-col ui)))
      (if (or (< r2 r1) (and (= r2 r1) (< c2 c1)))
          (values r2 c2 r1 c1)
          (values r1 c1 r2 c2)))))

(defun ui-selection-text (ui)
  (multiple-value-bind (r1 c1 r2 c2) (ui-selection-normalized ui)
    (when (and r1 (ui-rendered-rows ui))
      (let* ((rows (ui-rendered-rows ui))
             (height (length rows)))
        (when (and (>= r1 0) (< r1 height))
          (let ((end-row (min r2 (1- height)))
                (lines '()))
            (loop for row from r1 to end-row
                  for line = (or (aref rows row) "")
                  for length = (length line)
                  for from = (if (= row r1) (max 0 (min c1 length)) 0)
                  for to = (if (= row end-row)
                               (max 0 (min (1+ c2) length))
                               length)
                  do (push (string-right-trim '(#\Space #\Tab)
                                              (subseq line (min from to) (max from to)))
                           lines))
            (let ((text (join-lines (nreverse lines))))
              (when (plusp (length (string-trim '(#\Space #\Tab #\Newline) text)))
                text))))))))

(defun ui-highlight-ansi-range (line start end)
  "Reverse-video the visible columns START..END (0-based, END exclusive) of LINE
while preserving ANSI styling."
  (if (or (null line) (>= start end) (>= start (length (strip-ansi line))))
      line
      (let ((reset (format nil "~C[0m" #\Escape))
            (reverse-on (format nil "~C[7m" #\Escape))
            (reverse-off (format nil "~C[27m" #\Escape)))
        (with-output-to-string (out)
          (let ((index 0)
                (visible 0)
                (active nil)
                (length (length line)))
            (loop while (< index length)
                  for character = (char line index)
                  do (cond
                       ((char= character #\Escape)
                        (let* ((sequence-end (ansi-sequence-end line index))
                               (sequence (subseq line index sequence-end)))
                          (write-string sequence out)
                          (when (and active
                                     (or (string= sequence reset)
                                         (string= sequence (format nil "~C[m" #\Escape))))
                            (write-string reverse-on out))
                          (setf index sequence-end)))
                       ((char= character #\Tab)
                        (loop repeat 4
                              do (when (and (not active)
                                            (>= visible start)
                                            (< visible end))
                                   (write-string reverse-on out)
                                   (setf active t))
                                 (when (and active (>= visible end))
                                   (write-string reverse-off out)
                                   (setf active nil))
                                 (write-char #\Space out)
                                 (incf visible))
                        (incf index))
                       (t
                        (when (and (not active)
                                   (>= visible start)
                                   (< visible end))
                          (write-string reverse-on out)
                          (setf active t))
                        (when (and active (>= visible end))
                          (write-string reverse-off out)
                          (setf active nil))
                        (write-char character out)
                        (incf visible)
                        (incf index))))
            (when active
              (write-string reverse-off out)))))))

(defun ui-screen-coordinates (ui x y)
  (let* ((row (max 0 (1- y)))
         (col (max 0 (1- x)))
         (rows (ui-rendered-rows ui))
         (max-row (if rows (1- (length rows)) (max 0 (1- (ui-height ui))))))
    (values (min row (max 0 max-row)) col)))

(defun ui-mouse-event-p (event)
  (and (consp event)
       (member (first event)
               '(:mouse-down :mouse-drag :mouse-up :right-click)
               :test #'eq)))

(defun ui-last-copyable-text (ui)
  (let* ((entries (ui-entries ui))
         (count (length entries)))
    (loop for index from (1- count) downto 0
          for entry = (aref entries index)
          when (and (member (ui-entry-kind entry) '(:assistant :user) :test #'eq)
                    (plusp (length (strip-ansi (or (ui-entry-text entry) "")))))
            return (ui-entry-text entry))))

(defun ui-copy-for-ctrl-c (ui)
  (cond
    ((ui-selection-active-p ui)
     (let ((text (ui-selection-text ui)))
       (when text
         (ui-clipboard-set-text text ui)
         (ui-clear-selection ui)
         (ui-info ui "Copied selection (~D chars)." (length text)))
       text))
    ((and (ui-input-active-p ui) (plusp (length (ui-input ui))))
     (let ((text (ui-input ui)))
       (ui-clipboard-set-text text ui)
       (ui-info ui "Copied input (~D chars)." (length text))
       text))
    (t
     (let ((text (ui-last-copyable-text ui)))
       (if text
           (progn
             (ui-clipboard-set-text text ui)
             (ui-info ui "Copied last message (~D chars)." (length text))
             text)
           (progn
             (ui-info ui "Nothing to copy.")
             nil))))))

(defun ui-handle-mouse-event (ui event)
  (when (and (ui-mouse-event-p event) (null (ui-modal ui)))
    (let ((kind (first event))
          (x (second event))
          (y (third event)))
      (cond
        ((eq kind :mouse-down)
         (multiple-value-bind (row col) (ui-screen-coordinates ui x y)
           (setf (ui-selection-start-row ui) row
                 (ui-selection-start-col ui) col
                 (ui-selection-end-row ui) row
                 (ui-selection-end-col ui) col
                 (ui-selection-active-p ui) t
                 (ui-selection-dragging-p ui) t
                 (ui-selection-dragged-p ui) nil))
         t)
        ((eq kind :mouse-drag)
         (when (ui-selection-dragging-p ui)
           (multiple-value-bind (row col) (ui-screen-coordinates ui x y)
             (setf (ui-selection-end-row ui) row
                   (ui-selection-end-col ui) col
                   (ui-selection-dragged-p ui) t))
           t))
        ((eq kind :mouse-up)
         (when (ui-selection-dragging-p ui)
           (multiple-value-bind (row col) (ui-screen-coordinates ui x y)
             (setf (ui-selection-end-row ui) row
                   (ui-selection-end-col ui) col))
           (setf (ui-selection-dragging-p ui) nil)
           (if (ui-selection-dragged-p ui)
               (let ((text (ui-selection-text ui)))
                 (when text
                   (ui-clipboard-set-text text ui)))
               (ui-clear-selection ui))
           t))
        ((eq kind :right-click)
         (let ((text (ui-clipboard-get-text)))
           (when (and text (ui-input-active-p ui))
             (ui-insert-string-into-input ui text))
           t))))))

;;;; Key reading

(defun stdin-ready-p (timeout)
  "Non-destructive readiness check for standard input. Check SBCL's buffered
input first, then use the fd readiness syscall (POSIX) or console input
records (Windows raw mode)."
  (or (not (null *pending-input-chars*))
      #+(and sbcl win32)
      (when (windows-console-ready-p timeout)
        t)
      (listen *standard-input*)
      #+(and sbcl (not win32))
      (handler-case
          (let ((fd (sb-sys:fd-stream-fd *standard-input*)))
            (not (null (sb-sys:wait-until-fd-usable fd :input timeout))))
        (error () nil))
      #-sbcl
      nil))

(defun ui-char-available-p ()
  (stdin-ready-p 0))

(defun windows-console-raw-active-p ()
  #+(and sbcl win32) (windows-console-active-p)
  #-(and sbcl win32) nil)

(defun read-stdin-char (seconds)
  "Read one character from standard input, using the Windows raw console
queue when active. SECONDS is the readiness wait timeout."
  (or (dequeue-input-char)
      (when (stdin-ready-p (or seconds 0))
        (or (dequeue-input-char)
            (unless (windows-console-raw-active-p)
              (read-char *standard-input* nil nil))))))

(defun ui-read-raw-char (ui seconds)
  (declare (ignore ui))
  (read-stdin-char seconds))

(defun ui-parse-sgr-mouse (sequence)
  (when (and (>= (length sequence) 4)
             (char= (char sequence 0) #\<)
             (member (char sequence (1- (length sequence))) '(#\M #\m)))
    (let* ((press-p (char= (char sequence (1- (length sequence))) #\M))
           (body (subseq sequence 1 (1- (length sequence))))
           (parts (split-string body #\;)))
      (when (>= (length parts) 3)
        (let ((code (ignore-errors (parse-integer (first parts))))
              (x (ignore-errors (parse-integer (second parts))))
              (y (ignore-errors (parse-integer (third parts)))))
          (when (and code x y)
            (let ((button (logand code 3))
                  (motion (not (zerop (logand code 32))))
                  (wheel (not (zerop (logand code 64)))))
              (cond
                ((and wheel (zerop (logand code 1))) :wheel-up)
                (wheel :wheel-down)
                ((not press-p) (list :mouse-up x y button))
                (motion (list :mouse-drag x y))
                ((= button 0) (list :mouse-down x y))
                ((= button 2) (list :right-click x y))
                (t :unknown)))))))))

(defun ui-read-bracketed-paste (ui)
  (let ((characters '()))
    (loop
      (let ((character (ui-read-raw-char ui 0.1)))
        (cond
          ((null character)
           (return (coerce (nreverse characters) 'string)))
          ((char= character #\Escape)
           (let ((tail (loop repeat 5
                             collect (ui-read-raw-char ui 0.05))))
             (if (and (every #'characterp tail)
                      (string= (coerce tail 'string) "[201~"))
                 (return (coerce (nreverse characters) 'string))
                 (progn
                   (push #\Escape characters)
                   (dolist (item tail)
                     (when (characterp item)
                       (push item characters)))))))
          (t
           (push character characters)))))))

(defun ui-read-escape-event (ui)
  (let ((next (or (dequeue-input-char)
                  (ui-read-raw-char ui 0.01))))
    (cond
      ((null next) :escape)
      ((char= next #\[)
       (let ((sequence
               (let ((characters '()))
                 (loop for character = (ui-read-raw-char ui 0.05)
                       while character
                       do (push character characters)
                          when (or (<= #x40 (char-code character) #x7E))
                            return (coerce (nreverse characters) 'string)))))
         (cond
           ((or (string= sequence "A") (string= sequence "OA")) :up)
           ((or (string= sequence "B") (string= sequence "OB")) :down)
           ((or (string= sequence "C") (string= sequence "OC")) :right)
           ((or (string= sequence "D") (string= sequence "OD")) :left)
           ((string= sequence "H") :home)
           ((string= sequence "F") :end)
           ((string= sequence "Z") :shift-tab)
           ((string= sequence "5~") :page-up)
           ((string= sequence "6~") :page-down)
           ((string= sequence "15~") :f5)
           ((string= sequence "1;5A") :ctrl-up)
           ((string= sequence "1;5B") :ctrl-down)
           ((string= sequence "200~")
            (list :paste (ui-read-bracketed-paste ui)))
           ((string-prefix-p "<" sequence)
            (ui-parse-sgr-mouse sequence))
           ((string= sequence "M")
            ;; X10 mouse report: ESC [ M Cb Cx Cy.
            (let ((button (ui-read-raw-char ui 0.05))
                  (x (ui-read-raw-char ui 0.05))
                  (y (ui-read-raw-char ui 0.05)))
              (if (and button x y)
                  (let* ((code (logand (- (char-code button) 32) 255))
                         (column (- (char-code x) 32))
                         (row (- (char-code y) 32))
                         (button-code (logand code 3))
                         (motion (not (zerop (logand code 32))))
                         (wheel (not (zerop (logand code 64)))))
                    (cond
                      ((and wheel (zerop (logand code 1))) :wheel-up)
                      (wheel :wheel-down)
                      ((= button-code 3) (list :mouse-up column row 0))
                      (motion (list :mouse-drag column row))
                      ((= button-code 0) (list :mouse-down column row))
                      ((= button-code 2) (list :right-click column row))
                      (t :unknown)))
                  :unknown)))
           (t :unknown))))
      ((char= next #\O)
       (let ((character (ui-read-raw-char ui 0.05)))
         (cond
           ((and character (char= character #\A)) :up)
           ((and character (char= character #\B)) :down)
           ((and character (char= character #\C)) :right)
           ((and character (char= character #\D)) :left)
           (t :unknown))))
      (t (queue-input-char next) :escape))))

(defvar *ui-idle-hook* nil
  "Optional callback invoked while waiting for terminal input (main thread).")

(defun ui-key-event-from-character (ui character)
  (cond
    ((eq character :eof) :eof)
    ((null character) :unknown)
    ((char= character #\Escape) (ui-read-escape-event ui))
    ((or (char= character #\Return) (char= character #\Newline)) :enter)
    ((char= character #\Tab) :tab)
    ((member (char-code character) '(8 127)) :backspace)
    ((< (char-code character) 32)
     (case (char-code character)
       (1 :ctrl-a)
       (3 :ctrl-c)
       (4 :ctrl-d)
       (5 :ctrl-e)
       (12 :ctrl-l)
       (14 :ctrl-n)
       (16 :ctrl-p)
       (21 :ctrl-u)
       (22 :ctrl-v)
       (23 :ctrl-w)
       (otherwise :unknown)))
    (t character)))

(defun ui-read-key-event (ui)
  (or (pop (ui-pending-events ui))
      (loop
        (let ((character (or (dequeue-input-char)
                             (unless (windows-console-raw-active-p)
                               (when (stdin-ready-p 0.05)
                                 (read-char *standard-input* nil :eof)))
                             (when (windows-console-raw-active-p)
                               (when (stdin-ready-p 0.05)
                                 (dequeue-input-char))))))
          (cond
            ((null character)
             (when (ui-sync-terminal-size ui)
               (ui-render ui))
             (when *ui-idle-hook*
               (funcall *ui-idle-hook*)))
            (t
             (return (ui-key-event-from-character ui character))))))))

(defun ui-read-available-key-event (ui)
  "Return the next immediately available key event, or NIL without waiting."
  (let ((character (or (dequeue-input-char)
                       (when (stdin-ready-p 0)
                         (if (windows-console-raw-active-p)
                             (dequeue-input-char)
                             (read-char *standard-input* nil nil))))))
    (when character
      (ui-key-event-from-character ui character))))

(defun ui-coalesce-wheel-events (ui initial-event)
  "Consume adjacent ready wheel events and return their signed wheel count."
  (let ((delta (if (eq initial-event :wheel-up) 1 -1)))
    (loop
      (let ((event (ui-read-available-key-event ui)))
        (unless event
          (return delta))
        (cond
          ((eq event :wheel-up)
           (incf delta))
          ((eq event :wheel-down)
           (decf delta))
          (t
           (push event (ui-pending-events ui))
           (return delta)))))))

;;;; Modal popups and settings window

(defun ui-modal-close (ui)
  (setf (ui-modal ui) nil)
  (ui-render ui))

(defun visible-pad (text width)
  (let* ((visible (length (strip-ansi text)))
         (clamped (if (> visible width)
                      (truncate-string (strip-ansi text) width)
                      text))
         (visible (length (strip-ansi clamped))))
    (concat clamped (make-string (max 0 (- width visible))
                                 :initial-element #\Space))))

(defun ui-box-modal (ui title content-lines width)
  (let* ((style (ui-box-style ui))
         (top-left (getf style :top-left))
         (top-right (getf style :top-right))
         (bottom-left (getf style :bottom-left))
         (bottom-right (getf style :bottom-right))
         (horizontal (getf style :horizontal))
         (vertical (getf style :vertical))
         (inner (max 20 (- (min width (- width 2)) 4)))
         (title-text (format nil " ~A " title))
         (all-lines (list title-text))
         (wrapped '()))
    (dolist (line content-lines)
      (if (string-empty-p line)
          (push "" wrapped)
          (dolist (piece (wrap-ansi-line line inner))
            (push piece wrapped))))
    (setf wrapped (nreverse wrapped))
    (let* ((visible-width
             (max (length title-text)
                  (or (apply #'max 0 (mapcar (lambda (l) (length (strip-ansi l)))
                                              wrapped))
                      0)))
           (box-width (min width (+ visible-width 4)))
           (inner (max 1 (- box-width 4)))
           (label (truncate-string title-text (max 1 (- box-width 3))))
           (fill (max 0 (- box-width 3 (length label))))
           (top (concat (paint-role ui :border (concat top-left horizontal))
                        (paint-role ui :accent label)
                        (paint-role ui :border
                                    (make-string fill
                                                 :initial-element
                                                 (char horizontal 0)))
                        (paint-role ui :border top-right))))
      (cons
       top
       (append
        (mapcar (lambda (line)
                  (concat (paint-role ui :border (concat vertical " "))
                          (paint-role ui :muted
                                      (visible-pad line inner))
                          (paint-role ui :border (concat " " vertical))))
                wrapped)
        (list (paint-role ui :border
                          (concat bottom-left
                                  (make-string (max 0 (- box-width 2))
                                               :initial-element
                                               (char horizontal 0))
                                  bottom-right))))))))

(defun ui-modal-render-lines (ui modal width screen-height)
  (let* ((kind (ui-modal-kind modal))
         (content '()))
    (cond
      ((eq kind :confirm)
       (dolist (line (split-lines (strip-ansi (or (ui-modal-message modal) ""))))
         (push line content))
       (push "" content)
       (let ((options (ui-modal-items modal)))
         (loop for option in options
               for index from 0
               do (push (if (= index (ui-modal-selected modal))
                            (paint-role ui :accent
                                        (format nil "▸ [ ~A ]" option))
                            (paint-role ui :muted
                                        (format nil "  [ ~A ]" option)))
                        content)))
       (push "" content)
       (push (paint-role ui :muted
                         (if (ui-modal-allow-always modal)
                             "↑/↓ select · Enter confirm · y allow · a always allow · n deny · Esc cancel"
                             "↑/↓ select · Enter confirm · y allow · n deny · Esc cancel"))
             content))
      ((eq kind :choose)
       (when (and (ui-modal-message modal)
                  (not (string-empty-p (ui-modal-message modal))))
         (dolist (line (split-lines (strip-ansi (ui-modal-message modal))))
           (push line content))
         (push "" content))
       (loop for option in (ui-modal-items modal)
             for index from 0
             do (let ((text (format nil "  ~D. ~A" (1+ index) option)))
                  (push (if (= index (ui-modal-selected modal))
                            (paint-role ui :accent (concat "▸ " text))
                            (paint-role ui :muted text))
                        content)))
       (when (ui-modal-digit-buffer modal)
         (push "" content)
         (push (paint-role ui :accent
                           (format nil "Selected index: ~A"
                                   (ui-modal-digit-buffer modal)))
               content))
       (push "" content)
       (push (paint-role ui :muted
                         "↑/↓ or PgUp/PgDn · number · Enter select · Esc cancel")
             content))
      ((eq kind :prompt)
       (dolist (line (split-lines (strip-ansi (or (ui-modal-message modal) ""))))
         (push line content))
       (push "" content)
       (let ((text (ui-modal-edit-text modal)))
         (push (paint-role ui :accent
                           (format nil "▸ ~A_"
                                   (if (ui-modal-secret modal)
                                       (make-string (length text)
                                                    :initial-element #\*)
                                       text)))
               content))
       (push "" content)
       (push (paint-role ui :muted
                         "Type value · Enter confirm · Esc cancel")
             content))
      ((eq kind :ask)
       (dolist (line (split-lines (strip-ansi (or (ui-modal-message modal) ""))))
         (push line content))
       (push "" content)
       (if (ui-modal-editing-key modal)
           (let ((text (or (ui-modal-edit-text modal) "")))
             (push (paint-role ui :accent
                               (format nil "▸ ~A_"
                                       (if (ui-modal-secret modal)
                                           (make-string (length text)
                                                        :initial-element #\*)
                                           text)))
                   content)
             (push "" content)
             (push (paint-role ui :muted
                               "Type answer · Enter confirm · Esc back")
                   content))
           (let ((items (ui-modal-items modal))
                 (selected (or (ui-modal-selected modal) 0)))
             (loop for option in items
                   for index from 0
                   do (push (if (= index selected)
                                (paint-role ui :accent
                                            (format nil "▸ ~D. ~A"
                                                    (1+ index) option))
                                (paint-role ui :muted
                                            (format nil "  ~D. ~A"
                                                    (1+ index) option)))
                            content))
             (push "" content)
             (push (paint-role ui :muted
                               "↑/↓ or j/k select · Enter confirm · Esc cancel")
                   content))))
      ((eq kind :skills)
       (let* ((skills (ui-modal-items modal))
              (count (length skills))
              (selected (ui-modal-selected modal))
              (managed-dir (getf (ui-modal-specs modal) :managed-dir))
              (max-rows 10)
              (start (max 0 (- selected (1- max-rows)))))
         (setf (ui-modal-scroll modal) start)
         (when (and (ui-modal-message modal)
                    (not (string-empty-p (ui-modal-message modal))))
           (push (paint-role ui :accent (ui-modal-message modal)) content)
           (push "" content))
         (when (zerop count)
           (push (paint-role ui :muted "  No skills found.") content))
         (when (plusp start)
           (push (paint-role ui :muted "  ↑ more skills") content))
         (loop for index from start below (min count (+ start max-rows))
               for skill = (nth index skills)
               for name = (skill-name skill)
               for source = (cond
                              ((null (skill-path skill)) "built-in")
                              ((managed-skill-p skill managed-dir) "managed")
                              (t "external"))
               for line = (format nil "  ~A ~A [~A]"
                                  (if (= index selected) "▸" " ")
                                  name source)
               do (push (if (= index selected)
                            (paint-role ui :accent line)
                            line)
                        content))
         (when (< (+ start max-rows) count)
           (push (paint-role ui :muted "  ↓ more skills") content))
         (let ((selected-skill (nth selected skills)))
           (when selected-skill
             (push "" content)
             (push (paint-role
                    ui :muted
                    (truncate-string
                     (concat "  " (skill-description selected-skill))
                     (max 20 (- width 6))))
                   content)))
         (when (ui-modal-error-message modal)
           (push "" content)
           (push (paint-role ui :error (ui-modal-error-message modal)) content))
         (push "" content)
         (push (paint-role ui :muted
                           "↑/↓ navigate · Enter load · l load path · d delete · r reload · Esc close")
               content)))
      ((eq kind :settings)
       (let* ((specs (ui-modal-specs modal))
              (count (length specs))
              (selected (or (ui-modal-selected modal) 0))
              (max-rows 10)
              (start (max 0 (- selected (1- max-rows)))))
         (setf (ui-modal-scroll modal) start)
         (when (plusp start)
           (push (paint-role ui :muted "  ↑ more settings") content))
         (loop for index from start below (min count (+ start max-rows))
               for spec = (nth index specs)
               for label = (or (getf spec :label) (getf spec :key))
               for value = (funcall (getf spec :getter))
               for line = (format nil "  ~A ~22A ~A"
                                  (if (= index selected) "▸" " ")
                                  label value)
               do (push (if (= index selected)
                            (paint-role ui :accent line)
                            line)
                        content))
         (when (< (+ start max-rows) count)
           (push (paint-role ui :muted "  ↓ more settings") content))
         (push "" content)
         (let ((selected-spec (nth selected specs)))
           (when selected-spec
             (push (paint-role ui :muted
                               (format nil "~A" (or (getf selected-spec :description) "")))
                   content)
             (when (and (eq (getf selected-spec :kind) :choice)
                        (getf selected-spec :options))
               (push (paint-role
                      ui :muted
                      (format nil "Options: ~{~A~^ | ~}"
                              (getf selected-spec :options)))
                     content))
             (when (ui-modal-editing-key modal)
               (push (paint-role ui :accent
                                 (format nil "Editing: ~A_" (ui-modal-edit-text modal)))
                     content))))
         (when (ui-modal-error-message modal)
           (push (paint-role ui :error (ui-modal-error-message modal)) content))
         (push "" content)
         (push (paint-role ui :muted
                           "↑/↓ or PgUp/PgDn navigate · ←/→ or Enter change · Esc close")
               content))))
    (let* ((max-content (max 1 (- screen-height 4)))
           (content (if (> (length content) max-content)
                        (subseq content 0 max-content)
                        content))
           (box (ui-box-modal ui (ui-modal-title modal) (nreverse content) width)))
      box)))

(defun ui-dim-ansi-line (ui line)
  (if (ui-color ui)
      (let ((dim (format nil "~C[2m" #\Escape))
            (reset (format nil "~C[0m" #\Escape)))
        (concat dim
                (string-replace-all line reset (concat reset dim))
                reset))
      line))

(defun ui-panel-ansi-line (ui line width)
  (let ((background (ui-theme-style ui :background)))
    (if (and (ui-color ui)
             background
             (not (string-empty-p background)))
        (let ((sequence (format nil "~C[~Am" #\Escape background))
              (reset (format nil "~C[0m" #\Escape))
              (padded (visible-pad line width)))
          (concat sequence
                  (string-replace-all padded reset (concat reset sequence))
                  reset))
        line)))

(defun ui-overlay-lines (ui rows modal-lines width modal)
  (when modal-lines
    (let* ((row-count (length rows))
           (modal-height (length modal-lines))
           (dock (and modal (ui-modal-dock modal)))
           (settings-panel-p (and modal
                                  (eq (ui-modal-kind modal) :settings)))
           (start (if (eq dock :bottom)
                      (max 0 (- row-count modal-height))
                      (max 0 (floor (- row-count modal-height) 2))))
           (max-width
             (or (apply #'max 0 (mapcar (lambda (line)
                                         (length (strip-ansi line)))
                                       modal-lines))
                 10))
           (indent (max 0 (floor (- width max-width) 2)))
           (display-lines
             (if settings-panel-p
                 (mapcar (lambda (line)
                           (ui-panel-ansi-line ui line max-width))
                         modal-lines)
                 modal-lines))
           (dimmed-rows
             (if settings-panel-p
                 (mapcar (lambda (row) (ui-dim-ansi-line ui row)) rows)
                 rows))
           (rows-vector (coerce dimmed-rows 'vector)))
      (loop for line in display-lines
            for index from start
            while (< index row-count)
            do (setf (aref rows-vector index)
                     (concat (make-string (min indent width)
                                          :initial-element #\Space)
                             line)))
      (coerce rows-vector 'list))))

(defun ui-run-confirm-modal (ui prompt-text &key (title "Permissions Required")
                                             (dock nil)
                                             (return-always nil))
  (let ((previous-paused *watcher-paused*)
        (modal (make-ui-modal
                :kind :confirm
                :title title
                :message prompt-text
                :items '("Allow" "Deny")
                :selected 1
                :dock dock
                :allow-always return-always
                :help "↑/↓ · Enter · y/n · a · Esc")))
    (setf *watcher-paused* t
          (ui-modal ui) modal)
    (unwind-protect
         (progn
           (ui-render ui)
           (loop
             (let ((event (ui-read-key-event ui)))
               (cond
                 ((or (eq event :escape))
                  (return nil))
                 ((or (eq event :up) (eq event :wheel-up))
                  (setf (ui-modal-selected modal)
                        (mod (1- (ui-modal-selected modal)) 2)))
                 ((or (eq event :down) (eq event :wheel-down))
                  (setf (ui-modal-selected modal)
                        (mod (1+ (ui-modal-selected modal)) 2)))
                 ((eq event :enter)
                  (return (zerop (ui-modal-selected modal))))
                 ((and (characterp event)
                       (char= (char-downcase event) #\y))
                  (return t))
                 ((and (characterp event)
                       (char= (char-downcase event) #\n))
                  (return nil))
                 ((and return-always
                       (characterp event)
                       (char= (char-downcase event) #\a))
                  (return :always-allow))
                 (t nil))
               (ui-render ui))))
      (setf *watcher-paused* previous-paused)
      (ui-modal-close ui))))

(defun ui-choose-list (ui title message options &key (initial 0) (dock nil))
  "Fullscreen popup list chooser. Returns a zero-based index or NIL."
  (when (and options (ui-fullscreen-p ui) (ui-raw-mode-p ui))
    (let* ((previous-paused *watcher-paused*)
           (modal (make-ui-modal
                   :kind :choose
                   :title title
                   :message message
                   :items options
                   :selected (min (max 0 (or initial 0)) (1- (length options)))
                   :digit-buffer nil
                   :dock dock
                   :help "↑/↓ · number · Enter · Esc")))
      (setf *watcher-paused* t
            (ui-modal ui) modal)
      (unwind-protect
           (progn
             (ui-render ui)
             (loop
               (let ((event (ui-read-key-event ui)))
                 (cond
                   ((eq event :escape)
                    (return nil))
                   ((eq event :enter)
                    (let ((buffer (ui-modal-digit-buffer modal)))
                      (if (and buffer (plusp (length buffer)))
                          (let ((index (1- (or (ignore-errors
                                                (parse-integer buffer))
                                               0))))
                            (when (<= 0 index (1- (length options)))
                              (return index)))
                          (return (ui-modal-selected modal)))))
                   ((or (eq event :up) (eq event :wheel-up))
                    (setf (ui-modal-selected modal)
                          (mod (1- (ui-modal-selected modal)) (length options))
                          (ui-modal-digit-buffer modal) nil))
                   ((or (eq event :down) (eq event :wheel-down))
                    (setf (ui-modal-selected modal)
                          (mod (1+ (ui-modal-selected modal)) (length options))
                          (ui-modal-digit-buffer modal) nil))
                   ((eq event :page-up)
                    (setf (ui-modal-selected modal)
                          (mod (- (ui-modal-selected modal) *option-page-size*)
                               (length options))
                          (ui-modal-digit-buffer modal) nil))
                   ((eq event :page-down)
                    (setf (ui-modal-selected modal)
                          (mod (+ (ui-modal-selected modal) *option-page-size*)
                               (length options))
                          (ui-modal-digit-buffer modal) nil))
                   ((eq event :home)
                    (setf (ui-modal-selected modal) 0
                          (ui-modal-digit-buffer modal) nil))
                   ((eq event :end)
                    (setf (ui-modal-selected modal) (1- (length options))
                          (ui-modal-digit-buffer modal) nil))
                   ((eq event :backspace)
                    (let ((buffer (or (ui-modal-digit-buffer modal) "")))
                      (setf (ui-modal-digit-buffer modal)
                            (if (plusp (length buffer))
                                (subseq buffer 0 (1- (length buffer)))
                                nil))))
                   ((and (characterp event) (digit-char-p event))
                    (let ((buffer (concat (or (ui-modal-digit-buffer modal) "")
                                          (string event))))
                      (setf (ui-modal-digit-buffer modal) buffer)
                      (let ((index (1- (or (ignore-errors (parse-integer buffer)) 0))))
                        (when (<= 0 index (1- (length options)))
                          (setf (ui-modal-selected modal) index)))))
                   (t nil))
                 (ui-render ui))))
        (setf *watcher-paused* previous-paused)
        (ui-modal-close ui)))))

(defun ui-run-skills-modal (ui skills &key managed-dir reload-fn delete-fn install-fn)
  "Interactive skill manager. RELOAD-FN returns the updated skill list;
DELETE-FN removes a managed skill; INSTALL-FN loads a skill from a path."
  (when (and (ui-fullscreen-p ui) (ui-raw-mode-p ui))
    (let* ((previous-paused *watcher-paused*)
           (modal (make-ui-modal
                   :kind :skills
                   :title "Skills"
                   :items (copy-list skills)
                   :selected 0
                   :scroll 0
                   :specs (list :managed-dir managed-dir)
                   :help "↑/↓ navigate · Enter load · d delete · a add path · r reload · Esc close")))
      (setf *watcher-paused* t
            (ui-modal ui) modal)
      (labels ((state-skills () (ui-modal-items modal))
               (selected-skill ()
                 (nth (ui-modal-selected modal) (state-skills)))
               (refresh-skills (&optional message)
                 (when reload-fn
                   (let ((updated (funcall reload-fn)))
                     (setf (ui-modal-items modal) (copy-list updated)
                           (ui-modal-selected modal)
                           (min (ui-modal-selected modal)
                                (max 0 (1- (length updated)))))))
                 (when message
                   (setf (ui-modal-message modal) message
                         (ui-modal-error-message modal) nil))
                 (ui-render ui))
               (report-error (condition)
                 (setf (ui-modal-error-message modal)
                       (if (typep condition 'common-harness-error)
                           (common-harness-error-message condition)
                           (format nil "~A" condition))
                       (ui-modal-message modal) nil)
                 (ui-render ui))
               (perform-action (function &optional success-prefix)
                 (let ((skill (selected-skill)))
                   (unless skill
                     (return-from perform-action nil))
                   (handler-case
                       (progn
                         (funcall function skill)
                         (refresh-skills
                          (format nil "~A ~A."
                                  (or success-prefix "Loaded")
                                  (skill-name skill))))
                     (common-harness-error (condition)
                       (report-error condition))
                     (error (condition)
                       (report-error condition)))))
               (add-skill-from-path ()
                 (let ((path (ui-prompt-text ui "Load skill"
                                             "Path to skill directory or SKILL.md"
                                             :initial "")))
                   (setf (ui-modal ui) modal)
                   (when (and path (not (string-empty-p (trim-string path))))
                     (handler-case
                         (let ((result (funcall install-fn (trim-string path))))
                           (refresh-skills
                            (format nil "Loaded skill ~A."
                                    (if (listp result)
                                        (skill-name (first result))
                                        (skill-name result)))))
                       (common-harness-error (condition)
                         (report-error condition))
                       (error (condition)
                         (report-error condition)))))))
        (unwind-protect
             (progn
               (ui-render ui)
               (loop
                 (let ((event (ui-read-key-event ui)))
                   (cond
                     ((or (eq event :escape)
                          (and (characterp event)
                               (char= (char-downcase event) #\q)))
                      (return))
                     ((or (eq event :up) (eq event :wheel-up)
                          (and (characterp event)
                               (char= (char-downcase event) #\k)))
                      (setf (ui-modal-selected modal)
                            (max 0 (1- (ui-modal-selected modal)))))
                     ((or (eq event :down) (eq event :wheel-down)
                          (and (characterp event)
                               (char= (char-downcase event) #\j)))
                      (setf (ui-modal-selected modal)
                            (min (max 0 (1- (length (state-skills))))
                                 (1+ (ui-modal-selected modal)))))
                     ((eq event :page-up)
                      (setf (ui-modal-selected modal)
                            (max 0 (- (ui-modal-selected modal)
                                      *option-page-size*))))
                     ((eq event :page-down)
                      (setf (ui-modal-selected modal)
                            (min (max 0 (1- (length (state-skills))))
                                 (+ (ui-modal-selected modal)
                                    *option-page-size*))))
                     ((eq event :home)
                      (setf (ui-modal-selected modal) 0))
                     ((eq event :end)
                      (setf (ui-modal-selected modal)
                            (max 0 (1- (length (state-skills))))))
                     ((eq event :enter)
                      (let ((skill (selected-skill)))
                        (if skill
                            (refresh-skills
                             (format nil "Loaded skill ~A." (skill-name skill)))
                            (refresh-skills "No skills to load."))))
                     ((and (characterp event)
                           (char= (char-downcase event) #\r))
                      (refresh-skills nil)
                      (setf (ui-modal-message modal)
                            (format nil "Reloaded ~D skills."
                                    (length (state-skills))))
                      (ui-render ui))
                     ((and (characterp event)
                           (member (char-downcase event) '(#\a #\l)))
                      (add-skill-from-path))
                     ((and (characterp event)
                           (char= (char-downcase event) #\d))
                      (if delete-fn
                          (perform-action delete-fn "Deleted")
                          (report-error "Skill deletion is unavailable.")))
                     (t nil))
                   (ui-render ui))))
          (setf *watcher-paused* previous-paused)
          (ui-modal-close ui))))))

(defun ui-run-settings-modal (ui specs &key on-change)
  "Interactive settings popup. SPECS is a list of plists with :key :label :kind
:options :description :getter :setter. Returns T when any value changed."
  (when (and specs (ui-fullscreen-p ui) (ui-raw-mode-p ui))
    (let* ((previous-paused *watcher-paused*)
           (modal (make-ui-modal
                   :kind :settings
                   :title "Settings"
                   :specs specs
                   :selected 0
                   :scroll 0
                   :help "↑/↓ or PgUp/PgDn navigate · ←/→ or Enter change · Esc close"))
           (changed nil))
      (setf *watcher-paused* t
            (ui-modal ui) modal)
      (labels ((selected-spec ()
                 (nth (ui-modal-selected modal) specs))
               (apply-setting (spec value)
                 (handler-case
                     (progn
                       (funcall (getf spec :setter) value)
                       (setf (ui-modal-error-message modal) nil
                             changed t)
                       (when on-change
                         (funcall on-change (getf spec :key))))
                   (common-harness-error (condition)
                     (setf (ui-modal-error-message modal)
                           (common-harness-error-message condition)))))
               (cycle-choice (spec direction)
                 (let* ((options (getf spec :options))
                        (current (funcall (getf spec :getter)))
                        (index (or (position current options :test #'string-equal) 0))
                        (new-value (nth (mod (+ index direction) (length options))
                                        options)))
                   (apply-setting spec new-value)))
               (toggle-boolean (spec)
                 (let ((current (funcall (getf spec :getter))))
                   (apply-setting spec
                                  (if (string-equal current "on") "off" "on")))))
        (unwind-protect
             (progn
               (ui-render ui)
               (loop
                 (let ((event (ui-read-key-event ui)))
                   (cond
                     ((ui-modal-editing-key modal)
                      (cond
                        ((ui-modal-clipboard-event ui modal event))
                        ((eq event :enter)
                         (let ((spec (selected-spec)))
                           (apply-setting spec (ui-modal-edit-text modal))
                           (setf (ui-modal-editing-key modal) nil
                                 (ui-modal-edit-text modal) "")))
                        ((eq event :escape)
                         (setf (ui-modal-editing-key modal) nil
                               (ui-modal-edit-text modal) ""))
                        ((eq event :backspace)
                         (let ((text (ui-modal-edit-text modal)))
                           (when (plusp (length text))
                             (setf (ui-modal-edit-text modal)
                                   (subseq text 0 (1- (length text)))))))
                        ((and (characterp event)
                              (>= (char-code event) 32))
                         (setf (ui-modal-edit-text modal)
                               (concat (ui-modal-edit-text modal)
                                       (string event))))))
                     ((or (eq event :escape)
                          (and (characterp event)
                               (char= (char-downcase event) #\q)))
                      (return))
                     ((or (eq event :up) (eq event :wheel-up)
                          (and (characterp event)
                               (char= (char-downcase event) #\k)))
                      (setf (ui-modal-selected modal)
                            (max 0 (1- (ui-modal-selected modal)))))
                     ((or (eq event :down) (eq event :wheel-down)
                          (and (characterp event)
                               (char= (char-downcase event) #\j)))
                      (setf (ui-modal-selected modal)
                            (min (1- (length specs))
                                 (1+ (ui-modal-selected modal)))))
                     ((eq event :page-up)
                      (setf (ui-modal-selected modal)
                            (max 0 (- (ui-modal-selected modal)
                                      *option-page-size*))))
                     ((eq event :page-down)
                      (setf (ui-modal-selected modal)
                            (min (1- (length specs))
                                 (+ (ui-modal-selected modal)
                                    *option-page-size*))))
                     ((eq event :home)
                      (setf (ui-modal-selected modal) 0))
                     ((eq event :end)
                      (setf (ui-modal-selected modal) (1- (length specs))))
                     ((eq event :enter)
                      (let* ((spec (selected-spec))
                             (kind (getf spec :kind)))
                        (cond
                          ((eq kind :boolean) (toggle-boolean spec))
                          ((eq kind :choice) (cycle-choice spec 1))
                          ((eq kind :action)
                           (let ((action (getf spec :action)))
                             (when action
                               (funcall action)
                               (setf (ui-modal ui) modal))))
                          ((member kind '(:integer :string) :test #'eq)
                           (setf (ui-modal-editing-key modal) (getf spec :key)
                                 (ui-modal-edit-text modal)
                                 (funcall (getf spec :getter)))))))
                     ((or (eq event :right)
                          (and (characterp event) (char= event #\Space)))
                      (let ((spec (selected-spec)))
                        (cond
                          ((eq (getf spec :kind) :boolean) (toggle-boolean spec))
                          ((eq (getf spec :kind) :choice) (cycle-choice spec 1))
                          ((eq (getf spec :kind) :action)
                           (let ((action (getf spec :action)))
                             (when action
                               (funcall action)
                               (setf (ui-modal ui) modal)))))))
                     ((eq event :left)
                      (let ((spec (selected-spec)))
                        (cond
                          ((eq (getf spec :kind) :boolean) (toggle-boolean spec))
                          ((eq (getf spec :kind) :choice) (cycle-choice spec -1))
                          ((eq (getf spec :kind) :action)
                           (let ((action (getf spec :action)))
                             (when action
                               (funcall action)
                               (setf (ui-modal ui) modal)))))))
                     (t nil))
                   (ui-render ui))))
          (setf *watcher-paused* previous-paused)
          (ui-modal-close ui))
        changed))))

(defun ui-confirm (ui prompt-text &key (title "Permissions Required")
                                      (dock nil)
                                      (return-always nil))
  (if (and (ui-fullscreen-p ui) (ui-raw-mode-p ui))
      (ui-run-confirm-modal ui prompt-text
                            :title title
                            :dock dock
                            :return-always return-always)
      (let ((line (ui-read-line
                   ui
                   :prompt (format nil "~A [~A] "
                                   (strip-ansi prompt-text)
                                   (if return-always "y/n/a" "y/N")))))
        (cond
          ((not (stringp line)) nil)
          ((member (string-downcase (trim-string line)) '("y" "yes")
                   :test #'string=)
           t)
          ((and return-always
                (member (string-downcase (trim-string line)) '("a" "always")
                        :test #'string=))
           :always-allow)
          (t nil)))))

(defun ui-prompt-text (ui title message &key (initial "") (dock nil) (secret nil))
  "Ask for a single line of text. In fullscreen mode use a centered dialog.
Returns the entered string, or NIL when the user cancels."
  (if (and (ui-fullscreen-p ui) (ui-raw-mode-p ui))
      (let ((previous-paused *watcher-paused*)
            (modal (make-ui-modal
                    :kind :prompt
                    :title title
                    :message message
                    :edit-text (or initial "")
                    :dock dock
                    :secret secret
                    :help "Type value · Enter confirm · Esc cancel")))
        (setf *watcher-paused* t
              (ui-modal ui) modal)
        (unwind-protect
             (progn
               (ui-render ui)
               (loop
                 (let ((event (ui-read-key-event ui)))
                   (cond
                     ((ui-modal-clipboard-event ui modal event))
                     ((eq event :escape)
                      (return nil))
                     ((eq event :enter)
                      (return (ui-modal-edit-text modal)))
                     ((eq event :backspace)
                      (let ((text (ui-modal-edit-text modal)))
                        (when (plusp (length text))
                          (setf (ui-modal-edit-text modal)
                                (subseq text 0 (1- (length text)))))))
                     ((eq event :ctrl-u)
                      (setf (ui-modal-edit-text modal) ""))
                     ((eq event :ctrl-w)
                      (let* ((text (ui-modal-edit-text modal))
                             (end (length text)))
                        (loop while (and (plusp end)
                                         (char= (char text (1- end)) #\Space))
                              do (decf end))
                        (loop while (and (plusp end)
                                         (not (char= (char text (1- end)) #\Space)))
                              do (decf end))
                        (setf (ui-modal-edit-text modal) (subseq text 0 end))))
                     ((and (characterp event)
                           (>= (char-code event) 32)
                           (/= (char-code event) 127))
                      (setf (ui-modal-edit-text modal)
                            (concat (ui-modal-edit-text modal)
                                    (string event)))))
                   (ui-render ui))))
          (setf *watcher-paused* previous-paused)
          (ui-modal-close ui)))
      (let ((line (ui-read-line ui :prompt (format nil "~A: " message))))
        (if (eq line :eof)
            nil
            line))))

(defun ui-ask-user (ui question &key options allow-custom secret)
  "Ask QUESTION in a bottom-docked popup. OPTIONS are selectable with Up/Down
and Enter; when ALLOW-CUSTOM is true the user can choose to write a custom
answer, shown masked when SECRET is true. Returns the answer string or NIL."
  (when (and (ui-fullscreen-p ui) (ui-raw-mode-p ui))
    (let* ((previous-paused *watcher-paused*)
           (cleaned-options
             (remove-if (lambda (option)
                          (or (null option) (string-empty-p option)))
                        (copy-list options)))
           (modal (make-ui-modal
                   :kind :ask
                   :title "Input Required"
                   :message question
                   :items cleaned-options
                   :selected 0
                   :dock :bottom
                   :secret secret
                   :allow-custom allow-custom
                   :editing-key (if (null cleaned-options) "answer" nil)
                   :edit-text ""
                   :help "↑/↓ select · Enter confirm · Esc cancel")))
      (setf *watcher-paused* t
            (ui-modal ui) modal)
      (unwind-protect
           (progn
             (ui-render ui)
             (loop
               (let ((event (ui-read-key-event ui)))
                 (cond
                   ((ui-modal-editing-key modal)
                    (cond
                      ((ui-modal-clipboard-event ui modal event))
                      ((eq event :enter)
                       (let ((text (trim-string (ui-modal-edit-text modal))))
                         (when (plusp (length text))
                           (return text))))
                      ((eq event :escape)
                       (if (plusp (length (ui-modal-items modal)))
                           (setf (ui-modal-editing-key modal) nil
                                 (ui-modal-edit-text modal) "")
                           (return nil)))
                      ((eq event :backspace)
                       (let ((text (ui-modal-edit-text modal)))
                         (when (plusp (length text))
                           (setf (ui-modal-edit-text modal)
                                 (subseq text 0 (1- (length text)))))))
                      ((eq event :ctrl-u)
                       (setf (ui-modal-edit-text modal) ""))
                      ((eq event :ctrl-w)
                       (let* ((text (ui-modal-edit-text modal))
                              (end (length text)))
                         (loop while (and (plusp end)
                                          (char= (char text (1- end)) #\Space))
                               do (decf end))
                         (loop while (and (plusp end)
                                          (not (char= (char text (1- end)) #\Space)))
                               do (decf end))
                         (setf (ui-modal-edit-text modal) (subseq text 0 end))))
                      ((and (characterp event)
                            (>= (char-code event) 32)
                            (/= (char-code event) 127))
                       (setf (ui-modal-edit-text modal)
                             (concat (ui-modal-edit-text modal)
                                     (string event))))))
                   (t
                    (let* ((items (ui-modal-items modal))
                           (item-count (length items))
                           (custom-index (and (ui-modal-allow-custom modal)
                                              item-count))
                           (total (+ item-count (if custom-index 1 0)))
                           (selected (ui-modal-selected modal)))
                      (cond
                        ((eq event :escape)
                         (return nil))
                        ((and (plusp total)
                              (or (eq event :up)
                                  (eq event :wheel-up)
                                  (and (characterp event)
                                       (char= (char-downcase event) #\k))))
                         (setf (ui-modal-selected modal)
                               (mod (1- selected) total)))
                        ((and (plusp total)
                              (or (eq event :down)
                                  (eq event :wheel-down)
                                  (and (characterp event)
                                       (char= (char-downcase event) #\j))))
                         (setf (ui-modal-selected modal)
                               (mod (1+ selected) total)))
                        ((and (characterp event) (digit-char-p event))
                         (let ((index (1- (digit-char-p event))))
                           (when (and (plusp total)
                                      (<= 0 index (1- total)))
                             (setf (ui-modal-selected modal) index))))
                        ((eq event :enter)
                         (cond
                           ((< selected item-count)
                            (return (nth selected items)))
                           (custom-index
                            (setf (ui-modal-editing-key modal) "answer"
                                  (ui-modal-edit-text modal) ""))
                           (t nil)))
                        (t nil))))))
               (ui-render ui)))
        (setf *watcher-paused* previous-paused)
        (ui-modal-close ui)))))

;;;; Fullscreen input with completion, history, scrolling, and Ctrl+E

(defun ui-agent-names (ui)
  "Return the ordered agent names for the bottom-left agent strip."
  (let ((settings (ui-settings ui)))
    (when settings
      (ordered-agent-names (settings-agents settings)))))

(defun ui-toggle-session-sidebar (ui)
  "Toggle the left Session column and refresh its cached entries when shown."
  (setf (ui-session-sidebar-visible-p ui)
        (not (ui-session-sidebar-visible-p ui)))
  (when (and (ui-session-sidebar-visible-p ui)
             (functionp (ui-session-refresh-fn ui)))
    (ignore-errors (funcall (ui-session-refresh-fn ui))))
  (ui-render ui)
  (ui-session-sidebar-visible-p ui))

(defun ui-cycle-agent (ui direction)
  "Switch to the next agent in the ordered catalog and notify the runtime."
  (let* ((settings (ui-settings ui))
         (names (ui-agent-names ui))
         (current (and settings
                       (agent-profile-name (settings-agent settings))))
         (count (length names))
         (index (or (position current names :test #'string=) -1)))
    (when (plusp count)
      (let ((next (nth (mod (+ index (or direction 1)) count) names)))
        (when next
          (handler-case
              (let ((agent (select-settings-agent settings next)))
                (when (functionp (ui-agent-change-fn ui))
                  (funcall (ui-agent-change-fn ui) agent))
                agent)
            (common-harness-error () nil)))))))

(defun ui-read-raw-line (ui prompt completion-enabled-p)
  (setf (ui-input ui) ""
        (ui-input-cursor ui) 0
        (ui-input-label ui) prompt
        (ui-input-active-p ui) t
        (ui-completion-enabled-p ui) completion-enabled-p
        (ui-completion-matches ui) nil
        (ui-message-history-index ui) nil
        (ui-message-history-draft ui) nil)
  (ui-reset-completion-cycle ui)
  (ui-update-completions ui)
  (ui-render ui)
  (unwind-protect
       (loop
         (let ((event (ui-read-key-event ui)))
           (when (and (ui-selection-active-p ui)
                      (not (ui-mouse-event-p event))
                      (not (eq event :ctrl-c)))
             (ui-clear-selection ui))
           (cond
             ((ui-mouse-event-p event)
              (ui-handle-mouse-event ui event))
             ((eq event :eof)
              (return :eof))
             ((eq event :enter)
              (let ((line (ui-input ui)))
                (setf (ui-input ui) ""
                      (ui-input-cursor ui) 0
                      (ui-input-label ui) nil
                      (ui-completion-enabled-p ui) nil
                      (ui-completion-matches ui) nil)
                (ui-reset-completion-cycle ui)
                (return line)))
             ((eq event :escape)
              (if (string-empty-p (ui-input ui))
                  (return :interrupt)
                  (progn
                    (setf (ui-input ui) ""
                          (ui-input-cursor ui) 0)
                    (ui-reset-completion-cycle ui))))
             ((eq event :f5)
              (return :retry))
             ((eq event :tab)
              (ui-complete-input ui))
             ((eq event :shift-tab)
              (ui-cycle-agent ui 1))
             ((eq event :up)
              (cond
                ((or (ui-completion-cycle ui)
                     (ui-completion-matches ui))
                 (ui-cycle-completion ui -1))
                ((ui-history-navigate ui -1))
                (t (ui-scroll-conversation ui 3))))
             ((eq event :down)
              (cond
                ((or (ui-completion-cycle ui)
                     (ui-completion-matches ui))
                 (ui-cycle-completion ui 1))
                ((ui-history-navigate ui 1))
                (t (ui-scroll-conversation ui -3))))
             ((eq event :page-up)
              (ui-scroll-conversation ui 10))
             ((eq event :page-down)
              (ui-scroll-conversation ui -10))
             ((member event '(:wheel-up :wheel-down) :test #'eq)
              (let ((steps (ui-coalesce-wheel-events ui event)))
                (ui-scroll-conversation ui (* 3 steps))))
             ((eq event :ctrl-up)
              (ui-scroll-conversation ui 3))
             ((eq event :ctrl-down)
              (ui-scroll-conversation ui -3))
             ((eq event :left)
              (setf (ui-input-cursor ui)
                    (max 0 (1- (ui-input-cursor ui)))))
             ((eq event :right)
              (setf (ui-input-cursor ui)
                    (min (length (ui-input ui))
                         (1+ (ui-input-cursor ui)))))
             ((eq event :home)
              (setf (ui-input-cursor ui) 0))
             ((eq event :end)
              (setf (ui-input-cursor ui) (length (ui-input ui))))
             ((eq event :backspace)
              (ui-delete-char-backward ui))
             ((eq event :ctrl-c)
              (ui-copy-for-ctrl-c ui))
             ((eq event :ctrl-v)
              (let ((text (ui-clipboard-get-text)))
                (when text
                  (ui-insert-string-into-input ui text))))
             ((and (consp event) (eq (first event) :paste))
              (ui-insert-string-into-input ui (second event)))
             ((eq event :ctrl-d)
              (if (string-empty-p (ui-input ui))
                  (return :eof)
                  (ui-delete-char-forward ui)))
             ((eq event :ctrl-a)
              (setf (ui-input-cursor ui) 0))
             ((eq event :ctrl-e)
              (ui-toggle-thinking-expanded ui))
             ((eq event :ctrl-l)
              (ui-render ui))
             ((eq event :ctrl-p)
              (ui-history-navigate ui -1))
             ((eq event :ctrl-n)
              (ui-history-navigate ui 1))
             ((eq event :ctrl-u)
              (setf (ui-input ui) ""
                    (ui-input-cursor ui) 0)
              (ui-reset-completion-cycle ui))
             ((eq event :ctrl-w)
              (ui-delete-word-backward ui))
             ((and (characterp event)
                   (char= event #\Z)
                   (string-empty-p (ui-input ui)))
              (ui-toggle-session-sidebar ui))
             ((and (characterp event)
                   (>= (char-code event) 32)
                   (/= (char-code event) 127))
              (ui-insert-char ui event))))
         (ui-update-completions ui)
         (ui-render ui))
    (setf (ui-input-active-p ui) nil
          (ui-completion-enabled-p ui) nil
          (ui-completion-matches ui) nil
          (ui-input-label ui) nil)
    (ui-render ui)))

(defun ui-read-line (ui &key prompt completion-enabled-p)
  "Read a line of input. In fullscreen raw mode uses the key-event editor;
otherwise uses canonical read-line."
  (cond
    ((and (ui-fullscreen-p ui) (ui-raw-mode-p ui))
     (ui-read-raw-line ui prompt completion-enabled-p))
    ((ui-fullscreen-p ui)
     (setf (ui-input ui) ""
           (ui-input-cursor ui) 0
           (ui-input-label ui) prompt
           (ui-input-active-p ui) t)
     (ui-render ui)
     (unwind-protect
          (let ((line (read-line *standard-input* nil :eof)))
            (setf (ui-input ui) ""
                  (ui-input-cursor ui) 0)
            line)
       (setf (ui-input-active-p ui) nil
             (ui-input-label ui) nil)
       (ui-render ui)))
    (prompt
     (ui-fresh-line ui)
     (ui-write ui "~A" prompt)
     (read-line *standard-input* nil :eof))
    (t
     (ui-prompt ui)
     (read-line *standard-input* nil :eof))))

;;;; Fullscreen renderer

(defun ui-set-busy (ui busy)
  (setf (ui-busy-p ui) (and busy t))
  (when (and (ui-fullscreen-p ui)
             (ui-raw-mode-p ui)
             (settings-terminal-progress (ui-settings ui)))
    (ignore-errors
      (ui-write-raw ui
                    (if busy
                        (format nil "~C]9;4;3~C" #\Escape #\Bell)
                        (format nil "~C]9;4;0~C" #\Escape #\Bell)))))
  (ui-render ui))

(defun ui-render-unlocked (ui)
  (when (and (ui-fullscreen-p ui) (not (ui-rendering-p ui)))
    (ui-sync-terminal-size ui)
    (let ((*print-pretty* nil)
          (resized (ui-resize-clear-p ui)))
      (setf (ui-resize-clear-p ui) nil
            (ui-rendering-p ui) t)
      (unwind-protect
           (let* ((height (max 6 (ui-height ui)))
                  (width (max 20 (ui-width ui)))
                  (session-sidebar-visible
                    (and (ui-session-sidebar-visible-p ui) (>= width 64)))
                  (session-sidebar-width
                    (if session-sidebar-visible
                        (max 18 (min 28 (floor width 4)))
                        0))
                  (sidebar-visible
                    (and (ui-plan-todos ui)
                         (>= width (if session-sidebar-visible 80 64))))
                  (sidebar-width (if sidebar-visible
                                     (max 20 (min 32 (floor width 4)))
                                     0))
                  (main-width
                    (max 1 (- width
                              session-sidebar-width
                              (if session-sidebar-visible 1 0)
                              sidebar-width
                              (if sidebar-visible 1 0))))
                  (separator (getf (ui-box-style ui) :vertical))
                  (max-completion (max 0 (min 6 (- height 6))))
                  (completion-lines
                    (ui-completion-display-lines ui width max-completion))
                  (available-height (- height 4 (length completion-lines)))
                  (feedback-raw (ui-feedback-visual-lines ui width))
                  (max-feedback (max 0 (min (length feedback-raw)
                                            (max 0 (- available-height 2)))))
                  (feedback-lines (if (> (length feedback-raw) max-feedback)
                                      (last feedback-raw max-feedback)
                                      feedback-raw))
                  (body-height (max 1 (- available-height (length feedback-lines))))
                  (visual-lines (ui-visual-lines ui main-width))
                  (total (length visual-lines))
                  (max-offset (max 0 (- total body-height)))
                  (offset (min (max 0 (ui-scroll-offset ui)) max-offset))
                  (end (max 0 (- total offset)))
                  (start (max 0 (- end body-height)))
                  (body-lines (subseq visual-lines start end))
                  (session-sidebar-lines
                    (when session-sidebar-visible
                      (let ((lines (ui-session-sidebar-lines ui session-sidebar-width)))
                        (loop for index below body-height
                              collect (or (nth index lines) "")))))
                  (sidebar-lines
                    (when sidebar-visible
                      (let ((lines (ui-todo-sidebar-lines ui sidebar-width)))
                        (loop for index below body-height
                              collect (or (nth index lines) "")))))
                  (display-body-lines
                    (if (or session-sidebar-visible sidebar-visible)
                        (loop for index below body-height
                              for line = (or (nth index body-lines) "")
                              collect (concat
                                       (if session-sidebar-visible
                                           (concat
                                            (visible-pad
                                             (or (nth index session-sidebar-lines) "")
                                             session-sidebar-width)
                                            (paint-role ui :border separator))
                                           "")
                                       (visible-pad line main-width)
                                       (if sidebar-visible
                                           (concat
                                            (paint-role ui :border separator)
                                            (visible-pad
                                             (or (nth index sidebar-lines) "")
                                             sidebar-width))
                                           "")))
                        body-lines))
                  (scroll-label (if (plusp offset)
                                    (format nil " · scroll +~D" offset)
                                    ""))
                  (header
                    (let ((update-status (ui-update-status ui)))
                      (if (and update-status
                               (not (string-empty-p update-status)))
                          (paint-role
                           ui :accent
                           (strip-ansi (truncate-string update-status width)))
                          (paint-role
                           ui :header
                           (strip-ansi
                            (truncate-string
                             (format nil "~A · Session: ~A · ~A~A"
                                     +release-name+
                                     (let ((title (strip-ansi
                                                   (or (ui-session-title ui) ""))))
                                       (if (string-empty-p title)
                                           "(unsaved)"
                                           title))
                                     (settings-workspace-line)
                                     scroll-label)
                             width))))))
                  (status (ui-status-bar-render ui width))
                  (info-bar (ui-info-bar-render ui width))
                  (input-line nil)
                  (cursor-column 1))
             (multiple-value-setq (input-line cursor-column)
               (ui-input-render-values ui width))
             (let ((rows (list header)))
               (loop for line in display-body-lines
                     do (push line rows))
               (loop repeat (- body-height (length display-body-lines))
                     do (push "" rows))
               (dolist (line feedback-lines)
                 (push line rows))
               (dolist (line completion-lines)
                 (push line rows))
               (push (paint-role ui :input input-line) rows)
               (push status rows)
               (push info-bar rows)
               (setf rows (nreverse rows))
               (let ((modal-lines
                       (when (ui-modal ui)
                         (ui-modal-render-lines ui (ui-modal ui) width height))))
                 (when modal-lines
                   (setf rows (ui-overlay-lines ui rows modal-lines width
                                                (ui-modal ui)))))
               (setf (ui-rendered-rows ui)
                     (coerce (mapcar #'strip-ansi rows) 'vector))
               (when (and (ui-selection-active-p ui)
                          (null (ui-modal ui)))
                 (multiple-value-bind (r1 c1 r2 c2) (ui-selection-normalized ui)
                   (when (and r1 (< r1 (length rows)))
                     (let ((end-row (min r2 (1- (length rows)))))
                       (setf rows
                             (loop for row in rows
                                   for index from 0
                                   collect
                                   (if (and (>= index r1) (<= index end-row))
                                       (let* ((plain (aref (ui-rendered-rows ui)
                                                           index))
                                              (line-length (length plain))
                                              (from (if (= index r1)
                                                        (max 0 (min c1 line-length))
                                                        0))
                                              (to (if (= index end-row)
                                                      (max 0 (min (1+ c2)
                                                                  line-length))
                                                      line-length)))
                                         (ui-highlight-ansi-range
                                          row from (max from to)))
                                       row)))))))
               (let ((out (make-string-output-stream)))
                 (when resized
                   (write-string (format nil "~C[2J~C[H" #\Escape #\Escape) out))
                 (write-string (format nil "~C[H" #\Escape) out)
                 (loop for row in rows
                       for row-number from 1
                       do (format out "~C[~D;1H~A~C[K"
                                  #\Escape row-number row #\Escape))
                 (if (ui-input-active-p ui)
                     (format out "~C[?25h~C[~D;~DH"
                             #\Escape #\Escape (max 1 (- height 2))
                             cursor-column)
                     (format out "~C[?25l" #\Escape))
                 (ui-write-raw ui (get-output-stream-string out)))))
        (setf (ui-rendering-p ui) nil)))))

(defun ui-render (ui)
  #+sb-thread
  (sb-thread:with-mutex (*ui-render-mutex*) (ui-render-unlocked ui))
  #-sb-thread
  (ui-render-unlocked ui))

;;;; Prompts and lists

(defun ui-skill-list (ui skills)
  (if skills
      (progn
        (ui-info ui "Skills:")
        (dolist (skill skills)
          (ui-write ui "  ~A ~A~%"
                    (paint ui (strip-ansi (skill-name skill)) "1")
                    (paint ui (strip-ansi
                               (format nil "— ~A" (skill-description skill)))
                           "2"))))
      (ui-info ui "No skills loaded.")))

(defun ui-identity (ui)
  (let ((settings (ui-settings ui)))
    (ui-info ui "User label: ~A" (settings-identity-user settings))
    (ui-info ui "Assistant label: ~A" (settings-identity-assistant settings))))
