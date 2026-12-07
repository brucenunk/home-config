;;; my-modeline.el --- Mode line formatting and repository context -*- lexical-binding: t -*-

;; Author: James Lee
;; URL: https://github.com/brucenunk/home-config
;; Package-Requires: ((emacs "30.1"))

;;; Commentary:

;; Mode line helpers for the configuration in my-emacs.org.
;; Public functions:
;;   - my/modeline-status
;;   - my/modeline-buffer-name
;;   - my/modeline-details-p
;;   - my/modeline-repository-refresh
;;   - my/modeline-context
;;   - my/modeline-diagnostics
;;   - my/modeline-info

;;; Code:

(require 'subr-x)

(declare-function vc-git-root "vc-git" (file))

(defvar vc-mode)

(defvar display-time-string)

(defvar-local my/modeline--repository nil
  "A (DIRECTORY . NAME) cache for the mode line's Git repository label.")

;;;###autoload
(defun my/modeline-status ()
  "Return a quiet read-only marker and exceptional editing states."
  (concat
   (when buffer-read-only
     (propertize " RO " 'face 'shadow 'help-echo "Read-only buffer"))
   (when (file-remote-p default-directory) " Remote ")
   (when (buffer-narrowed-p) " Narrow ")
   (when defining-kbd-macro " Recording ")))

;;;###autoload
(defun my/modeline-buffer-name ()
  "Identify the buffer, leaving room for state markers and the clock.
Use the window being redisplayed, not the globally selected window."
  (let* ((width (window-total-width))
         (details (format-mode-line (list (my/modeline-context)
                                         (my/modeline-info))))
         (budget (max 4 (min (/ width 2)
                            (- width (string-width (my/modeline-status))
                               (string-width details) 4))))
         (face (if (mode-line-window-selected-p) 'mode-line-buffer-id 'shadow)))
    ;; Eval results are mode-line constructs too: quote literal percent signs.
    (propertize (string-replace "%" "%%"
                                (truncate-string-to-width
                                 (buffer-name) budget nil nil "…"))
                'face (if (and buffer-file-name (buffer-modified-p))
                          (list 'italic face)
                        face)
                'help-echo (or buffer-file-name (buffer-name))
                'mouse-face 'mode-line-highlight
                'local-map mode-line-buffer-identification-keymap)))

;;;###autoload
(defun my/modeline-details-p (minimum-width)
  "Whether secondary details fit in the active window at MINIMUM-WIDTH."
  (and (mode-line-window-selected-p)
       (>= (- (window-total-width) (string-width (my/modeline-status)))
           minimum-width)))

;;;###autoload
(defun my/modeline-repository-refresh ()
  "Cache the selected buffer's local Git repository name outside redisplay."
  (unless (or (minibufferp) (equal (car my/modeline--repository) default-directory))
    (setq my/modeline--repository
          (cons default-directory
                (unless (file-remote-p default-directory)
                  (require 'vc-git)
                  (when-let* ((root (vc-git-root default-directory)))
                    (my/modeline--repository-name root)))))
    (force-mode-line-update)))

(defun my/modeline--repository-name (root)
  "Return the main checkout name for local Git ROOT, even in a worktree."
  (let* ((git-dir (expand-file-name ".git" root))
         (common (unless (file-directory-p git-dir)
                   (let ((default-directory root))
                     (ignore-errors
                       (car (process-lines "git" "rev-parse"
                                           "--path-format=absolute" "--git-common-dir"))))))
         (common (and common (directory-file-name common)))
         (name (and common (file-name-nondirectory common))))
    (cond
     ((not name) (file-name-nondirectory (directory-file-name root)))
     ((member name '(".git" ".bare" "master.git"))
      (file-name-nondirectory (directory-file-name (file-name-directory common))))
     (t (string-remove-suffix ".git" name)))))

;;;###autoload
(defun my/modeline-context ()
  "Return separated mode, process, repository and VC details for this window.
Reserve space for the clock and buffer identity before shortening Git details."
  (let* ((show-details (my/modeline-details-p 70))
         (mode (when show-details
                 (truncate-string-to-width
                  (if (eq major-mode 'emacs-lisp-mode)
                      "Emacs Lisp"
                    (format-mode-line 'mode-name))
                  (/ (window-total-width) 3) nil nil "…")))
         (repo (when (and show-details (equal default-directory (car my/modeline--repository)))
                 (cdr my/modeline--repository)))
         (branch (when (and show-details vc-mode)
                   (string-trim (format-mode-line 'vc-mode))))
         (git (if (and repo branch (not (string-empty-p branch)))
                  (concat repo " · " branch)
                (or repo branch)))
         (git-width
          (- (window-total-width)
             (string-width (my/modeline-status))
             (min (string-width (buffer-name)) (/ (window-total-width) 3))
             (string-width (format-mode-line (my/modeline-info)))
             (string-width (format-mode-line 'mode-line-process))
             (if mode (+ 5 (string-width mode)) 0)
             ;; Leading spacing plus room for alignment and padding.
             10)))
    (list
     ""
     (when mode (list "  ·  " (string-replace "%" "%%" mode)))
     ;; Process status remains visible even when secondary details are hidden.
     'mode-line-process
     (when (and git (not (string-empty-p git)) (> git-width 8))
       (list "  ·  "
             (string-replace "%" "%%"
                             (truncate-string-to-width git git-width
                                                       nil nil "…")))))))

;;;###autoload
(defun my/modeline-diagnostics ()
  "Label non-zero native Flymake counters, retaining their faces and actions."
  (when (bound-and-true-p flymake-mode)
    (let ((exception (string-trim (format-mode-line 'flymake-mode-line-exception)))
          fields)
      (unless (string-empty-p exception) (push exception fields))
      (dolist (entry '((flymake-mode-line-error-counter . "error")
                       (flymake-mode-line-warning-counter . "warning")
                       (flymake-mode-line-note-counter . "info")))
        (let* ((counter (string-trim (format-mode-line (car entry))))
               (count (string-to-number counter)))
          (when (> count 0)
            (push (apply #'propertize
                         (format "%s %s%s" counter (cdr entry)
                                 (if (or (= count 1) (string= (cdr entry) "info"))
                                     "" "s"))
                         (text-properties-at 0 counter))
                  fields))))
      (string-join (nreverse fields) ", "))))

;;;###autoload
(defun my/modeline-info ()
  "Return separated native diagnostics and clock, only in the active window."
  (when (mode-line-window-selected-p)
    (let ((diagnostics
           (when (my/modeline-details-p 80)
             (my/modeline-diagnostics))))
      (list
       ""
       (when (and diagnostics (not (string-empty-p (string-trim diagnostics))))
         (list (string-replace "%" "%%" diagnostics) "  ·  "))
       display-time-string " "))))

(provide 'my-modeline)
;;; my-modeline.el ends here