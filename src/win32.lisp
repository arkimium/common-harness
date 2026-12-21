(in-package #:common-harness)

;;;; Windows console integration via kernel32: raw keyboard input for the
;;;; fullscreen TUI (including live completion), UTF-16 console output, and
;;;; virtual-terminal mode so ANSI rendering works in cmd.exe and Windows
;;;; Terminal.

#+(and sbcl win32)
(progn
  (sb-alien:load-shared-object "kernel32.dll")

  (defconstant +win-std-input-handle+ -10)
  (defconstant +win-std-output-handle+ -11)

  (defconstant +win-enable-processed-input+ #x0001)
  (defconstant +win-enable-line-input+ #x0002)
  (defconstant +win-enable-echo-input+ #x0004)
  (defconstant +win-enable-window-input+ #x0008)
  (defconstant +win-enable-mouse-input+ #x0010)
  (defconstant +win-enable-insert-mode+ #x0020)
  (defconstant +win-enable-quick-edit-mode+ #x0040)
  (defconstant +win-enable-extended-flags+ #x0080)
  (defconstant +win-enable-processed-output+ #x0001)
  (defconstant +win-enable-virtual-terminal-processing+ #x0004)

  (defconstant +win-key-event+ #x0001)
  (defconstant +win-mouse-event+ #x0002)
  (defconstant +win-mouse-wheeled+ #x0004)
  (defconstant +win-mouse-hwheeled+ #x0008)
  (defconstant +win-mouse-moved+ #x0001)
  (defconstant +win-mouse-left-button+ #x0001)
  (defconstant +win-mouse-right-button+ #x0002)
  (defconstant +win-vk-prior+ #x21)
  (defconstant +win-vk-next+ #x22)
  (defconstant +win-vk-end+ #x23)
  (defconstant +win-vk-home+ #x24)
  (defconstant +win-vk-left+ #x25)
  (defconstant +win-vk-up+ #x26)
  (defconstant +win-vk-right+ #x27)
  (defconstant +win-vk-down+ #x28)
  (defconstant +win-vk-delete+ #x2E)
  (defconstant +win-vk-f5+ #x74)
  (defconstant +win-right-alt-pressed+ #x0001)
  (defconstant +win-left-alt-pressed+ #x0002)
  (defconstant +win-right-ctrl-pressed+ #x0004)
  (defconstant +win-left-ctrl-pressed+ #x0008)
  (defconstant +win-shift-pressed+ #x0010)

  (sb-alien:define-alien-type win32-coord
    (sb-alien:struct win32-coord
      (x sb-alien:short)
      (y sb-alien:short)))

  (sb-alien:define-alien-type win32-small-rect
    (sb-alien:struct win32-small-rect
      (left sb-alien:short)
      (top sb-alien:short)
      (right sb-alien:short)
      (bottom sb-alien:short)))

  (sb-alien:define-alien-type win32-console-screen-buffer-info
    (sb-alien:struct win32-console-screen-buffer-info
      (size win32-coord)
      (cursor-position win32-coord)
      (attributes sb-alien:unsigned-short)
      (window win32-small-rect)
      (maximum-window-size win32-coord)))

  ;; C layout: WORD EventType; WORD padding; KEY_EVENT_RECORD fields.
  ;; KEY_EVENT_RECORD is 16 bytes: BOOL, WORD, WORD, WORD, WCHAR, DWORD.
  (sb-alien:define-alien-type win32-input-record
    (sb-alien:struct win32-input-record
      (event-type sb-alien:unsigned-short)
      (padding sb-alien:unsigned-short)
      (key-down sb-alien:int)
      (repeat-count sb-alien:unsigned-short)
      (virtual-key-code sb-alien:unsigned-short)
      (virtual-scan-code sb-alien:unsigned-short)
      (unicode-char sb-alien:unsigned-short)
      (control-key-state sb-alien:unsigned-int)))

  (sb-alien:define-alien-routine ("GetStdHandle" win32-get-std-handle)
      sb-alien:system-area-pointer
    (n-std-handle sb-alien:int))

  (sb-alien:define-alien-routine ("GetConsoleMode" win32-get-console-mode)
      sb-alien:int
    (handle sb-alien:system-area-pointer)
    (mode (* sb-alien:unsigned-int)))

  (sb-alien:define-alien-routine ("SetConsoleMode" win32-set-console-mode)
      sb-alien:int
    (handle sb-alien:system-area-pointer)
    (mode sb-alien:unsigned-int))

  (sb-alien:define-alien-routine ("SetCurrentDirectoryW"
                                  win32-set-current-directory-w)
      sb-alien:int
    (path (* sb-alien:unsigned-short)))

  (sb-alien:load-shared-object "user32.dll")

  (defconstant +win-cf-unicodetext+ 13)
  (defconstant +win-gmem-moveable+ 2)

  (sb-alien:define-alien-routine ("OpenClipboard" win32-open-clipboard)
      sb-alien:int
    (hwnd sb-alien:system-area-pointer))

  (sb-alien:define-alien-routine ("CloseClipboard" win32-close-clipboard)
      sb-alien:int)

  (sb-alien:define-alien-routine ("EmptyClipboard" win32-empty-clipboard)
      sb-alien:int)

  (sb-alien:define-alien-routine ("GetClipboardData" win32-get-clipboard-data)
      sb-alien:system-area-pointer
    (format sb-alien:unsigned-int))

  (sb-alien:define-alien-routine ("SetClipboardData" win32-set-clipboard-data)
      sb-alien:system-area-pointer
    (format sb-alien:unsigned-int)
    (mem sb-alien:system-area-pointer))

  (sb-alien:define-alien-routine ("GlobalAlloc" win32-global-alloc)
      sb-alien:system-area-pointer
    (flags sb-alien:unsigned-int)
    (bytes sb-alien:unsigned-int))

  (sb-alien:define-alien-routine ("GlobalLock" win32-global-lock)
      sb-alien:system-area-pointer
    (mem sb-alien:system-area-pointer))

  (sb-alien:define-alien-routine ("GlobalUnlock" win32-global-unlock)
      sb-alien:int
    (mem sb-alien:system-area-pointer))

  (sb-alien:define-alien-routine ("GlobalFree" win32-global-free)
      sb-alien:system-area-pointer
    (mem sb-alien:system-area-pointer))

  (sb-alien:define-alien-routine ("GetConsoleScreenBufferInfo"
                                  win32-get-console-screen-buffer-info)
      sb-alien:int
    (handle sb-alien:system-area-pointer)
    (info (* win32-console-screen-buffer-info)))

  (sb-alien:define-alien-routine ("GetNumberOfConsoleInputEvents"
                                  win32-get-number-of-console-input-events)
      sb-alien:int
    (handle sb-alien:system-area-pointer)
    (count (* sb-alien:unsigned-int)))

  (sb-alien:define-alien-routine ("ReadConsoleInputW"
                                  win32-read-console-input-w)
      sb-alien:int
    (handle sb-alien:system-area-pointer)
    (records (* win32-input-record))
    (length sb-alien:unsigned-int)
    (read-count (* sb-alien:unsigned-int)))

  (sb-alien:define-alien-routine ("WaitForSingleObject"
                                  win32-wait-for-single-object)
      sb-alien:unsigned-int
    (handle sb-alien:system-area-pointer)
    (milliseconds sb-alien:unsigned-int))

  (sb-alien:define-alien-routine ("WriteConsoleW" win32-write-console-w)
      sb-alien:int
    (handle sb-alien:system-area-pointer)
    (buffer (* sb-alien:unsigned-short))
    (characters sb-alien:unsigned-int)
    (written (* sb-alien:unsigned-int))
    (reserved sb-alien:system-area-pointer))

  (sb-alien:define-alien-routine ("SetConsoleTitleW" win32-set-console-title-w)
      sb-alien:int
    (title (* sb-alien:unsigned-short)))

  (defun windows-set-console-title (title)
    "Set the attached console window title. Returns true on success."
    (let ((text (or title ""))
          (position 0)
          (length (min (length (or title "")) 480)))
      (sb-alien:with-alien ((buffer (sb-alien:array sb-alien:unsigned-short 512)))
        (let ((count 0))
          (loop while (and (< position length) (< count 500))
                for character = (char text position)
                for code = (char-code character)
                do (cond
                     ((<= code #xFFFF)
                      (setf (sb-alien:deref buffer count) code)
                      (incf count)
                      (incf position))
                     (t
                      (let ((offset (- code #x10000)))
                        (setf (sb-alien:deref buffer count)
                              (+ #xD800 (ash offset -10))
                              (sb-alien:deref buffer (1+ count))
                              (+ #xDC00 (logand offset #x3FF)))
                        (incf count 2)
                        (incf position)))))
          (setf (sb-alien:deref buffer count) 0)
          (plusp (win32-set-console-title-w
                  (sb-alien:cast buffer (* sb-alien:unsigned-short))))))))

  (sb-alien:define-alien-routine ("GetConsoleOutputCP" win32-get-console-output-cp)
      sb-alien:unsigned-int)

  (sb-alien:define-alien-routine ("GetConsoleCP" win32-get-console-input-cp)
      sb-alien:unsigned-int)

  (sb-alien:define-alien-routine ("SetConsoleOutputCP" win32-set-console-output-cp)
      sb-alien:int
    (code-page sb-alien:unsigned-int))

  (sb-alien:define-alien-routine ("SetConsoleCP" win32-set-console-input-cp)
      sb-alien:int
    (code-page sb-alien:unsigned-int))

  (defvar *windows-console-state* nil)
  (defvar *windows-high-surrogate* nil)
  (defvar *windows-mouse-left-down* nil)
  (defvar *windows-mouse-last-position* nil)

  (defun windows-console-active-p ()
    (not (null *windows-console-state*)))

  (defun windows-queue-char (character)
    (setf *pending-input-chars*
          (append *pending-input-chars* (list character))))

  (defun windows-queue-string (string)
    (setf *pending-input-chars*
          (append *pending-input-chars* (coerce string 'list))))

  (defun windows-queue-unicode-code (code)
    (cond
      ((and (<= #xD800 code #xDBFF) (null *windows-high-surrogate*))
       (setf *windows-high-surrogate* code))
      ((and (<= #xDC00 code #xDFFF) *windows-high-surrogate*)
       (let* ((high *windows-high-surrogate*)
              (scalar (+ #x10000
                         (* (- high #xD800) #x400)
                         (- code #xDC00))))
         (setf *windows-high-surrogate* nil)
         (let ((character (code-char scalar)))
           (when character
             (windows-queue-char character)))))
      (t
       (setf *windows-high-surrogate* nil)
       (when (plusp code)
         (let ((character (code-char code)))
           (when character
             (windows-queue-char character)))))))

  (defun windows-translate-key (virtual-key unicode control-state repeat)
    (let* ((ctrl-p (not (zerop (logand control-state
                                       (logior +win-right-ctrl-pressed+
                                               +win-left-ctrl-pressed+)))))
           (shift-p (not (zerop (logand control-state +win-shift-pressed+))))
           (repeat (max 1 repeat))
           (sequence nil))
      (cond
        ((= virtual-key +win-vk-f5+) (setf sequence (format nil "~C[15~~" #\Escape)))
        ((= virtual-key +win-vk-up+)
         (setf sequence (if ctrl-p (format nil "~C[1;5A" #\Escape)
                            (format nil "~C[A" #\Escape))))
        ((= virtual-key +win-vk-down+)
         (setf sequence (if ctrl-p (format nil "~C[1;5B" #\Escape)
                            (format nil "~C[B" #\Escape))))
        ((= virtual-key +win-vk-right+)
         (setf sequence (format nil "~C[C" #\Escape)))
        ((= virtual-key +win-vk-left+)
         (setf sequence (format nil "~C[D" #\Escape)))
        ((= virtual-key +win-vk-home+)
         (setf sequence (format nil "~C[H" #\Escape)))
        ((= virtual-key +win-vk-end+)
         (setf sequence (format nil "~C[F" #\Escape)))
        ((= virtual-key +win-vk-prior+)
         (setf sequence (format nil "~C[5~~" #\Escape)))
        ((= virtual-key +win-vk-next+)
         (setf sequence (format nil "~C[6~~" #\Escape)))
        ((= virtual-key +win-vk-delete+)
         (setf sequence (format nil "~C[3~~" #\Escape)))
        ((= virtual-key 9)
         (setf sequence (if shift-p (format nil "~C[Z" #\Escape)
                            (string #\Tab))))
        ((= virtual-key 13)
         (setf sequence (string #\Return)))
        ((= virtual-key 8)
         (setf sequence (string #\Backspace)))
        ((= virtual-key 27)
         (setf sequence (string #\Escape)))
        ((and ctrl-p (<= #x41 virtual-key #x5A))
         (setf sequence (string (code-char (- virtual-key #x40)))))
        ((plusp unicode)
         (dotimes (index repeat)
           (declare (ignore index))
           (windows-queue-unicode-code unicode))))
      (when sequence
        (dotimes (index repeat)
          (declare (ignore index))
          (windows-queue-string sequence)))))

  (defun windows-drain-input ()
    (when (windows-console-active-p)
      (let ((handle (getf *windows-console-state* :input-handle)))
        (sb-alien:with-alien ((count sb-alien:unsigned-int)
                              (record win32-input-record)
                              (read-count sb-alien:unsigned-int))
          (loop repeat 128
                do (when (or (zerop (win32-get-number-of-console-input-events
                                     handle (sb-alien:addr count)))
                             (zerop count))
                     (return))
                   (when (or (zerop (win32-read-console-input-w
                                     handle (sb-alien:addr record) 1
                                     (sb-alien:addr read-count)))
                             (zerop read-count))
                     (return))
                   (let ((event-type (sb-alien:slot record 'event-type)))
                     (cond
                       ((and (= event-type +win-key-event+)
                             (not (zerop (sb-alien:slot record 'key-down))))
                        (windows-translate-key
                         (sb-alien:slot record 'virtual-key-code)
                         (sb-alien:slot record 'unicode-char)
                         (sb-alien:slot record 'control-key-state)
                         (sb-alien:slot record 'repeat-count)))
                       ((= event-type +win-mouse-event+)
                        ;; MOUSE_EVENT_RECORD: dwMousePosition (offset 4),
                        ;; dwButtonState (8, high word = signed wheel delta),
                        ;; dwControlKeyState (12), dwEventFlags (16).
                        (let* ((sap (sb-alien:alien-sap (sb-alien:addr record)))
                               (x (1+ (sb-sys:sap-ref-16 sap 4)))
                               (y (1+ (sb-sys:sap-ref-16 sap 6)))
                               (buttons (sb-sys:sap-ref-32 sap 8))
                               (flags (sb-sys:sap-ref-32 sap 16))
                               (raw-delta (sb-sys:sap-ref-16 sap 10))
                               (delta (if (>= raw-delta #x8000)
                                          (- raw-delta #x10000)
                                          raw-delta))
                               (left (not (zerop (logand buttons
                                                         +win-mouse-left-button+))))
                               (right (not (zerop (logand buttons
                                                          +win-mouse-right-button+)))))
                          (cond
                            ((and (not (zerop (logand flags +win-mouse-wheeled+)))
                                  (not (zerop delta)))
                             (windows-queue-string
                              (if (plusp delta)
                                  (format nil "~C[<64;1;1M" #\Escape)
                                  (format nil "~C[<65;1;1M" #\Escape))))
                            ((and left
                                  (not *windows-mouse-left-down*))
                             (setf *windows-mouse-left-down* t
                                   *windows-mouse-last-position* (cons x y))
                             (windows-queue-string
                              (format nil "~C[<0;~D;~DM" #\Escape x y)))
                            ((and left *windows-mouse-left-down*)
                             (unless (equal *windows-mouse-last-position*
                                            (cons x y))
                               (setf *windows-mouse-last-position* (cons x y))
                               (windows-queue-string
                                (format nil "~C[<32;~D;~DM" #\Escape x y))))
                            ((and (not left) *windows-mouse-left-down*)
                             (setf *windows-mouse-left-down* nil
                                   *windows-mouse-last-position* nil)
                             (windows-queue-string
                              (format nil "~C[<0;~D;~Dm" #\Escape x y)))
                            ((and right (zerop (logand flags +win-mouse-moved+)))
                             (windows-queue-string
                              (format nil "~C[<2;~D;~DM" #\Escape x y)))))))))))))

  (defun windows-console-ready-p (timeout)
    "Drain pending Windows console key events, returning true when a character
is ready. Waits up to TIMEOUT seconds (0 = poll only)."
    (when (windows-console-active-p)
      (windows-drain-input)
      (when *pending-input-chars*
        (return-from windows-console-ready-p t))
      (let ((seconds (or timeout 0)))
        (when (plusp seconds)
          (let ((handle (getf *windows-console-state* :input-handle))
                (milliseconds (max 1 (round (* seconds 1000)))))
            (when (= (win32-wait-for-single-object handle milliseconds) 0)
              (windows-drain-input)))))
      (not (null *pending-input-chars*))))

  (defun windows-console-raw-enter ()
    (let ((input-handle (win32-get-std-handle +win-std-input-handle+))
          (output-handle (win32-get-std-handle +win-std-output-handle+)))
      (sb-alien:with-alien ((input-mode sb-alien:unsigned-int)
                            (output-mode sb-alien:unsigned-int))
        (when (plusp (win32-get-console-mode input-handle (sb-alien:addr input-mode)))
            (let* ((original-input input-mode)
                   (clear-mask (logior +win-enable-processed-input+
                                       +win-enable-line-input+
                                       +win-enable-echo-input+
                                       +win-enable-window-input+
                                       +win-enable-insert-mode+
                                       +win-enable-quick-edit-mode+))
                   (raw-input (logior (logand original-input (lognot clear-mask))
                                      +win-enable-mouse-input+))
                   (extended-input (logior raw-input +win-enable-extended-flags+)))
            (unless (or (plusp (win32-set-console-mode input-handle extended-input))
                        (plusp (win32-set-console-mode input-handle raw-input)))
              (return-from windows-console-raw-enter nil))
            (let* ((output-ok (plusp (win32-get-console-mode
                                      output-handle (sb-alien:addr output-mode))))
                   (original-output (and output-ok output-mode))
                   (vt-mode (and output-ok
                                 (logior original-output
                                         +win-enable-processed-output+
                                         +win-enable-virtual-terminal-processing+)))
                   (output-mode-set nil))
              (when output-ok
                (setf output-mode-set
                      (or (plusp (win32-set-console-mode output-handle vt-mode))
                          (plusp (win32-set-console-mode
                                  output-handle
                                  (logior original-output
                                          +win-enable-processed-output+))))))
              (let ((output-cp (win32-get-console-output-cp))
                    (input-cp (win32-get-console-input-cp)))
                (when (plusp output-cp)
                  (win32-set-console-output-cp 65001))
                (when (plusp input-cp)
                  (win32-set-console-input-cp 65001))
                (setf *windows-console-state*
                      (list :input-handle input-handle
                            :output-handle output-handle
                            :original-input-mode original-input
                            :original-output-mode original-output
                            :output-mode-set output-mode-set
                            :original-output-cp output-cp
                            :original-input-cp input-cp)
                      *pending-input-chars* nil
                      *windows-high-surrogate* nil
                      *windows-mouse-left-down* nil
                      *windows-mouse-last-position* nil)
                *windows-console-state*)))))))

  (defun windows-console-raw-leave (&optional state)
    (declare (ignore state))
    (let ((state *windows-console-state*))
      (when state
        (let ((input-handle (getf state :input-handle))
              (output-handle (getf state :output-handle)))
          (ignore-errors
            (win32-set-console-mode input-handle (getf state :original-input-mode)))
          (when (getf state :output-mode-set)
            (ignore-errors
              (win32-set-console-mode output-handle
                                      (getf state :original-output-mode))))
          (when (plusp (getf state :original-output-cp))
            (ignore-errors
              (win32-set-console-output-cp (getf state :original-output-cp))))
          (when (plusp (getf state :original-input-cp))
            (ignore-errors
              (win32-set-console-input-cp (getf state :original-input-cp)))))
        (setf *windows-console-state* nil
              *pending-input-chars* nil
              *windows-high-surrogate* nil
              *windows-mouse-left-down* nil
              *windows-mouse-last-position* nil))))

  (defun windows-console-terminal-size ()
    (let ((handle (win32-get-std-handle +win-std-output-handle+)))
      (sb-alien:with-alien ((info win32-console-screen-buffer-info))
        (when (plusp (win32-get-console-screen-buffer-info
                      handle (sb-alien:addr info)))
          (let ((window (sb-alien:slot info 'window)))
            (let ((width (1+ (- (sb-alien:slot window 'right)
                                (sb-alien:slot window 'left))))
                  (height (1+ (- (sb-alien:slot window 'bottom)
                                 (sb-alien:slot window 'top)))))
              (when (and (> width 0) (> height 0))
                (cons height width))))))))

  (defun windows-console-write (text)
    "Write TEXT to the Windows console as UTF-16, returning true on success."
    (when (windows-console-active-p)
      (let ((handle (getf *windows-console-state* :output-handle))
            (position 0)
            (length (length text)))
        (sb-alien:with-alien ((buffer (sb-alien:array sb-alien:unsigned-short 4096))
                              (written sb-alien:unsigned-int))
          (loop while (< position length)
                do (let ((count 0))
                     (loop while (and (< position length) (< count 4096))
                           for character = (char text position)
                           for code = (char-code character)
                           do (cond
                                ((<= code #xFFFF)
                                 (setf (sb-alien:deref buffer count) code)
                                 (incf count)
                                 (incf position))
                                (t
                                 (let ((offset (- code #x10000)))
                                   (setf (sb-alien:deref buffer count)
                                         (+ #xD800 (ash offset -10))
                                         (sb-alien:deref buffer (1+ count))
                                         (+ #xDC00 (logand offset #x3FF)))
                                   (incf count 2)
                                   (incf position)))))
                     (when (zerop (win32-write-console-w
                                   handle
                                   (sb-alien:cast buffer
                                                  (* sb-alien:unsigned-short))
                                   count
                                   (sb-alien:addr written)
                                   (sb-sys:int-sap 0)))
                       (return-from windows-console-write nil))))
          t))))

  (defun windows-open-clipboard-with-retry ()
    (let ((opened nil))
      (loop repeat 20
            while (not opened)
            do (setf opened (plusp (win32-open-clipboard (sb-sys:int-sap 0))))
               (unless opened (sleep 0.01)))
      opened))

  (defun windows-string-to-utf16-units (text)
    (let ((units '()))
      (loop for character across (or text "")
            for code = (char-code character)
            do (if (<= code #xFFFF)
                   (push code units)
                   (let ((offset (- code #x10000)))
                     (push (+ #xD800 (ash offset -10)) units)
                     (push (+ #xDC00 (logand offset #x3FF)) units))))
      (nreverse units)))

  (defun windows-set-current-directory (directory)
    "Change the process working directory via kernel32 SetCurrentDirectoryW."
    (let* ((path (uiop:native-namestring
                  (uiop:ensure-directory-pathname directory)))
           (units (windows-string-to-utf16-units path))
           (length (length units))
           (buffer (sb-alien:make-alien sb-alien:unsigned-short (1+ length))))
      (unwind-protect
           (progn
             (loop for index below length
                   for unit in units
                   do (setf (sb-alien:deref buffer index) unit))
             (setf (sb-alien:deref buffer length) 0)
             (not (zerop (win32-set-current-directory-w buffer))))
        (sb-alien:free-alien buffer))))

  (defun change-process-directory (directory)
    "Change the process working directory without loading SB-POSIX.
    Standalone Windows executables do not ship SBCL contribs, so UIOP:CHDIR
    would fail with a missing SB-POSIX module at runtime."
    (unless (windows-set-current-directory directory)
      (error 'common-harness-error
             :message (format nil "Cannot change workspace directory to ~A."
                              directory))))

  (defun windows-utf16-units-to-string (units)
    (with-output-to-string (out)
      (let ((pending-high nil))
        (dolist (unit units)
          (cond
            ((and (<= #xD800 unit #xDBFF) (null pending-high))
             (setf pending-high unit))
            ((and (<= #xDC00 unit #xDFFF) pending-high)
             (let ((scalar (+ #x10000
                              (* (- pending-high #xD800) #x400)
                              (- unit #xDC00))))
               (setf pending-high nil)
               (when (code-char scalar)
                 (write-char (code-char scalar) out))))
            (t
             (setf pending-high nil)
             (when (and (>= unit 32) (code-char unit))
               (write-char (code-char unit) out))))))))

  (defun windows-clipboard-get-text ()
    "Return the Windows clipboard text, or NIL when unavailable or empty."
    (handler-case
        (when (windows-open-clipboard-with-retry)
          (unwind-protect
               (let ((handle (win32-get-clipboard-data +win-cf-unicodetext+)))
                 (when (and handle (not (zerop (sb-sys:sap-int handle))))
                   (let ((pointer (win32-global-lock handle)))
                     (when (and pointer (not (zerop (sb-sys:sap-int pointer))))
                       (unwind-protect
                            (let ((units '())
                                  (index 0))
                              (loop for unit = (sb-sys:sap-ref-16 pointer (* index 2))
                                    while (plusp unit)
                                    do (push unit units)
                                       (incf index)
                                       (when (> index 1000000)
                                         (return)))
                              (windows-utf16-units-to-string (nreverse units)))
                         (win32-global-unlock handle))))))
            (win32-close-clipboard)))
      (error () nil)))

  (defun windows-clipboard-set-text (text)
    "Set the Windows clipboard to TEXT. Returns true on success."
    (handler-case
        (let* ((units (windows-string-to-utf16-units text))
               (byte-count (* 2 (1+ (length units))))
               (handle nil)
               (success nil))
          (when (windows-open-clipboard-with-retry)
            (unwind-protect
                 (progn
                   (win32-empty-clipboard)
                   (setf handle (win32-global-alloc +win-gmem-moveable+
                                                    byte-count))
                   (when (and handle (not (zerop (sb-sys:sap-int handle))))
                     (let ((pointer (win32-global-lock handle)))
                       (when (and pointer (not (zerop (sb-sys:sap-int pointer))))
                         (let ((offset 0))
                           (dolist (unit units)
                             (setf (sb-sys:sap-ref-16 pointer offset) unit)
                             (incf offset 2))
                           (setf (sb-sys:sap-ref-16 pointer offset) 0))
                         (win32-global-unlock handle)
                         (let ((result (win32-set-clipboard-data
                                        +win-cf-unicodetext+ handle)))
                           (if (or (null result)
                                   (zerop (sb-sys:sap-int result)))
                               (win32-global-free handle)
                               (setf handle nil
                                     success t)))))))
              (win32-close-clipboard)))
          (when (and handle (not success)
                     (not (zerop (sb-sys:sap-int handle))))
            (ignore-errors (win32-global-free handle)))
          success)
      (error () nil))))
