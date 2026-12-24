;;; my-project-worktree.el --- Create Git worktrees from project.el -*- lexical-binding: t -*-

;;; Commentary:

;; Public functions:
;;   - my/project-worktree-add — create a worktree from a chosen ref.

;;; Code:

(require 'project)
(require 'seq)
(require 'subr-x)

(defcustom my/project-worktree-root "~/worktrees/"
  "Worktree directory on the same host as the selected project."
  :type 'directory
  :group 'project)

(defcustom my/project-worktree-rpc-timeout 180
  "Minimum TRAMP-RPC timeout in seconds for worktree fetches and checkouts."
  :type 'natnum
  :group 'project)

(defvar tramp-rpc-call-timeout)

(defun my/project-worktree--git-result (&rest args)
  "Run Git with ARGS in `default-directory'; return (STATUS . OUTPUT)."
  (with-temp-buffer
    (let ((status (apply #'process-file "git" nil (list (current-buffer) t) nil args)))
      (cons status (string-trim (buffer-string))))))

(defun my/project-worktree--git (&rest args)
  "Run Git with ARGS, reporting failures with Git's output."
  (pcase-let ((`(,status . ,output) (apply #'my/project-worktree--git-result args)))
    (unless (eq status 0)
      (user-error "Git %s failed (%s): %s" (car args) status output))
    output))

(defun my/project-worktree--git-long (action &rest args)
  "Report ACTION and run Git with ARGS, allowing longer RPC calls."
  (message "%s…" action)
  (condition-case err
      (if (and (equal (file-remote-p default-directory 'method) "rpc")
               (boundp 'tramp-rpc-call-timeout))
          (let ((tramp-rpc-call-timeout
                 (max tramp-rpc-call-timeout my/project-worktree-rpc-timeout)))
            (apply #'my/project-worktree--git args))
        (apply #'my/project-worktree--git args))
    (remote-file-error
     (user-error "%s failed: %s" action (error-message-string err)))))

(defun my/project-worktree--default-base ()
  "Return the branch named by origin/HEAD, if it is known locally."
  (pcase-let ((`(,status . ,ref)
               (my/project-worktree--git-result "symbolic-ref" "--quiet" "refs/remotes/origin/HEAD")))
    (when (and (eq status 0) (string-prefix-p "refs/remotes/origin/" ref))
      (string-remove-prefix "refs/remotes/" ref))))

(defun my/project-worktree--resolve-base (base)
  "Fetch a remote BASE or resolve a local BASE to a commit.
Use refs/heads/ to disambiguate local branches named after a remote."
  (let* ((short (string-remove-prefix "refs/remotes/" base))
         (remotes (split-string (my/project-worktree--git "remote") "\n" t))
         (remote (unless (string-prefix-p "refs/heads/" base)
                   (seq-find (lambda (name) (string-prefix-p (concat name "/") short))
                             (sort remotes (lambda (a b) (> (length a) (length b))))))))
    (cond
     (remote
      (let ((branch (substring short (1+ (length remote)))))
        (setq base (concat "refs/remotes/" short))
        (my/project-worktree--git "check-ref-format" (concat "refs/heads/" branch))
        (my/project-worktree--git-long
         (format "Fetching %s/%s" remote branch)
         "fetch" "--no-auto-maintenance" "--no-tags" "--" remote
         (format "+refs/heads/%s:%s" branch base))))
     ((string-prefix-p "refs/heads/" base))
     ((string-prefix-p "refs/" base)
      (user-error "Use a local branch or a configured remote branch: %s" base))
     (t (setq base (concat "refs/heads/" base))))
    (my/project-worktree--git "check-ref-format" base)
    (my/project-worktree--git "rev-parse" "--verify" "--end-of-options" (concat base "^{commit}"))))

(defun my/project-worktree--base36 (number)
  "Encode nonnegative integer NUMBER in base 36."
  (let ((digits "0123456789abcdefghijklmnopqrstuvwxyz")
        result)
    (while (> number 0)
      (push (aref digits (% number 36)) result)
      (setq number (/ number 36)))
    (if result (apply #'string result) "0")))

(defun my/project-worktree--destination ()
  "Return a fresh (BRANCH . DIRECTORY) for the current repository."
  (let* ((common (directory-file-name
                  (my/project-worktree--git "rev-parse" "--path-format=absolute" "--git-common-dir")))
         (name (file-name-nondirectory common))
         (repo (if (equal name ".git")
                   (file-name-nondirectory (directory-file-name (file-name-directory common)))
                 (string-remove-suffix ".git" name)))
         (root (expand-file-name (concat (file-remote-p default-directory) my/project-worktree-root) "/"))
         (parent (file-name-concat root repo))
         (stem (concat "jamesl-" (my/project-worktree--base36
                                  (time-convert (current-time) 'integer))))
         (number 0)
         branch directory available)
    (while (not available)
      (setq branch (if (zerop number) stem (format "%s-%d" stem number))
            directory (file-name-concat parent branch))
      (let ((status (car (my/project-worktree--git-result
                         "show-ref" "--verify" "--quiet" (concat "refs/heads/" branch)))))
        (unless (memq status '(0 1))
          (user-error "Cannot check availability of branch %s (%s)" branch status))
        (setq available (and (= status 1) (not (file-exists-p directory))
                             (not (file-symlink-p directory)))))
      (setq number (1+ number)))
    (cons branch directory)))

;;;###autoload
(defun my/project-worktree-add ()
  "Create a worktree for the selected Git project and return its directory."
  (let* ((default-directory (project-root (project-current t)))
         (_ (unless (equal (my/project-worktree--git "rev-parse" "--is-inside-work-tree") "true")
              (user-error "Not a Git checkout: %s" default-directory)))
         (default (or (my/project-worktree--default-base)
                      (and (eq 0 (car (my/project-worktree--git-result
                                       "show-ref" "--verify" "--quiet" "refs/heads/main")))
                           "main")))
         (prompt (if default
                     (format-prompt "Base branch" default)
                   "Base branch (no default; enter a branch name): "))
         (base (read-string prompt nil nil default)))
    (when (string-empty-p base)
      (user-error "Choose a base branch"))
    (let ((commit (my/project-worktree--resolve-base base)))
      (pcase-let ((`(,branch . ,directory) (my/project-worktree--destination)))
        (my/project-worktree--git-long
         (format "Creating worktree %s" branch)
         "worktree" "add" "--no-track" "-b" branch "--"
         (file-local-name directory) commit)
        (file-name-as-directory directory)))))

(provide 'my-project-worktree)
;;; my-project-worktree.el ends here