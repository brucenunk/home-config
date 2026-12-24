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
;;   - my/java-eglot-command
;;   - my/jdtls-command
;;   - my/jdtls-project
;;   - my/jdtls-uri-to-path

;;; Code:

(require 'cl-lib)
(require 'subr-x)
(require 'xdg)

(declare-function my/eglot-bazel-java-contact "my-eglot-bazel-java")
(declare-function eglot-current-server "eglot")
(declare-function jsonrpc-request "jsonrpc")
(declare-function project-root "project")

(defvar my/jdtls-source-directory nil
  "Private local directory for temporary JDT LS source views.")

(defun my/java-maven-root (directory)
  "Find the nearest POM above DIRECTORY, stopping before the Git root."
  ;; TODO: Support standalone Git-root POMs without reintroducing the
  ;; whole-monorepo import that this policy avoids.
  (let ((root (locate-dominating-file
               directory
               (lambda (dir)
                 (or (file-exists-p (expand-file-name ".git" dir))
                     (file-regular-p (expand-file-name "pom.xml" dir)))))))
    (when (and root (not (file-exists-p (expand-file-name ".git" root))))
      root)))

(defun my/jdtls-project (directory)
  "Use the nearest Maven scope containing DIRECTORY as JDT LS's project."
  (when (and (bound-and-true-p eglot-lsp-context)
             (derived-mode-p 'java-mode 'java-ts-mode))
    (when-let* ((root (my/java-maven-root directory)))
      (cons 'transient (file-name-as-directory (file-truename root))))))

(defun my/jdtls-cache-home ()
  "Return the cache directory as a path local to the host of `default-directory'."
  (if-let* ((remote (file-remote-p default-directory)))
      (or (with-temp-buffer
            (when (eq 0 (process-file "printenv" nil '(t nil) nil "XDG_CACHE_HOME"))
              (let ((value (string-remove-suffix "\n" (buffer-string))))
                (when (string-prefix-p "/" value) value))))
          ;; A bare tilde can expand on the Emacs host even in a TRAMP buffer.
          (let ((cache (file-local-name (expand-file-name (concat remote "~/.cache")))))
            (unless (string-prefix-p "/" cache)
              (error "Cannot resolve the JDT LS cache on %s" remote))
            cache))
    (xdg-cache-home)))

(defun my/jdtls-command (_interactive project)
  "Return the JDT LS command with a dedicated cache for PROJECT."
  (let* ((default-directory (file-name-as-directory (file-truename (project-root project))))
         (root (directory-file-name (file-local-name default-directory)))
         (name (file-name-nondirectory root))
         (hash (substring (secure-hash 'sha256 root) 0 12)))
    (unless (when-let* ((maven-root (my/java-maven-root default-directory)))
              (file-equal-p maven-root default-directory))
      (user-error "JDT LS needs an application pom.xml, not a Git-root POM"))
    (let ((cache (expand-file-name "jdtls/worktrees/" (my/jdtls-cache-home))))
      (list "jdtls" "-data" (expand-file-name (concat name "-" hash) cache)
            :initializationOptions '(:extendedClientCapabilities (:classFileContentsSupport t))))))

(defun my/java-eglot-command (interactive project)
  "Use Bazel for an explicitly prepared PROJECT, otherwise use Maven."
  (or (and (fboundp 'my/eglot-bazel-java-contact) (my/eglot-bazel-java-contact project))
      (my/jdtls-command interactive project)))

(defun my/jdtls-clean-source-directory ()
  "Delete the temporary source views created by this Emacs session."
  (when (and my/jdtls-source-directory (file-directory-p my/jdtls-source-directory))
    (delete-directory my/jdtls-source-directory t)))

(defun my/jdtls-uri-to-path (original uri)
  "Resolve JDT LS class-file URI for xref; pass other URIs to ORIGINAL."
  ;; TODO: A first JAR jump can land on the wrong line while JDT attaches
  ;; sources. Check whether the definition range and contents came from
  ;; different versions of the view before deciding how to handle it.
  (if-let* ((server (and (stringp uri) (string-prefix-p "jdt://contents/" uri)
                        (eglot-current-server))))
      (let ((source (jsonrpc-request server :java/classFileContents (list :uri uri))))
        (unless (and (stringp source) (not (string-empty-p source)))
          (user-error "JDT LS did not return source for this class file"))
        (unless my/jdtls-source-directory
          (setq my/jdtls-source-directory
                (make-temp-file (expand-file-name "jdtls-source-" (default-value 'temporary-file-directory)) t))
          (add-hook 'kill-emacs-hook #'my/jdtls-clean-source-directory))
        ;; Keep different JAR versions separate, and don't use server-controlled paths.
        (let* ((name (replace-regexp-in-string "[^[:alnum:]_$]" "_"
                                               (file-name-base (car (split-string uri "[?]")))))
               (directory (expand-file-name (secure-hash 'sha256 source) my/jdtls-source-directory))
               (file (expand-file-name (concat name ".java") directory)))
          (unless (file-exists-p file)
            (make-directory directory t)
            (let ((coding-system-for-write 'utf-8-unix))
              (write-region source nil file nil 'silent))
            (set-file-modes file #o400))
          file))
    (funcall original uri)))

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

(defun my/eglot--normal-hover-face (face)
  "Replace a scaled Markdown heading FACE with ordinary bold in a hover.
Leave other faces, such as code fontification, unchanged."
  (if (memq face '(markdown-header-face markdown-header-face-1
                   markdown-header-face-2 markdown-header-face-3
                   markdown-header-face-4 markdown-header-face-5
                   markdown-header-face-6))
      'bold
    face))

(defun my/eglot-format-hover (hover)
  "Prepare rendered Eglot HOVER text for both ElDoc displays.
When the leading Markdown title repeats the name in the following fenced
`def' signature, omit the title so the echo area previews the signature.
Keep the rest of the documentation, using normal-sized headings without
changing Markdown faces globally."
  (let ((case-fold-search nil)
        (hover (copy-sequence hover)))
    ;; A generated title immediately before the matching `def' adds nothing.
    ;; Keep the original text properties on the fence, signature, and docs.
    (when (and (get-text-property 0 'markdown-heading hover)
               (string-match
                "\\`#+[ \t]+\\([^\n]+\\)\n\n+\\(```[^\n]*\n[ \t]*def[ \t]+\\([[:alnum:]_]+\\)[ \t]*(\\)"
                hover))
      (let ((title (match-string-no-properties 1 hover))
            (start (match-beginning 2))
            (name (match-string-no-properties 3 hover)))
        (when (equal (string-replace "\\_" "_" (string-trim title)) name)
          (setq hover (substring hover start)))))
    (let ((pos 0))
      (while (< pos (length hover))
        (let* ((end (next-single-property-change pos 'face hover (length hover)))
               (face (get-text-property pos 'face hover))
               (normal (if (consp face)
                           (mapcar #'my/eglot--normal-hover-face face)
                         (my/eglot--normal-hover-face face))))
          (unless (equal face normal)
            (put-text-property pos end 'face normal hover))
          (setq pos end))))
    hover))

;;;###autoload
(defun my/eglot-before-save-hook ()
  "Format managed buffers on save unless the language uses other tooling."
  (if (and (eglot-managed-p)
           (not (derived-mode-p 'bazel-mode 'my/starlark-ts-mode 'java-mode 'java-ts-mode
                                'js-base-mode 'typescript-ts-base-mode 'yaml-ts-mode)))
      (add-hook 'before-save-hook #'eglot-format-buffer t t)
    (remove-hook 'before-save-hook #'eglot-format-buffer t)))

;;;###autoload
(defun my/eglot-ensure-if-server-available ()
  "Start Eglot when the current mode has an available language server."
  ;; .star shares the Bazel mode but may be non-Bazel Starlark.
  (when-let* (((or (not (eq major-mode 'bazel-starlark-ts-mode))
                  (and buffer-file-name (string-suffix-p ".bzl" buffer-file-name))))
              (server-executable (alist-get major-mode my/eglot-mode-server-executables)))
    (when (executable-find server-executable t)
      (eglot-ensure))))

(provide 'my-languages)
;;; my-languages.el ends here