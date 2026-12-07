;;; my-project-frames.el --- Route project actions to checkout frames -*- lexical-binding: t -*-

;;; Commentary:

;; Public commands:
;;   - my/project-switch-in-frame — choose an action for a project.
;;   - my/project-worktree-create — create and open a linked checkout.

;;; Code:

(require 'project)
(require 'seq)

(autoload 'my/agent-shell-new-session "my-agent-shell" nil t)
(autoload 'my/project-worktree-add "my-project-worktree")

(defvar beframe-rename-function)
(declare-function beframe-create-scratch-buffer "beframe" (frame))

(defun my/project-frames--startup-frame-p (frame)
  "Whether FRAME is an unassigned startup frame showing pristine scratch."
  (and (frame-parameter frame 'my-project-startup-frame)
       (not (frame-parameter frame 'my-project-root))
       (one-window-p t frame)
       (with-current-buffer (window-buffer (frame-selected-window frame))
         (and (eq (current-buffer) (get-buffer "*scratch*"))
              (not (buffer-modified-p))
              (not (buffer-narrowed-p))
              (equal (buffer-string)
                     (substitute-command-keys (or initial-scratch-message "")))))))

(defun my/project-frames--select (directory &optional reuse-startup)
  "Select or create the frame for the project rooted at DIRECTORY.
With REUSE-STARTUP, prefer an eligible startup frame to making a new one."
  (let* ((root (file-name-as-directory (expand-file-name directory)))
         (frame (seq-find (lambda (frame)
                           (equal root (frame-parameter frame 'my-project-root)))
                         (frame-list))))
    (unless frame
      (let ((adopt (and reuse-startup
                        (my/project-frames--startup-frame-p (selected-frame))))
            (parameters `((my-project-root . ,root)
                          (name . ,(abbreviate-file-name root)))))
        (if adopt
            (progn
              (setq frame (selected-frame))
              (modify-frame-parameters frame parameters)
              (when (bound-and-true-p beframe-mode)
                (beframe-create-scratch-buffer frame)))
          (let ((beframe-rename-function nil))
            (setq frame (make-frame parameters))))
        (when-let* ((scratch (frame-parameter frame 'beframe-scratch)))
          (with-current-buffer scratch
            (setq default-directory root))
          (set-window-buffer (frame-selected-window frame) scratch)
          (unless adopt
            (set-frame-parameter frame 'buffer-list (list scratch))))))
    (select-frame-set-input-focus frame)))

(defvar-keymap my/project-frames--worktree-map
  :doc "Actions to take after creating a project worktree."
  "a" #'my/agent-shell-new-session
  "d" #'project-dired)

;;;###autoload
(defun my/project-worktree-create ()
  "Create a worktree, then start a fresh agent session or open Dired there."
  (interactive)
  (let* ((keys (let ((overriding-terminal-local-map my/project-frames--worktree-map))
                 (read-key-sequence "Create worktree: [a] Agent shell  [d] Dired")))
         (command (lookup-key my/project-frames--worktree-map keys)))
    (unless (commandp command)
      (user-error "Choose a worktree action: a or d"))
    (let ((directory (my/project-worktree-add)))
      (my/project-frames--select directory t)
      (let ((default-directory directory)
            (project-current-directory-override nil))
        (call-interactively command)))))

;;;###autoload
(defun my/project-switch-in-frame (directory)
  "Pick a project action and run it in the frame for DIRECTORY."
  (interactive (list (funcall project-prompter)))
  ;; A background lookup on a disconnected TRAMP host can cache a miss.
  ;; Retry explicitly, without letting project.el prompt for another directory.
  (let ((project-current-directory-override directory)
        (project-vc-cache-timeout (if (file-remote-p directory) 0 project-vc-cache-timeout)))
    (setq directory (project-root (project-current t))))
  ;; Resolve the native menu before creating a frame. A worktree action
  ;; starts from the source checkout but only opens the destination frame.
  (let ((command (if (symbolp project-switch-commands)
                     project-switch-commands
                   (project--switch-project-command directory))))
    (unless (eq command #'my/project-worktree-create)
      (my/project-frames--select directory))
    (let ((default-directory directory)
          (project-current-directory-override directory))
      (call-interactively command))))

(provide 'my-project-frames)
;;; my-project-frames.el ends here