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

(defun my/project-frames--select (directory)
  "Select or create the frame for the project rooted at DIRECTORY."
  (let* ((root (file-name-as-directory (expand-file-name directory)))
         (frame (seq-find (lambda (frame)
                           (equal root (frame-parameter frame 'my-project-root)))
                         (frame-list))))
    (unless frame
      (let ((beframe-rename-function nil))
        (setq frame (make-frame `((my-project-root . ,root)
                                  (name . ,(abbreviate-file-name root))))))
      (when-let* ((scratch (frame-parameter frame 'beframe-scratch)))
        (with-current-buffer scratch
          (setq default-directory root))
        (set-window-buffer (frame-selected-window frame) scratch)
        (set-frame-parameter frame 'buffer-list (list scratch))))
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
      (my/project-frames--select directory)
      (let ((default-directory directory)
            (project-current-directory-override nil))
        (project-remember-project (project-current nil directory))
        (call-interactively command)))))

;;;###autoload
(defun my/project-switch-in-frame (directory)
  "Pick a project action and run it in the frame for DIRECTORY."
  (interactive (list (funcall project-prompter)))
  ;; Resolve the native menu before creating a frame. A worktree action
  ;; starts from the source checkout but only opens the destination frame.
  (let* ((project (project-current nil directory))
         (directory (if project (project-root project) directory))
         (project-switch-commands
          (if (symbolp project-switch-commands)
              project-switch-commands
            (project--switch-project-command directory))))
    (unless (eq project-switch-commands #'my/project-worktree-create)
      (my/project-frames--select directory))
    (project-switch-project directory)))

(provide 'my-project-frames)
;;; my-project-frames.el ends here