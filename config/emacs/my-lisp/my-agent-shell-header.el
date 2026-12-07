;;; my-agent-shell-header.el --- Compact agent header -*- lexical-binding: t -*-

;;; Commentary:
;; Layout for agent-shell's pinned header model.  Redisplay does no Git I/O.

;;; Code:

(require 'cl-lib)
(require 'color)
(require 'map)
(require 'svg)
(require 'subr-x)

(defface my/agent-shell-header-model
  '((t :inherit default :weight medium))
  "Model name in the agent header."
  :group 'agent-shell)

(defvar-local my/agent-shell-header--identity-cache nil)
(defvar-local my/agent-shell-header--render-cache nil)

(defun my/agent-shell-header--git (&rest args)
  "Return successful Git ARGS output, or nil."
  (with-temp-buffer
    (when (eq 0 (apply #'process-file "git" nil (list t nil) nil args))
      (string-trim (buffer-string)))))

(defun my/agent-shell-header--identity (model)
  "Add repository identity to MODEL outside redisplay.
Cache briefly because viewport updates can rebuild models frequently."
  (let ((directory (agent-shell-cwd)))
    (unless (and (equal directory (nth 0 my/agent-shell-header--identity-cache))
                 (< (- (float-time) (or (nth 1 my/agent-shell-header--identity-cache) 0)) 5))
      (let* ((default-directory directory)
             (repository
              (condition-case nil
                  ;; Presentation must never establish a TRAMP connection.
                  (when-let* (((not (file-remote-p directory)))
                              (common (my/agent-shell-header--git
                                      "rev-parse" "--git-common-dir")))
                    (let* ((common (directory-file-name (expand-file-name common)))
                           (name (file-name-nondirectory common))
                           ;; The checkout can be called main/ rather than
                           ;; the repository name.  Reading origin is local
                           ;; Git config access, not a network operation.
                           (origin (my/agent-shell-header--git "remote" "get-url" "origin"))
                           (origin-name (and origin (car (last (split-string
                                                               (directory-file-name origin)
                                                               "[:/]" t)))))
                           (repo (or origin-name
                                     (if (member name '(".git" ".bare" "master.git"))
                                         (file-name-nondirectory
                                          (directory-file-name (file-name-directory common)))
                                       name))))
                      (string-remove-suffix ".git" repo)))
                (error nil))))
        (setq my/agent-shell-header--identity-cache
              (list directory (float-time) repository))))
    (append `((:my-repository . ,(or (nth 2 my/agent-shell-header--identity-cache)
                                   (map-elt model :project-name)))
              (:my-menu . ,(when (derived-mode-p 'agent-shell-mode)
                             (agent-shell--mode-line-combined-menu))))
            model)))

(defun my/agent-shell-header--make-model (original state &rest args)
  "Add session title and repository to ORIGINAL's model for STATE and ARGS."
  (let* ((model (my/agent-shell-header--identity (apply original state args)))
         (title (map-nested-elt state '(:session :title)))
         (title (and title (string-trim (replace-regexp-in-string "[[:space:]\r\n]+" " " title)))))
    (unless (or (null title) (string-empty-p title))
      (push (cons :my-session-title title) model))
    model))

(defun my/agent-shell-header--context-face (face)
  "Translate upstream context FACE without changing its thresholds."
  (pcase face
    ('agent-shell-success 'shadow)
    ('agent-shell-warning 'warning)
    ('agent-shell-error 'error)
    (_ face)))

(defun my/agent-shell-header--fields (model &optional static-busy)
  "Return styled identity, repository, context, activity and title for MODEL.
With STATIC-BUSY, omit the animation frame from the busy label."
  (let* ((thought (map-elt model :thought-level-name))
         (thought (and thought (replace-regexp-in-string
                                "\\`[Tt]hinking: *" "" thought)))
         (mode (map-elt model :mode-name))
         (mode (and mode (replace-regexp-in-string "\\`[Tt]hinking: *" "" mode)))
         (context (map-elt model :context-indicator))
         (status (map-elt model :status))
         (busy-frame (map-elt model :busy-indicator-frame))
         (activity (cond
                    ((and status (string-match-p "queue" status)) "queue")
                    ((or busy-frame
                         (equal status "Busy")) "busy"))))
    (list
     (delq nil (list (cons (or (map-elt model :buffer-name) "Agent") 'default)
                     (when-let* ((name (map-elt model :model-name)))
                       (cons (replace-regexp-in-string "\\`[^/]+/" "" name)
                             'my/agent-shell-header-model))
                     (when thought (cons thought 'shadow))
                     (when (and mode (not (equal (downcase mode) (downcase (or thought "")))))
                       (cons mode 'shadow))))
     (when-let* ((repo (or (map-elt model :my-repository) (map-elt model :project-name)))
                 ((not (string-empty-p repo))))
       (list (cons repo 'shadow)))
     (when context
       ;; The detailed indicator is escaped for mode-line interpretation.
       (cons (replace-regexp-in-string "%%" "%" context)
             (or (get-text-property 0 'face context) 'shadow)))
     (when activity
       (cons (concat activity (unless static-busy busy-frame)) 'font-lock-keyword-face))
     (map-elt model :my-session-title))))

(defun my/agent-shell-header--fit-title (title width measure)
  "Fit TITLE in WIDTH using MEASURE without breaking grapheme clusters."
  (when (and title (> width 0))
    (cond
     ((<= (funcall measure title) width) title)
     ((<= (funcall measure "…") width)
      (let ((prefix ""))
        (catch 'full
          (dolist (glyph (string-glyph-split title))
            (when (> (funcall measure (concat prefix glyph "…")) width)
              (throw 'full nil))
            (setq prefix (concat prefix glyph))))
        (unless (string-empty-p prefix)
          (concat (string-trim-right prefix) "…")))))))

(defun my/agent-shell-header--layout (fields width measure)
  "Lay out FIELDS within WIDTH using MEASURE for styled text widths.
Return (TEXT FACE X ROW) runs.  Split even individual long fields rather
than clipping repository or model names.  Context and activity are
right-aligned on their respective rows, wrapping when needed."
  (let ((x 0) (row 0) runs)
    (cl-labels
        ((run-width (text face)
           (funcall measure (propertize text 'face face)))
         (emit (text face)
           ;; Keep each row as a shaped text run, not separate codepoints.
           ;; In particular, never strand combining marks on the next row.
           (let ((chunk ""))
             (dolist (glyph (string-glyph-split text))
               (when (and (> (+ x (run-width (concat chunk glyph) face)) width)
                          (or (> x 0) (not (string-empty-p chunk))))
                 (unless (string-empty-p chunk)
                   (push (list chunk face x row) runs))
                 (setq chunk "" x 0 row (1+ row)))
               (setq chunk (concat chunk glyph)))
             (unless (string-empty-p chunk)
               (push (list chunk face x row) runs)
               (setq x (+ x (run-width chunk face))))))
         (right-field (entry)
           (when entry
             (let ((size (run-width (car entry) (cdr entry))))
               (when (> (+ x (funcall measure "  ") size) width)
                 (setq x 0 row (1+ row)))
               (setq x (max x (- width size)))
               (emit (car entry) (cdr entry)))))
         (fields-row (entries)
           (let ((first t))
             (dolist (entry entries)
               (unless first
                 (if (> (+ x (funcall measure " · ")
                           (run-width (car entry) (cdr entry))) width)
                     (setq x 0 row (1+ row))
                   (emit " · " 'shadow)))
               (emit (car entry) (cdr entry))
               (setq first nil)))))
      (fields-row (append (nth 0 fields) (nth 1 fields)))
      (right-field (nth 2 fields))
      (setq x 0 row (1+ row))
      (let* ((activity (nth 3 fields))
             (reserved (if activity (+ (funcall measure "  ")
                                       (run-width (car activity) (cdr activity))) 0))
             (title (my/agent-shell-header--fit-title
                     (nth 4 fields) (- width reserved) measure)))
        (when title
          (emit title 'default)))
      (right-field (nth 3 fields)))
    (nreverse runs)))

(cl-defun my/agent-shell-header--svg (model width &optional bottom-padding
                                           &key canvas-width separator-color
                                           (family (face-attribute 'variable-pitch :family nil 'default)))
  "Lay out MODEL in font FAMILY at pixel WIDTH with BOTTOM-PADDING.
CANVAS-WIDTH extends the image without moving its contents.  With
SEPARATOR-COLOR, draw a solid rule spanning the canvas."
  (let* ((fields (my/agent-shell-header--fields model t))
         (size (map-elt model :font-size))
         (stride (max (map-elt model :font-height) (ceiling (* size 1.4))))
         (padding 6)
         (width (max 1 (- width (* 2 padding))))
         ;; A small allowance covers differences between Emacs and librsvg
         ;; font metrics, particularly fallback glyphs in model names.
         (measure (lambda (s)
                    (let ((weight (if (eq (get-text-property 0 'face s)
                                          'my/agent-shell-header-model)
                                      'medium 'normal)))
                      (* 1.08 (string-pixel-width
                               (propertize s 'face `(:family ,family :weight ,weight
                                                     :slant normal :width normal
                                                     :inherit variable-pitch)))))))
         (runs (my/agent-shell-header--layout fields width measure))
         (rows (1+ (apply #'max 0 (mapcar (lambda (run) (nth 3 run)) runs))))
         (canvas-width (or canvas-width (+ width (* 2 padding))))
         (height (+ (* rows stride) (* 2 padding) (or bottom-padding 0)))
         (svg (svg-create canvas-width height)))
    (dolist (run runs)
      (pcase-let ((`(,text ,face ,x ,row) run))
        (svg-text svg text :x (+ padding x) :y (+ padding size (* row stride))
                  :font-family family :xml:space "preserve"
                  :font-size size
                  :font-weight (if (eq face 'my/agent-shell-header-model) "500" "400")
                  :fill (agent-shell--svg-fill-color face))))
    (when separator-color
      (svg-rectangle svg 0 (1- height) canvas-width 1 :fill separator-color))
    svg))

(defun my/agent-shell-header--text (fields width)
  "Render FIELDS within a single text header line of WIDTH columns."
  (let* ((left (append (nth 0 fields) (delq nil (list (nth 2 fields))) (nth 1 fields)))
         (activity (nth 3 fields))
         (reserved (string-width (mapconcat #'car (append left (and activity (list activity))) " · ")))
         (title (my/agent-shell-header--fit-title (nth 4 fields) (- width reserved 3) #'string-width)))
    (replace-regexp-in-string
     "%" "%%"
     (mapconcat (lambda (entry) (propertize (car entry) 'face (cdr entry)))
                (append left (and title (list (cons title 'default))) (and activity (list activity)))
                " · "))))

(defun my/agent-shell-header--display (model)
  "Render MODEL for the window being redisplayed, using a bounded cache."
  (let* ((window (selected-window))
         (frame (window-frame window))
         (graphic (and (eq agent-shell-header-style 'graphical)
                       (display-graphic-p) (image-type-available-p 'svg)))
         (family (when graphic (face-attribute 'variable-pitch :family frame 'default)))
         (font (face-attribute 'default :font frame))
         (font-size (and (fontp font) (font-get font :size)))
         (height (face-attribute 'default :height frame 'default))
         (prose-height (face-attribute 'variable-pitch :height frame 'default))
         ;; Models can outlive font changes and be shared across frames.
         ;; Measure and draw with the target frame's current metrics.
         (model (append `((:font-height . ,(frame-char-height frame))
                          (:font-size . ,(if (and (numberp font-size) (> font-size 0))
                                             (round (* font-size (/ (float prose-height) height)))
                                           (frame-char-height frame))))
                        model))
         (width (window-body-width window t))
         (columns (window-body-width window))
         (fields (my/agent-shell-header--fields model graphic))
         (gap (max 8 (round (* 0.4 (frame-char-height frame)))))
         (native-face (if (and (not (mode-line-window-selected-p))
                               (facep 'header-line-inactive))
                          'header-line-inactive 'header-line))
         (underline (face-attribute native-face :underline frame t))
         (underline (unless (memq underline '(nil unspecified))
                      (plist-put (cond ((listp underline) (copy-sequence underline))
                                       ((stringp underline) (list :color underline))
                                       (t (list :color (face-foreground native-face frame t))))
                                 :position gap)))
         (separator-color
          (when-let* (((and graphic underline))
                      ((memq (plist-get underline :style) '(nil line)))
                      (color (or (plist-get underline :color)
                                 (face-foreground native-face frame t)))
                      (rgb (color-name-to-rgb color frame)))
            (apply #'color-rgb-to-hex (append rgb '(2)))))
         (canvas-width (when separator-color
                         (- (window-pixel-width window) (window-right-divider-width window))))
         (key (list fields graphic underline separator-color canvas-width (map-elt model :my-menu)
                    (when-let* ((context (map-elt model :context-indicator)))
                      (get-text-property 0 'help-echo context))
                    width columns (map-elt model :font-size)
                    (map-elt model :font-height) (frame-char-height)
                    (mapcar (lambda (face) (face-foreground face nil t))
                            '(default shadow my/agent-shell-header-model
                              font-lock-constant-face font-lock-keyword-face warning error))
                    family)))
    (or (cdr (assoc key my/agent-shell-header--render-cache))
        (let* ((text (if graphic
                         (propertize " " 'display
                                     (svg-image (my/agent-shell-header--svg
                                                 model width gap
                                                 :family family
                                                 :canvas-width canvas-width
                                                 :separator-color separator-color)
                                                :ascent 'center))
                       (my/agent-shell-header--text fields columns))))
          (when graphic
            (if separator-color
                ;; One image avoids partial redisplay at the image/spacer join.
                (setq text (propertize text 'face '(:underline nil)))
              ;; Preserve native styles that the SVG rule doesn't represent.
              (setq text (propertize
                          (concat text (propertize " " 'display
                                                   '(space :align-to (+ right right-fringe right-margin))))
                          'face (list :underline underline)))))
          (setq text (propertize text
                                 'help-echo (concat
                                             (when-let* ((context (map-elt model :context-indicator))
                                                         (usage (get-text-property 0 'help-echo context)))
                                               (concat usage "\n\n"))
                                             "Agent settings (model, thinking and mode)")
                                 'mouse-face 'mode-line-highlight
                                 'local-map (let ((map (make-sparse-keymap)))
                                              (define-key map [header-line down-mouse-1] #'ignore)
                                              (define-key map [header-line mouse-1]
                                                          (map-elt model :my-menu))
                                              map)))
          (push (cons key text) my/agent-shell-header--render-cache)
          ;; Keep native animation frames reusable in split windows too.
          (when (> (length my/agent-shell-header--render-cache) 32)
            (setcdr (nthcdr 31 my/agent-shell-header--render-cache) nil))
          text))))

(defun my/agent-shell-header--render (original model)
  "Replace ORIGINAL renderer for MODEL when a header is enabled."
  (if (memq agent-shell-header-style '(nil none))
      (funcall original model)
    ;; Evaluated per window: a shared buffer can have two different widths.
    `(:eval (my/agent-shell-header--display ',model))))

(defun my/agent-shell-header--refresh-title (_event)
  "Rebuild the shell and any existing viewport header after a title change."
  (agent-shell--update-header-and-mode-line)
  (when-let* ((viewport (agent-shell-viewport--buffer :existing-only t)))
    (with-current-buffer viewport
      (agent-shell-viewport--update-header)))
  (force-mode-line-update t))

(defun my/agent-shell-header--subscribe ()
  "Refresh this shell's headers when its title changes."
  (agent-shell-subscribe-to :shell-buffer (current-buffer)
                           :event 'session-title-changed
                           :on-event #'my/agent-shell-header--refresh-title))

(defun my/agent-shell-header-setup ()
  "Install the compact header after agent-shell loads."
  (advice-add 'agent-shell--make-header-model :around #'my/agent-shell-header--make-model)
  (advice-add 'agent-shell--context-usage-face :filter-return #'my/agent-shell-header--context-face)
  (advice-add 'agent-shell--render-header-model :around #'my/agent-shell-header--render)
  (add-hook 'agent-shell-mode-hook #'my/agent-shell-header--subscribe))

(provide 'my-agent-shell-header)
;;; my-agent-shell-header.el ends here