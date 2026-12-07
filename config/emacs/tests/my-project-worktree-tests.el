;;; my-project-worktree-tests.el --- Project worktree integration tests -*- lexical-binding: t -*-

(require 'cl-lib)
(require 'ert)
(require 'my-emacs-git)
(require 'my-project-worktree)

(defun my/project-worktree-test--git (directory &rest args)
  (let ((default-directory (file-name-as-directory directory)))
    (with-temp-buffer
      (unless (eq (apply #'call-process "git" nil t nil
                         "-c" "user.email=test@example.invalid" "-c" "user.name=Test" args)
                  0)
        (error "Fixture Git %S failed: %s" args (buffer-string)))
      (string-trim (buffer-string)))))

(defmacro my/project-worktree-test--with-repo (&rest body)
  (declare (indent 0))
  `(let* ((root (file-name-as-directory (make-temp-file "project-worktree-test-" t)))
          (checkout (expand-file-name "checkout/" root))
          (origin (expand-file-name "origin/" root))
          (my/project-worktree-root (expand-file-name "worktrees/" root))
          (project-list-file (expand-file-name "projects" root))
          (project--list nil)
          (default-directory root)
          (process-environment (copy-sequence process-environment)))
     (unwind-protect
         (save-window-excursion
           (setenv "GIT_CONFIG_NOSYSTEM" "1")
           (setenv "GIT_CONFIG_GLOBAL" null-device)
           (make-directory origin)
           (my/project-worktree-test--git origin "init" "-q" "--initial-branch=stable")
           (my/project-worktree-test--git origin "commit" "--allow-empty" "-m" "initial")
           (my/project-worktree-test--git root "clone" origin checkout)
           ,@body)
       (dolist (buffer (buffer-list))
         (with-current-buffer buffer
           (when (and (derived-mode-p 'dired-mode)
                      (string-prefix-p root default-directory))
             (kill-buffer buffer))))
       (delete-directory root t))))

(ert-deftest my/project-worktree-switch-fetches-default-and-opens-dired ()
  (my/project-worktree-test--with-repo
    ;; The remote has advanced since the project was cloned.
    (let ((old (my/project-worktree-test--git checkout "rev-parse" "HEAD")))
      (my/project-worktree-test--git origin "commit" "--allow-empty" "-m" "new upstream")
      ;; Select the project via the real switch menu and accept its default.
      (cl-letf (((symbol-function 'read-key-sequence)
                 (lambda (&rest _)
                   (should (eq (lookup-key overriding-local-map "w") #'my/project-worktree-create))
                   "w"))
                ((symbol-function 'read-string)
                 (lambda (_prompt _initial _history default)
                   (should (equal default "origin/stable"))
                   default)))
        (project-switch-project checkout))
      (should (derived-mode-p 'dired-mode))
      (should (equal (file-name-directory (directory-file-name default-directory))
                     (expand-file-name "checkout/" my/project-worktree-root)))
      ;; The new directory and branch share the generated name.
      (let ((name (file-name-nondirectory (directory-file-name default-directory))))
        (should (string-match-p "\\`jamesl-[0-9a-z]\\{6,7\\}\\'" name))
        (should (equal (my/project-worktree-test--git default-directory "branch" "--show-current")
                       name)))
      (should (equal (my/project-worktree-test--git default-directory "rev-parse" "HEAD")
                     (my/project-worktree-test--git origin "rev-parse" "HEAD")))
      (should (equal old (my/project-worktree-test--git checkout "rev-parse" "HEAD")))
      (should-not (eq (lookup-key project-prefix-map "w") #'my/project-worktree-create)))))

(ert-deftest my/project-worktree-short-name-skips-existing-branch-and-path ()
  (my/project-worktree-test--with-repo
    ;; At 36 seconds the timestamp is "10"; occupy its branch and the next path.
    (let ((default-directory checkout)
          (parent (expand-file-name "checkout/" my/project-worktree-root)))
      (my/project-worktree-test--git checkout "branch" "jamesl-10")
      (make-directory (expand-file-name "jamesl-10-1" parent) t)
      (cl-letf (((symbol-function 'current-time) (lambda () 36)))
        (should (equal (my/project-worktree--destination)
                       (cons "jamesl-10-2" (expand-file-name "jamesl-10-2" parent))))))))

(ert-deftest my/project-worktree-local-ref-does-not-fetch ()
  (my/project-worktree-test--with-repo
    ;; With no origin/HEAD, an explicit local ref wins even if it looks remote.
    (my/project-worktree-test--git checkout "branch" "origin/local")
    (my/project-worktree-test--git checkout "symbolic-ref" "--delete" "refs/remotes/origin/HEAD")
    (my/project-worktree-test--git checkout "remote" "set-url" "origin" "../missing")
    (let ((project-current-directory-override checkout))
      (cl-letf (((symbol-function 'read-string)
                 (lambda (_prompt _initial _history default)
                   (should-not default)
                   "refs/heads/origin/local")))
        (my/project-worktree-create)))
    (should (derived-mode-p 'dired-mode))
    (should (equal (my/project-worktree-test--git default-directory "rev-parse" "HEAD")
                   (my/project-worktree-test--git checkout "rev-parse" "refs/heads/origin/local")))))

(ert-deftest my/project-worktree-failed-fetch-does-not-use-stale-ref ()
  (my/project-worktree-test--with-repo
    ;; Make the remote unreachable but leave the existing tracking ref intact.
    (my/project-worktree-test--git checkout "remote" "set-url" "origin" "../missing")
    (let ((project-current-directory-override checkout))
      (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "origin/stable")))
        (should-error (my/project-worktree-create) :type 'user-error)))
    (should-not (file-exists-p my/project-worktree-root))
    (should (equal (my/project-worktree-test--git checkout "branch" "--list" "--format=%(refname:short)")
                   "stable"))))

(provide 'my-project-worktree-tests)
;;; my-project-worktree-tests.el ends here