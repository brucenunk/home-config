;;; my-languages.el --- Language tooling helpers -*- lexical-binding: t -*-

;; Author: James Lee
;; URL: https://github.com/brucenunk/home-config
;; Version: 0.1.0
;; Package-Requires: ((emacs "30.1"))

;;; Commentary:

;; Implementation for the configuration in my-emacs.org.
;; Public functions/commands:
;;   - my/bazel-ts-setup
;;   - my/eglot-before-save-hook
;;   - my/eglot-ensure-if-server-available
;;   - my/jdtls-command
;;   - my/jdtls-ensure
;;   - my/jdtls-project

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'xdg)

(declare-function project-root "project")

(defun my/jdtls-maven-root (directory)
  "Return the Git worktree root for DIRECTORY if it contains a POM."
  (when-let* ((root (locate-dominating-file directory ".git")))
    (when (file-regular-p (expand-file-name "pom.xml" root))
      root)))

(defun my/jdtls-ensure ()
  "Start JDT LS only for a Maven-ready worktree with jdtls on PATH."
  (when (and (my/jdtls-maven-root default-directory)
             (executable-find "jdtls" t))
    (eglot-ensure)))

(defun my/jdtls-project (directory)
  "Use the Git worktree containing DIRECTORY as JDT LS's Maven project."
  (when (and (bound-and-true-p eglot-lsp-context)
             (derived-mode-p 'java-mode 'java-ts-mode))
    (when-let* ((root (my/jdtls-maven-root directory)))
      (cons 'transient (file-truename root)))))

(defun my/jdtls-cache-home ()
  "Return the cache directory on the host of `default-directory'."
  (if (file-remote-p default-directory)
      (or (with-temp-buffer
            (when (eq 0 (process-file "printenv" nil '(t nil) nil "XDG_CACHE_HOME"))
              (let ((value (string-remove-suffix "\n" (buffer-string))))
                (when (string-prefix-p "/" value) value))))
          (file-local-name (expand-file-name "~/.cache")))
    (xdg-cache-home)))

(defun my/jdtls-command (_interactive project)
  "Return the JDT LS command with a dedicated cache for PROJECT."
  (let* ((default-directory (file-truename (project-root project)))
         (root (directory-file-name (file-local-name default-directory)))
         (name (file-name-nondirectory root))
         (hash (substring (secure-hash 'sha256 root) 0 12))
         (cache (expand-file-name "jdtls/worktrees/" (my/jdtls-cache-home))))
    (list "jdtls" "-data" (expand-file-name (concat name "-" hash) cache))))

(defvar bazel--buildifier-type)
(defvar bazel-mode-syntax-table)
(defvar python-syntax-propertize-function)
(declare-function bazel--buildifier-before-save-hook "bazel")

;;;###autoload
(defun my/bazel-ts-setup ()
  "Restore bazel.el's label navigation and formatting in Bazel Tree-sitter modes."
  ;; .star files may be non-Bazel Starlark.
  (unless (and buffer-file-name (string-suffix-p ".star" buffer-file-name t))
    ;; The new modes share Bazel's commands, not its mode initialization.
    (setq-local bazel--buildifier-type
                (pcase major-mode
                  ('bazel-build-ts-mode 'build)
                  ('bazel-module-ts-mode 'module)
                  ('bazel-starlark-ts-mode 'bzl)))
    (add-hook 'before-save-hook #'bazel--buildifier-before-save-hook nil t)
    ;; The xref backend uses Emacs syntax to recognize quoted labels and comments.
    (set-syntax-table bazel-mode-syntax-table)
    (setq-local syntax-propertize-function python-syntax-propertize-function)
    (add-hook 'xref-backend-functions #'bazel-mode-xref-backend nil t)))

(defvar my/eglot-mode-server-executables nil
  "Language server executables for automatic Eglot startup.")

;;;###autoload
(defun my/eglot-before-save-hook ()
  "Format managed buffers on save unless the language uses other tooling."
  (if (and (eglot-managed-p)
           (not (derived-mode-p 'bazel-mode 'my/starlark-ts-mode
                                'js-base-mode 'typescript-ts-base-mode)))
      (add-hook 'before-save-hook #'eglot-format-buffer t t)
    (remove-hook 'before-save-hook #'eglot-format-buffer t)))

;;;###autoload
(defun my/eglot-ensure-if-server-available ()
  "Start Eglot when the current mode has an available language server."
  (when-let* ((server-executable (alist-get major-mode my/eglot-mode-server-executables)))
    (when (executable-find server-executable t)
      (eglot-ensure))))

(provide 'my-languages)
;;; my-languages.el ends here