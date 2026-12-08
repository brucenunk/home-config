;;; my-emacs-mode-selection-tests.el --- Language policy checks -*- lexical-binding: t; -*-

(require 'ert)
(require 'cl-lib)
(require 'package)
;; Batch Emacs does not perform normal startup package activation.  Test the
;; Nix package autoloads as well as core defaults, not an artificial -Q policy.
(package-initialize)
(require 'use-package)

;; Load the real generated language module, without UI, server or user overrides.
(require 'my-emacs-languages)

(require 'my-emacs-excali)
(require 'eglot)

(defun my/mode-selection-test--git (default-directory &rest args)
  (with-temp-buffer
    (should (eq 0 (apply #'process-file "git" nil t nil args)))))

(defun my/mode-selection-test--select (name contents)
  "Select the configured mode for NAME containing CONTENTS without any LSP."
  (with-temp-buffer
    (insert contents)
    (setq buffer-file-name (expand-file-name name temporary-file-directory))
    (set-buffer-modified-p nil)
    (cl-letf (((symbol-function 'eglot-ensure) #'ignore)
              ((symbol-function 'treesit-install-language-grammar)
               (lambda (&rest _) (ert-fail "Unexpected parser installation")))
              ((symbol-function 'excali-open)
               (lambda (&rest _) (ert-fail "Implicit graphical drawing open"))))
      (set-auto-mode))
    (should (equal (buffer-string) contents))
    (should-not (buffer-modified-p))
    (when (string-suffix-p "-ts-mode" (symbol-name major-mode))
      (should (treesit-parser-list)))
    major-mode))

(ert-deftest my/mode-selection-curated-remaps ()
  (should (equal treesit-enabled-modes
                 '(bash-ts-mode java-ts-mode js-ts-mode json-ts-mode
                   python-ts-mode tsx-ts-mode typescript-ts-mode yaml-ts-mode)))
  (dolist (pair '((sh-mode . bash-ts-mode)
                  (java-mode . java-ts-mode)
                  (javascript-mode . js-ts-mode)
                  (js-json-mode . json-ts-mode)
                  (python-mode . python-ts-mode)
                  (yaml-mode . yaml-ts-mode)))
    (should (eq (major-mode-remap (car pair)) (cdr pair)))))

(ert-deftest my/mode-selection-filenames ()
  ;; These invoke actual major modes with the declaratively installed parsers.
  (dolist (case '(("scene.excalidraw" json-ts-mode "{\"type\":\"excalidraw\",\"elements\":[]}")
                  ("data.json" json-ts-mode "{\"key\": true}\n")
                  ("config.yaml" yaml-ts-mode "key: value\n")
                  ("config.yml" yaml-ts-mode "key: value\n")
                  ("script.py" python-ts-mode "print(1)\n")
                  ("script.sh" bash-ts-mode "echo ok\n")
                  ("Example.java" java-ts-mode "class Example {}\n")
                  ("default.nix" nix-ts-mode "{}\n")
                  ("main.go" go-ts-mode "package main\n")
                  ("go.mod" go-mod-ts-mode "module example.test/check\n")
                  ("go.work" go-work-ts-mode "go 1.24\n")
                  ("Dockerfile" dockerfile-ts-mode "FROM scratch\n")
                  ("main.jsonnet" jsonnet-mode "{}\n")
                  ("main.libsonnet" jsonnet-mode "{}\n")
                  ("main.rego" rego-mode "package example\n")
                  ("main.tf" terraform-mode "# config\n")
                  ("BUILD" bazel-build-ts-mode "# build\n")
                  ("BUILD.bazel" bazel-build-ts-mode "# build\n")
                  ("MODULE.bazel" bazel-module-ts-mode "# module\n")
                  ("rules.bzl" bazel-starlark-ts-mode "# rules\n")
                  ("script.star" bazel-starlark-ts-mode "def example():\n    return True\n")
                  ("WORKSPACE" bazel-workspace-mode "# workspace\n")
                  ("README.md" markdown-mode "# Heading\n")
                  ("test.el" emacs-lisp-mode ";; Lisp\n")
                  ("style.css" css-mode "body {}\n")
                  ("script.js" js-ts-mode "const x = 1;\n")
                  ("script.ts" typescript-ts-mode "const x: number = 1;\n")
                  ("script.cts" typescript-ts-mode "const x: number = 1;\n")
                  ("script.mts" typescript-ts-mode "export const x = 1;\n")
                  ("component.tsx" tsx-ts-mode "const el = <div />;\n")
                  ("scene.excalidsl" excali-dsl-mode "")))
    (ert-info ((car case))
      (should (eq (my/mode-selection-test--select (nth 0 case) (nth 2 case))
                  (nth 1 case))))))

(ert-deftest my/mode-selection-protobuf ()
  (with-temp-buffer
    ;; Open a proto3 buffer using the declaratively installed grammar.
    (setq buffer-file-name (expand-file-name "example.proto" temporary-file-directory))
    (insert "syntax = \"proto3\";\nmessage Example {\n  string name = 1;\n}\n")
    (cl-letf (((symbol-function 'treesit-install-language-grammar)
               (lambda (&rest _) (ert-fail "Unexpected parser installation"))))
      (set-auto-mode)
      (font-lock-ensure))
    ;; The package must select the mode and fontify with the pinned grammar.
    (should (eq major-mode 'protobuf-ts-mode))
    (should (treesit-parser-list nil 'proto))
    (goto-char (point-min))
    (search-forward "message")
    (should (eq (get-text-property (match-beginning 0) 'face)
                'font-lock-keyword-face))))

(ert-deftest my/mode-selection-bazel-buildifier-on-save ()
  ;; Starting with bazel.el already loaded must not reinstate its original modes.
  (require 'bazel)
  (let ((dir (make-temp-file "bazel-format-" t)))
    (unwind-protect
        (dolist (case '(("BUILD" bazel-build-ts-mode build
                        "filegroup( name=\"example\" )\n" "filegroup(name = \"example\")\n")
                       ("MODULE.bazel" bazel-module-ts-mode module
                        "module( name=\"example\" )\n" "module(name = \"example\")\n")
                       ("rules.bzl" bazel-starlark-ts-mode bzl
                        "def example( value ):\n    return value\n"
                        "def example(value):\n    return value\n")
                       ;; A standalone Starlark script keeps its original formatting.
                       ("script.star" bazel-starlark-ts-mode nil
                        "def example( value ):\n    return value\n"
                        "def example( value ):\n    return value\n")))
          (pcase-let* ((`(,name ,mode ,type ,input ,expected) case)
                       (file (expand-file-name name dir)))
            ;; Edit an unformatted buffer and save through the normal hooks.
            (with-temp-buffer
              (setq buffer-file-name file)
              (insert input)
              (set-auto-mode)
              (should (eq major-mode mode))
              (should (treesit-parser-list nil 'starlark))
              (should (eq bazel--buildifier-type type))
              (if type
                  (should (memq #'bazel--buildifier-before-save-hook before-save-hook))
                (should-not (memq #'bazel--buildifier-before-save-hook before-save-hook)))
              (font-lock-ensure)
              ;; Starpls does not take over formatting in either file type.
              (cl-letf (((symbol-function 'eglot-managed-p) (lambda () t)))
                (run-hooks 'eglot-managed-mode-hook))
              (should-not (memq #'eglot-format-buffer before-save-hook))
              (save-buffer))
            ;; Check the saved file, not just the buffer.
            (with-temp-buffer
              (insert-file-contents file)
              (should (equal (buffer-string) expected)))))
      (delete-directory dir t))))

(ert-deftest my/mode-selection-org-yaml-source-blocks ()
  ;; Org should follow the same remap even though there is no .yaml filename.
  (require 'org-src)
  (should (eq (org-src-get-lang-mode "yaml") 'yaml-ts-mode)))

(ert-deftest my/mode-selection-eglot-hooks-and-availability ()
  (dolist (pair '((bash-ts-mode . "bash-language-server")
                  (go-ts-mode . "gopls")
                  (jsonnet-mode . "jsonnet-language-server")
                  (nix-ts-mode . "nixd")
                  (python-ts-mode . "pylsp")
                  (rego-mode . "regal")
                  (terraform-mode . "terraform-ls")
                  (tsx-ts-mode . "typescript-language-server")
                  (typescript-ts-mode . "typescript-language-server")
                  (yaml-ts-mode . "yaml-language-server")))
    (let* ((mode (car pair))
           (hook (intern (concat (symbol-name mode) "-hook"))))
      (should (member #'my/eglot-ensure-if-server-available (symbol-value hook)))
      (with-temp-buffer
        (setq major-mode mode)
        (let ((available nil) (starts 0) lookups)
          (cl-letf (((symbol-function 'executable-find)
                     (lambda (executable &optional remote)
                       (push (list executable remote) lookups)
                       (and available "/test/server")))
                    ((symbol-function 'eglot-ensure)
                     (lambda () (cl-incf starts))))
            (run-hooks hook)
            (should (= starts 0))
            (setq available t)
            (run-hooks hook)
            (should (= starts 1))
            (should (equal lookups (list (list (cdr pair) t)
                                        (list (cdr pair) t)))))))))
  (dolist (mode '(python-mode yaml-mode json-ts-mode))
    (should-not (assq mode my/eglot-mode-server-executables))
    (let ((hook (intern (concat (symbol-name mode) "-hook"))))
      (should-not (and (boundp hook)
                      (member #'my/eglot-ensure-if-server-available
                              (symbol-value hook)))))))

(ert-deftest my/mode-selection-eglot-starts-on-selected-modes ()
  ;; Exercise real mode hooks, including inherited hooks, not just their lists.
  (dolist (case '(("config.yaml" yaml-ts-mode "yaml-language-server")
                  ("config.yml" yaml-ts-mode "yaml-language-server")
                  ("script.py" python-ts-mode "pylsp")
                  ("script.sh" bash-ts-mode "bash-language-server")
                  ("script.ts" typescript-ts-mode "typescript-language-server")
                  ("component.tsx" tsx-ts-mode "typescript-language-server")
                  ("script.js" js-ts-mode nil)
                  ("rules.bzl" bazel-starlark-ts-mode nil)
                  ("Example.java" java-ts-mode nil)
                  ("data.json" json-ts-mode nil)
                  ("scene.excalidraw" json-ts-mode nil)))
    (with-temp-buffer
      (setq buffer-file-name (expand-file-name (car case) temporary-file-directory))
      (let ((starts 0) lookups)
        (cl-letf (((symbol-function 'executable-find)
                   (lambda (executable &optional _remote)
                     (push executable lookups)
                     "/test/server"))
                  ((symbol-function 'eglot-ensure)
                   (lambda () (cl-incf starts))))
          (set-auto-mode))
        (should (eq major-mode (nth 1 case)))
        (should (= starts (if (nth 2 case) 1 0)))
        (should (equal lookups (and (nth 2 case) (list (nth 2 case)))))))))

(ert-deftest my/mode-selection-jdtls-maven-worktrees ()
  ;; Give two same-named linked worktrees both root and nested module POMs.
  (let* ((dir (file-name-as-directory (make-temp-file "java-worktrees-" t)))
         (repo (expand-file-name "repo/" dir))
         (cache (expand-file-name "cache/" dir))
         (process-environment (copy-sequence process-environment))
         data-paths)
    (unwind-protect
        (progn
          (setenv "XDG_CACHE_HOME" cache)
          (make-directory repo)
          (my/mode-selection-test--git repo "init" "--quiet")
          (my/mode-selection-test--git repo "-c" "user.name=Test" "-c"
                                       "user.email=test@example.org"
                                       "commit" "--quiet" "--allow-empty" "-m" "Fixture")
          (dolist (name '("a/checkout/" "b/checkout/"))
            (let* ((root (expand-file-name name dir))
                   (module (expand-file-name "module/" root)))
              (my/mode-selection-test--git repo "worktree" "add" "--quiet" "--detach" root)
              (make-directory module)
              (write-region "<project/>\n" nil (expand-file-name "pom.xml" module))
              (with-temp-buffer
                (setq default-directory module
                      buffer-file-name (expand-file-name "Example.java" module))
                (let ((starts 0) (available t))
                  (cl-letf (((symbol-function 'executable-find)
                             (lambda (program remote)
                               (should (equal (list program remote) '("jdtls" t)))
                               (and available "/test/jdtls")))
                            ((symbol-function 'eglot-ensure) (lambda () (cl-incf starts))))
                    ;; A nested POM alone does not trigger auto-start.
                    (set-auto-mode)
                    (should (= starts 0))
                    (write-region "<project/>\n" nil (expand-file-name "pom.xml" root))
                    (setq available nil)
                    (set-auto-mode)
                    (should (= starts 0))
                    ;; The worktree POM and a host-local server are both present.
                    (setq available t)
                    (set-auto-mode)
                    (should (= starts 1))))
                ;; Resolve the project and command through Eglot, without starting it.
                (should-not (my/jdtls-project module))
                (pcase-let ((`(,_ ,project ,_ ,command ,_) (eglot--guess-contact)))
                  (should (equal (project-root project) (file-truename root)))
                  (should (equal (seq-take command 2) '("jdtls" "-data")))
                  (should (string-prefix-p (expand-file-name "jdtls/worktrees/checkout-" cache)
                                           (nth 2 command)))
                  (push (nth 2 command) data-paths)))))
          ;; Worktrees do not share indexes, even when their basenames match.
          (should-not (equal (car data-paths) (cadr data-paths))))
      (delete-directory dir t))))

(ert-deftest my/mode-selection-jdtls-remote-cache ()
  ;; Stand in for remote process execution and path canonicalization.
  (let* ((root "/ssh:devbox:/worktrees/checkout/")
         (project (cons 'transient root)))
    (cl-letf (((symbol-function 'file-truename) #'identity)
              ((symbol-function 'process-file)
               (lambda (program _infile _destination _display variable)
                 (should (equal default-directory root))
                 (should (equal (list program variable) '("printenv" "XDG_CACHE_HOME")))
                 (insert "/home/dev/cache\n")
                 0)))
      ;; The server must receive a plain absolute path on the devbox.
      (should (equal (my/jdtls-command nil project)
                     (list "jdtls" "-data"
                           (concat "/home/dev/cache/jdtls/worktrees/checkout-"
                                   (substring (secure-hash 'sha256 "/worktrees/checkout") 0 12))))))))

(ert-deftest my/mode-selection-eglot-server-settings ()
  ;; Check actual Eglot mode matching, including IDs used by multi-mode servers.
  (dolist (case '((yaml-ts-mode "yaml" "yaml-language-server" "--stdio")
                  (js-ts-mode "javascript" "typescript-language-server" "--stdio")
                  (tsx-ts-mode "typescriptreact" "typescript-language-server" "--stdio")
                  (typescript-ts-mode "typescript" "typescript-language-server" "--stdio")
                  (bazel-build-ts-mode "starlark" "starpls" "server")
                  (bazel-module-ts-mode "starlark" "starpls" "server")
                  (bazel-starlark-ts-mode "starlark" "starpls" "server")
                  (bazel-workspace-mode "starlark" "starpls" "server")))
    (pcase-let* ((`(,mode ,id . ,command) case)
                 (`(,modes . ,contact) (eglot--lookup-mode mode)))
      (should (equal contact command))
      (should (equal (alist-get mode modes) id))))
  (should (equal (alist-get 'nix-ts-mode eglot-server-programs)
                 '("nixd" :initializationOptions
                   (:formatting (:command ["nixfmt"])))))
  (should (equal (alist-get 'jsonnet-mode eglot-server-programs)
                 '("jsonnet-language-server" :initializationOptions
                   (:enable_lint_diagnostics t
                    :formatting (:StringStyle "double")
                    :show_docstring_in_completion t))))
  (should (equal (alist-get 'terraform-mode eglot-server-programs)
                 '("terraform-ls" "serve")))
  (should terraform-format-on-save)
  (should (equal (plist-get (default-value 'eglot-workspace-configuration) :pylsp)
                 '(:plugins (:ruff (:enabled t :formatEnabled t)))))
  (should (equal (plist-get (default-value 'eglot-workspace-configuration) :formatting)
                 '(:StringStyle "double"))))

(ert-deftest my/mode-selection-format-only-managed-buffers ()
  (with-temp-buffer
    (cl-letf (((symbol-function 'eglot-managed-p) (lambda () nil)))
      (my/eglot-before-save-hook)
      (should-not (memq #'eglot-format-buffer before-save-hook)))
    (cl-letf (((symbol-function 'eglot-managed-p) (lambda () t)))
      (run-hooks 'eglot-managed-mode-hook)
      (should (local-variable-p 'before-save-hook))
      (should (memq #'eglot-format-buffer before-save-hook)))
    (cl-letf (((symbol-function 'eglot-managed-p) (lambda () nil)))
      (run-hooks 'eglot-managed-mode-hook)
      (should-not (memq #'eglot-format-buffer before-save-hook))))
  (should-not (memq #'eglot-format-buffer (default-value 'before-save-hook))))

(ert-deftest my/mode-selection-eglot-leaves-web-formatting-to-projects ()
  (dolist (mode '(js-ts-mode tsx-ts-mode typescript-ts-mode))
    (with-temp-buffer
      (funcall mode)
      (cl-letf (((symbol-function 'eglot-managed-p) (lambda () t)))
        (run-hooks 'eglot-managed-mode-hook))
      (should-not (memq #'eglot-format-buffer before-save-hook)))))

(provide 'my-emacs-mode-selection-tests)
;;; my-emacs-mode-selection-tests.el ends here