;;; my-project-worktree-tests.el --- Project worktree integration tests -*- lexical-binding: t -*-

(require 'cl-lib)
(require 'ert)
(require 'agent-shell)
(require 'beframe)
(require 'my-emacs-git)
(require 'my-project-frames)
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
          (project-list-exclude (list (concat "\\`" (regexp-quote my/project-worktree-root))))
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
    ;; The remote has advanced since cloning, and local main is also available.
    (my/project-worktree-test--git checkout "branch" "main")
    (let ((old (my/project-worktree-test--git checkout "rev-parse" "HEAD")))
      (my/project-worktree-test--git origin "commit" "--allow-empty" "-m" "new upstream")
      ;; Use the native switch menu and the worktree submenu, then take the
      ;; default base. Record frame routing without creating a GUI frame.
      (let (frames)
        (cl-letf (((symbol-function 'read-key-sequence)
                   (lambda (&rest _)
                     (if (eq overriding-terminal-local-map my/project-frames--worktree-map)
                         "d"
                       (should (eq (lookup-key overriding-local-map "w")
                                   #'my/project-worktree-create))
                       "w")))
                  ((symbol-function 'read-string)
                   (lambda (prompt _initial _history default)
                     (should (equal prompt (format-prompt "Base branch" "origin/stable")))
                     (should (equal default "origin/stable"))
                     default))
                  ((symbol-function 'my/project-frames--select)
                   (lambda (directory reuse-startup)
                     (should reuse-startup)
                     (push directory frames))))
          (my/project-switch-in-frame checkout))
        (should (equal frames (list default-directory))))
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
      ;; Dired works in the new project without adding it to the picker.
      (should (equal (project-root (project-current)) default-directory))
      (should (equal (project-known-project-roots) (list checkout)))
      (should-not (lookup-key project-prefix-map "w")))))

(ert-deftest my/project-worktree-limits-long-timeout-to-rpc-git-operations ()
  (require 'tramp-rpc)
  (let ((tramp-rpc-call-timeout 30)
        (my/project-worktree-rpc-timeout 180)
        (default-directory "/rpc:example.invalid:/checkout/")
        calls)
    ;; Record the timeout and arguments Git receives without opening a connection.
    (cl-letf (((symbol-function 'my/project-worktree--git-result)
               (lambda (&rest args)
                 (push (cons tramp-rpc-call-timeout args) calls)
                 (cons 0 (pcase (car args)
                           ("remote" "origin")
                           ("rev-parse" "commit")
                           (_ ""))))))
      ;; Fetch the selected base, check it out, and compare with ordinary SSH.
      (should (equal (my/project-worktree--resolve-base "origin/main") "commit"))
      (my/project-worktree--git-long "Creating worktree" "worktree" "add")
      (let ((default-directory "/sshx:example.invalid:/checkout/"))
        (my/project-worktree--git-long "Creating worktree" "worktree" "add"))
      ;; Only the RPC fetch and checkout get extra time. Fetch still targets
      ;; the selected branch and leaves automatic maintenance to the host.
      (should (equal (reverse calls)
                     '((30 "remote")
                       (30 "check-ref-format" "refs/heads/main")
                       (180 "fetch" "--no-auto-maintenance" "--no-tags" "--" "origin"
                            "+refs/heads/main:refs/remotes/origin/main")
                       (30 "check-ref-format" "refs/remotes/origin/main")
                       (30 "rev-parse" "--verify" "--end-of-options" "refs/remotes/origin/main^{commit}")
                       (180 "worktree" "add")
                       (30 "worktree" "add")))))))

(ert-deftest my/project-worktree-switch-retries-a-cached-remote-miss ()
  (require 'tramp-rpc)
  (let* ((checkout "/rpc:example.invalid:/work/checkout/")
         (worktree "/rpc:example.invalid:/worktrees/checkout/new/")
         (project-list-file (make-temp-file "project-worktree-list-"))
         (project--list nil)
         (project-find-functions '(project-try-vc))
         (project-switch-commands '((my/project-worktree-create "Create worktree" ?w)))
         (vc-file-prop-obarray (obarray-make))
         (picks 0)
         (project-prompter (lambda (&rest _)
                             (should (= (cl-incf picks) 1))
                             checkout))
         frames opened)
    (unwind-protect
        (cl-letf (((symbol-function 'project-try-vc--search)
                   (lambda (directory _timeout)
                     ;; A cold RPC connection cannot serve background discovery.
                     (unless non-essential (list 'vc 'Git directory))))
                  ((symbol-function 'read-key-sequence)
                   (lambda (&rest _)
                     (if (eq overriding-terminal-local-map my/project-frames--worktree-map)
                         "d"
                       "w")))
                  ((symbol-function 'my/project-worktree-add)
                   (lambda ()
                     (should (equal (project-current) (list 'vc 'Git checkout)))
                     worktree))
                  ((symbol-function 'my/project-frames--select)
                   (lambda (directory reuse-startup)
                     (should reuse-startup)
                     (push directory frames)))
                  ((symbol-function 'project-dired)
                   (lambda ()
                     (interactive)
                     (should-not project-current-directory-override)
                     (setq opened default-directory))))
          ;; Cache the background miss, then use the two menus with one picker.
          (should-not (project-current nil checkout))
          (call-interactively #'my/project-switch-in-frame)
          (should (equal opened worktree))
          (should (= picks 1))
          (should (equal frames (list worktree))))
      (delete-file project-list-file))))

(ert-deftest my/project-worktree-reuses-the-untouched-startup-frame ()
  (my/project-worktree-test--with-repo
    ;; Start in the ordinary scratch buffer of an unassigned frame.
    (let* ((frame (selected-frame))
           (parameters (mapcar (lambda (key) (cons key (frame-parameter frame key)))
                               '(name my-project-root my-project-startup-frame beframe-scratch)))
           (initial-scratch-message nil)
           (beframe-mode t)
           (scratch (get-buffer-create "*scratch*"))
           (scratch-directory (buffer-local-value 'default-directory scratch)))
      (unwind-protect
          (progn
            (delete-other-windows)
            (switch-to-buffer scratch)
            (set-frame-parameter frame 'my-project-startup-frame t)
            ;; Take the worktree action from the project menu, then open Dired.
            (cl-letf (((symbol-function 'read-key-sequence)
                       (lambda (&rest _)
                         (if (eq overriding-terminal-local-map my/project-frames--worktree-map)
                             "d"
                           "w")))
                      ((symbol-function 'read-string) (lambda (&rest _) "stable"))
                      ((symbol-function 'make-frame)
                       (lambda (&rest _) (ert-fail "Created a second frame"))))
              (my/project-switch-in-frame checkout))
            (should (eq (selected-frame) frame))
            (should (derived-mode-p 'dired-mode))
            (should (file-in-directory-p default-directory my/project-worktree-root))
            (should (equal (frame-parameter frame 'my-project-root) default-directory))
            (should (equal (buffer-local-value 'default-directory
                                              (frame-parameter frame 'beframe-scratch))
                           default-directory))
            (should (equal (buffer-local-value 'default-directory scratch) scratch-directory)))
        (let ((project-scratch (frame-parameter frame 'beframe-scratch)))
          (modify-frame-parameters frame parameters)
          (when (and project-scratch (not (eq project-scratch (alist-get 'beframe-scratch parameters))))
            (kill-buffer project-scratch)))))))

(ert-deftest my/project-worktree-does-not-take-over-a-startup-frame-showing-another-buffer ()
  ;; A startup marker alone is not enough when a file or other buffer is open.
  (let* ((frame (selected-frame))
         (marker (frame-parameter frame 'my-project-startup-frame)))
    (unwind-protect
        (save-window-excursion
          (with-temp-buffer
            (switch-to-buffer (current-buffer))
            (set-frame-parameter frame 'my-project-startup-frame t)
            (should-not (my/project-frames--startup-frame-p frame))))
      (set-frame-parameter frame 'my-project-startup-frame marker))))

(ert-deftest my/project-worktree-agent-shell-starts-a-fresh-session-in-the-new-root ()
  (my/project-worktree-test--with-repo
    ;; Launch from the source project with the ordinary session picker enabled.
    (let ((agent-shell-session-strategy 'prompt)
          (project-current-directory-override checkout)
          frames shell-root)
      (cl-letf (((symbol-function 'read-key-sequence) (lambda (&rest _) "a"))
                ((symbol-function 'read-string) (lambda (&rest _) "stable"))
                ((symbol-function 'my/project-frames--select)
                 (lambda (directory reuse-startup)
                   (should reuse-startup)
                   (push directory frames)))
                ((symbol-function 'agent-shell-new-shell)
                 (lambda ()
                   (should-not project-current-directory-override)
                   (should (eq agent-shell-session-strategy 'new))
                   (setq shell-root (project-root (project-current))))))
        (my/project-worktree-create))
      ;; Only the new worktree gets a frame and the session override is scoped.
      (should (eq agent-shell-session-strategy 'prompt))
      (should (equal frames (list shell-root)))
      (should (file-in-directory-p shell-root my/project-worktree-root))
      (should-not (member shell-root (project-known-project-roots))))))

(ert-deftest my/agent-shell-new-session-also-works-from-an-existing-shell ()
  ;; An existing shell retains its own buffer-local session strategy.
  (let ((agent-shell-session-strategy 'prompt))
    (with-temp-buffer
      (setq-local agent-shell-session-strategy 'latest)
      (cl-letf (((symbol-function 'agent-shell-new-shell)
                 (lambda ()
                   (with-temp-buffer
                     (should (eq agent-shell-session-strategy 'new))))))
        (my/agent-shell-new-session))
      (should (eq agent-shell-session-strategy 'latest)))
    (should (eq agent-shell-session-strategy 'prompt))))

(ert-deftest my/project-worktree-cancel-leaves-no-checkout-or-frame ()
  (my/project-worktree-test--with-repo
    ;; Cancel either prompt before a checkout or frame can be created.
    (let ((project-current-directory-override checkout)
          keys)
      (cl-letf (((symbol-function 'read-key-sequence)
                 (lambda (&rest _) (or keys (signal 'quit nil))))
                ((symbol-function 'read-string) (lambda (&rest _) (signal 'quit nil)))
                ((symbol-function 'my/project-frames--select)
                 (lambda (&rest _) (ert-fail "Opened a frame"))))
        (dolist (input '(nil "a"))
          (setq keys input)
          (should (eq (condition-case nil
                          (my/project-worktree-create)
                        (quit :quit))
                      :quit))))
      (should-not (file-exists-p my/project-worktree-root)))))

(ert-deftest my/project-switch-opens-ghostel-directly-in-the-project-frame ()
  (my/project-worktree-test--with-repo
    ;; Choose Ghostel from the real switch menu without starting a terminal.
    (let (frames terminal-root)
      (cl-letf (((symbol-function 'read-key-sequence) (lambda (&rest _) "t"))
                ((symbol-function 'my/project-frames--select)
                 (lambda (directory) (push directory frames)))
                ((symbol-function 'ghostel-project)
                 (lambda (&optional arg)
                   (interactive "P")
                   (should-not arg)
                   (setq terminal-root (project-root (project-current))))))
        (my/project-switch-in-frame checkout))
      (should (equal frames (list checkout)))
      (should (equal terminal-root checkout)))))

(ert-deftest my/project-switch-routes-native-actions-to-the-project-root ()
  (my/project-worktree-test--with-repo
    ;; A project selected by a subdirectory still uses its checkout's frame.
    (let ((subdirectory (expand-file-name "subdir/" checkout))
          (project-switch-commands '((project-dired "Dired" ?D)))
          frames)
      (make-directory subdirectory)
      (cl-letf (((symbol-function 'read-key-sequence) (lambda (&rest _) "D"))
                ((symbol-function 'my/project-frames--select)
                 (lambda (directory) (push directory frames))))
        (my/project-switch-in-frame subdirectory))
      (should (equal frames (list checkout)))
      (should (derived-mode-p 'dired-mode))
      (should (equal default-directory checkout)))))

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

(ert-deftest my/project-worktree-defaults-to-local-main-without-origin-head ()
  (my/project-worktree-test--with-repo
    ;; Keep origin configured but unable to fetch, and give local main its own tip.
    (my/project-worktree-test--git checkout "switch" "-c" "main")
    (my/project-worktree-test--git checkout "commit" "--allow-empty" "-m" "local main")
    (my/project-worktree-test--git checkout "symbolic-ref" "--delete" "refs/remotes/origin/HEAD")
    (my/project-worktree-test--git checkout "remote" "set-url" "origin" "../missing")
    (let* ((project-current-directory-override checkout)
           ;; Accept the default without contacting origin.
           (directory (cl-letf (((symbol-function 'read-string)
                                  (lambda (prompt _initial _history default)
                                    (should (equal prompt (format-prompt "Base branch" "main")))
                                    (should (equal default "main"))
                                    default)))
                        (my/project-worktree-add))))
      (should (equal (my/project-worktree-test--git directory "rev-parse" "HEAD")
                     (my/project-worktree-test--git checkout "rev-parse" "main"))))))

(ert-deftest my/project-worktree-local-ref-does-not-fetch ()
  (my/project-worktree-test--with-repo
    ;; With no origin/HEAD, an explicit local ref wins even if it looks remote.
    (my/project-worktree-test--git checkout "branch" "origin/local")
    (my/project-worktree-test--git checkout "symbolic-ref" "--delete" "refs/remotes/origin/HEAD")
    (my/project-worktree-test--git checkout "remote" "set-url" "origin" "../missing")
    (let* ((project-current-directory-override checkout)
           (directory (cl-letf (((symbol-function 'read-string)
                                  (lambda (prompt _initial _history default)
                                    (should (string-match-p "no default; enter a branch name" prompt))
                                    (should-not default)
                                    "refs/heads/origin/local")))
                        (my/project-worktree-add))))
      (should (equal (my/project-worktree-test--git directory "rev-parse" "HEAD")
                     (my/project-worktree-test--git checkout "rev-parse" "refs/heads/origin/local"))))))

(ert-deftest my/project-worktree-failed-fetch-does-not-use-stale-ref ()
  (my/project-worktree-test--with-repo
    ;; Make the remote unreachable but leave the existing tracking ref intact.
    (my/project-worktree-test--git checkout "remote" "set-url" "origin" "../missing")
    (let ((project-current-directory-override checkout))
      (cl-letf (((symbol-function 'read-string) (lambda (&rest _) "origin/stable")))
        (should-error (my/project-worktree-add) :type 'user-error)))
    (should-not (file-exists-p my/project-worktree-root))
    (should (equal (my/project-worktree-test--git checkout "branch" "--list" "--format=%(refname:short)")
                   "stable"))))

(provide 'my-project-worktree-tests)
;;; my-project-worktree-tests.el ends here