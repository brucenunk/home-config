;;; my-ui.el --- Appearance and layout helpers -*- lexical-binding: t -*-

;; Author: James Lee
;; URL: https://github.com/brucenunk/home-config
;; Version: 0.1.0
;; Package-Requires: ((emacs "30.1"))

;;; Commentary:

;; Implementation for the configuration in my-emacs.org.
;; Public functions/commands:
;;   - my/viewport-prompt-variable-pitch
;;   - my/refresh-mixed-pitch-mode
;;   - my/doric-theme-preload
;;   - my/auto-dark-select-themes
;;   - my/fontaine-setup-frame
;;   - my/fontaine-preview-presets
;;   - my/writeroom-exit-on-kill
;;   - my/centred-buffer-wrap

;;; Code:

(require 'face-remap)
(require 'button)

(declare-function mixed-pitch-mode "mixed-pitch" (&optional arg))
(declare-function fontaine-set-preset "fontaine" (preset))
(declare-function writeroom-mode "writeroom-mode" (&optional arg))

(defvar fontaine-presets)
(defvar fontaine-preset-history)

(defvar mixed-pitch-mode)

(defvar-local my/viewport-prompt-face-cookie nil
  "Remapping cookie for the echoed viewport prompt.")

;;;###autoload
(defun my/viewport-prompt-variable-pitch ()
  "Let viewport prompts follow prose without changing documentation faces."
  (when my/viewport-prompt-face-cookie
    (face-remap-remove-relative my/viewport-prompt-face-cookie)
    (setq my/viewport-prompt-face-cookie nil))
  (when (and mixed-pitch-mode
             (derived-mode-p 'agent-shell-viewport-view-mode))
    ;; Override only the family inherited from mixed-pitch's doc-face remap.
    ;; Keep the prompt's original colour/slant, and recompute on font refresh.
    (setq my/viewport-prompt-face-cookie
          (face-remap-add-relative
           'agent-shell-viewport-prompt
           :family (face-attribute 'variable-pitch :family)))))

;;;###autoload
(defun my/refresh-mixed-pitch-mode ()
  "Refresh mixed-pitch-mode in all buffers where it's active.
Do nothing before mixed-pitch has loaded."
  (dolist (buf (buffer-list))
    (with-current-buffer buf
      (when (bound-and-true-p mixed-pitch-mode)
        (mixed-pitch-mode -1)
        (mixed-pitch-mode 1)))))

;;;###autoload
(defun my/doric-theme-preload (theme)
  "Load Doric THEME definitions without enabling the theme.

Requiring `doric-themes' only loads the package library, not each individual
theme definition.  `auto-dark' preloads `auto-dark-themes' with `load-theme',
but the first such call for a Doric theme can fail with an `Unknown theme'
error.  Evaluate the theme's package source once and retry to register it."
  (condition-case err
      (load-theme theme :no-confirm :no-enable)
    (error
     (let* ((library (locate-library "doric-themes"))
            (source (and library
                         (expand-file-name
                          (format "%s-theme.el" theme)
                          (file-name-directory library)))))
       (if (and source (file-exists-p source))
           (progn
             (load source nil t)
             (load-theme theme :no-confirm :no-enable))
         (signal (car err) (cdr err)))))))

(defun my/auto-dark--read-doric-theme (prompt themes current)
  "Preview and read a Doric theme from THEMES with PROMPT and CURRENT default."
  (let* ((available (custom-available-themes))
         (candidates
          (sort (mapcar #'symbol-name
                        (seq-filter (lambda (theme) (memq theme available))
                                    themes))
                #'string-lessp))
         (default (and current (symbol-name current))))
    (consult--read
     candidates
     :prompt (format-prompt prompt default)
     :require-match t
     :category 'theme
     :sort nil
     :default default
     :lookup (lambda (selected &rest _) (and selected (intern selected)))
     :state (lambda (action theme)
              (when (and theme (memq action '(preview return)))
                ;; Doric definitions need registering before Consult loads them.
                (my/doric-theme-preload theme)
                (consult-theme theme))))))

;;;###autoload
(defun my/auto-dark-select-themes ()
  "Preview and select a light and dark Doric theme for this session only.
Pause `auto-dark-mode' while prompting, light first.  Commit the pair only
after both prompts complete, then resume automatic switching if previously
enabled.  On cancellation or error, restore the original pair and themes.
If automatic switching was disabled, leave the original themes enabled."
  (interactive)
  (require 'consult)
  (let ((resume auto-dark-mode)
        (original-pair auto-dark-themes)
        (original-themes (copy-sequence custom-enabled-themes))
        (original-background frame-background-mode)
        committed)
    (unwind-protect
        (progn
          (when resume (auto-dark-mode -1))
          (let* ((light (my/auto-dark--read-doric-theme
                         "Light Doric theme" doric-themes-light-themes
                         (car (cadr auto-dark-themes))))
                 (dark (my/auto-dark--read-doric-theme
                        "Dark Doric theme" doric-themes-dark-themes
                        (caar auto-dark-themes))))
            (mapc #'my/doric-theme-preload (list light dark))
            (setopt auto-dark-themes (list (list dark) (list light))))
          (setq committed t))
      (unless committed (set-default 'auto-dark-themes original-pair))
      (unwind-protect
          (when resume (auto-dark-mode 1))
        ;; Resuming can apply the OS appearance; cancellation must still restore
        ;; the exact starting theme stack, including any manual override.
        (unless (and committed resume)
          (mapc #'disable-theme custom-enabled-themes)
          (mapc #'enable-theme (reverse original-themes))
          (setq frame-background-mode original-background)
          (mapc #'frame-set-background-mode (frame-list)))))))

;;;###autoload
(defun my/fontaine-setup-frame (&optional frame)
  "Enable Fontaine only for graphical FRAMEs."
  (let ((frame (or frame (selected-frame))))
    (when (display-graphic-p frame)
      (with-selected-frame frame
        (fontaine-mode 1)
        (let ((preset (fontaine-restore-latest-preset)))
          (fontaine-set-preset
           (if (assq preset fontaine-presets)
               preset
             'default)))))))

(defun my/ui--fontaine-preview-families (preset)
  "Resolve PRESET's default, fixed-pitch and prose families.
Match Fontaine's single named inheritance layer, followed by the t
preset (or generic families when t is absent).  Explicit nil values
mask inherited values, just as they do in Fontaine.  A face without
a configured family uses its current family."
  (let* ((own (alist-get preset fontaine-presets))
         (properties
          (append own
                  (alist-get (plist-get own :inherit) fontaine-presets)
                  (or (alist-get t fontaine-presets)
                      '(:default-family "Monospace"
                        :fixed-pitch-family "Monospace"
                        :variable-pitch-family "Sans"))))
         (default (or (plist-get properties :default-family)
                      (face-attribute 'default :family nil t))))
    (list default
          (or (plist-get properties :fixed-pitch-family) default)
          (or (plist-get properties :variable-pitch-family)
              (face-attribute 'variable-pitch :family nil t)))))

(defun my/ui--fontaine-preview-apply (button)
  "Apply BUTTON's Fontaine preset without leaving the specimen buffer."
  (let ((preset (button-get button 'my/ui-preset)))
    ;; Fontaine persists prompt history, not `fontaine-current-preset'.
    ;; Buttons bypass the prompt, so record the choice before its save hook.
    (add-to-history 'fontaine-preset-history (symbol-name preset))
    (fontaine-set-preset preset)))

(define-derived-mode my/ui--fontaine-preview-mode special-mode "Fontaine Preview"
  "Compare Fontaine families independently of the active preset."
  (button-mode 1)
  (setq-local revert-buffer-function #'my/ui--fontaine-preview-render)
  (setq-local truncate-lines t)
  ;; These are explicit specimens, not prose following the active preset.
  (setq-local face-remapping-alist nil))

(defun my/ui--fontaine-preview-render (&rest _)
  "Render current Fontaine presets; also serve as the revert function."
  (require 'fontaine)
  (let ((inhibit-read-only t)
        (position (point))
        ;; Query once per explicit refresh, not once per sample or redisplay.
        (available (mapcar #'downcase (font-family-list))))
    (erase-buffer)
    (insert "FONTAINE PRESETS\n\n"
            "TAB: next preset button; RET: apply; g: refresh; q: return.\n"
            "Uniform 13pt, normal-width samples in regular, italic and bold.\n"
            "Preset sizes and style-face overrides are not simulated.\n"
            "Missing families are flagged, not rendered using a fallback.\n\n")
    (dolist (preset fontaine-presets)
      (unless (eq (car preset) t)
        (let ((families (my/ui--fontaine-preview-families (car preset))))
          (insert-text-button (symbol-name (car preset))
                              'my/ui-preset (car preset)
                              'action #'my/ui--fontaine-preview-apply
                              'follow-link t)
          (insert (format "\nDefault family: %s\n" (car families)))
          (dolist (entry (list (cons "Fixed pitch" (cadr families))
                              (cons "Variable pitch" (caddr families))))
            (let* ((family (cdr entry))
                   (present (or (member (downcase family) available)
                                ;; Fontconfig aliases need not be enumerated.
                                (member (downcase family)
                                        '("monospace" "sans" "sans-serif" "serif")))))
              (insert (format "%s: %s%s\n" (car entry) family
                              (if present "" " [NOT AVAILABLE]")))
              (when present
                (dolist (style '(regular italic bold))
                  (insert
                   (propertize
                    (format "  %-7s a ag gq il1 IIl| 0OQ 0123456789 {} [] () -> => !=\n"
                            style)
                    'face (list :family family :height 130 :width 'normal
                                :weight (if (eq style 'bold) 'bold 'normal)
                                :slant (if (eq style 'italic) 'italic 'normal))))))))
          (insert "\n"))))
    (goto-char (min position (point-max)))
    (set-buffer-modified-p nil)))

;;;###autoload
(defun my/fontaine-preview-presets ()
  "Show a specimen buffer generated from `fontaine-presets'.
Resolve named inheritance and shared defaults without changing the
active preset.  Show fixed-pitch and variable-pitch families at a
uniform size, width and set of styles, flagging unavailable families.
Use RET on a preset button to apply it, g to refresh, and q to quit.
This is generated rich text: saving it as plain text loses its faces
and buttons.  Run this command again to recreate it."
  (interactive)
  (require 'fontaine)
  (unless (display-graphic-p)
    (user-error "Font specimens require a graphical Emacs frame"))
  (let ((buffer (get-buffer-create "*Fontaine presets*")))
    (with-current-buffer buffer
      (unless (eq major-mode 'my/ui--fontaine-preview-mode)
        (unless (and (= (buffer-size) 0) (not buffer-file-name))
          (user-error "Buffer %s is already in use" (buffer-name)))
        (my/ui--fontaine-preview-mode))
      (my/ui--fontaine-preview-render))
    (pop-to-buffer buffer)))

(defvar-local my/centred-buffer-saved-wrap nil
  "Original visual-line mode and local wrapping settings while centred.")

;;;###autoload
(defun my/centred-buffer-wrap ()
  "Use quiet word wrapping while visual-fill-column-mode is active."
  (if (bound-and-true-p visual-fill-column-mode)
      (unless my/centred-buffer-saved-wrap
        (setq my/centred-buffer-saved-wrap
              (cons visual-line-mode
                    (mapcar (lambda (symbol)
                              (list symbol (local-variable-p symbol)
                                    (symbol-value symbol)))
                            '(line-move-visual truncate-lines
                              truncate-partial-width-windows word-wrap
                              fringe-indicator-alist))))
        (let ((visual-line-fringe-indicators '(nil nil)))
          (visual-line-mode 1)))
    (when my/centred-buffer-saved-wrap
      (visual-line-mode (if (car my/centred-buffer-saved-wrap) 1 -1))
      ;; An already active visual-line-mode has its own earlier baseline.
      ;; Restore the settings at centring entry without replacing that baseline.
      (dolist (entry (cdr my/centred-buffer-saved-wrap))
        (if (nth 1 entry)
            (set (make-local-variable (car entry)) (nth 2 entry))
          (kill-local-variable (car entry))))
      (setq my/centred-buffer-saved-wrap nil))))

;;;###autoload
(defun my/writeroom-exit-on-kill ()
  "Leave Writeroom normally so killing its buffer restores the layout."
  (when (bound-and-true-p writeroom-mode)
    (writeroom-mode -1)))

(provide 'my-ui)
;;; my-ui.el ends here