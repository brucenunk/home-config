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

(require 'apheleia)
(require 'my-emacs-excali)
(require 'eglot)

(defun my/mode-selection-test--git (directory &rest args)
  (with-temp-buffer
    (setq default-directory directory)
    (should (eq 0 (apply #'process-file "git" nil t nil args)))))

(defun my/mode-selection-test--select (name contents &optional language)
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
      (should (treesit-parser-list nil language)))
    major-mode))

(ert-deftest my/mode-selection-curated-remaps ()
  (should (equal treesit-enabled-modes
                 '(bash-ts-mode dockerfile-ts-mode go-ts-mode java-ts-mode
                   js-ts-mode json-ts-mode python-ts-mode rust-ts-mode
                   tsx-ts-mode typescript-ts-mode yaml-ts-mode)))
  (dolist (pair '((sh-mode . bash-ts-mode)
                  (java-mode . java-ts-mode)
                  (javascript-mode . js-ts-mode)
                  (js-json-mode . json-ts-mode)
                  (python-mode . python-ts-mode)
                  (rust-mode . rust-ts-mode)
                  (yaml-mode . yaml-ts-mode)))
    (should (eq (major-mode-remap (car pair)) (cdr pair)))))

;; Rendered agent replies pick a mode from the fence name alone.
(ert-deftest my/mode-selection-agent-shell-fences ()
  ;; Load the configured aliases, then the renderer that consumes them.
  (require 'my-emacs-agents)
  (require 'agent-shell-markdown)

  ;; A Go block gets syntax faces from the Tree-sitter mode.
  (let ((code (agent-shell-markdown--highlight-code "func main() {}" "go")))
    (should (eq (get-text-property 0 'face code) 'font-lock-keyword-face)))

  ;; Every alias names a mode that exists.
  (dolist (mapping agent-shell-markdown-language-mapping)
    (should (agent-shell-markdown--resolve-lang-mode (car mapping)))))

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
                  ("main.rs" rust-ts-mode "fn main() {}\n")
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

(ert-deftest my/mode-selection-file-local-hints ()
  ;; Extensionless files must get their mode from the hint, not the filename.
  (dolist (case '(("example" "//" go go-ts-mode go)
                  ("example" "#" nix nix-ts-mode nix)
                  ("example" "#" dockerfile dockerfile-ts-mode dockerfile)
                  ("example" "#" starlark my/starlark-ts-mode starlark)
                  ;; A Starlark hint must not override known Bazel filenames.
                  ("script.star" "#" starlark my/starlark-ts-mode starlark)
                  ("rules.bzl" "#" starlark bazel-starlark-ts-mode starlark)
                  ("BUILD.bazel" "#" starlark bazel-build-ts-mode starlark)
                  ("MODULE.bazel" "#" starlark bazel-module-ts-mode starlark)
                  ("WORKSPACE.bazel" "#" starlark bazel-workspace-mode nil)))
    (pcase-let ((`(,name ,comment ,hint ,mode ,language) case))
      (ert-info ((format "%s with mode hint %s" name hint))
        (should (eq mode (my/mode-selection-test--select
                          name (format "%s -*- mode: %s -*-\n" comment hint)
                          language)))))))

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
                        "def example( value ):\n    return value\n")
                       ("standalone.star" my/starlark-ts-mode nil
                        "def example( value ):\n    return value\n"
                        "def example( value ):\n    return value\n")))
          (pcase-let* ((`(,name ,mode ,type ,input ,expected) case)
                       (file (expand-file-name name dir)))
            ;; Edit an unformatted buffer and save through the normal hooks.
            (with-temp-buffer
              (setq buffer-file-name file)
              (insert input)
              ;; Simulate an opt-in filename association from downstream.
              (let ((auto-mode-alist (cons '("/standalone\\.star\\'" . my/starlark-ts-mode)
                                          auto-mode-alist)))
                (set-auto-mode))
              (should (eq major-mode mode))
              (should (treesit-parser-list nil 'starlark))
              (should (eq bazel--buildifier-type type))
              (if type
                  (should (memq #'bazel--buildifier-before-save-hook before-save-hook))
                (should-not (memq #'bazel--buildifier-before-save-hook before-save-hook)))
              (font-lock-ensure)
              (unless type
                (goto-char (point-min))
                (search-forward "example")
                (should (eq (get-text-property (match-beginning 0) 'face)
                            'font-lock-function-name-face)))
              ;; Neither language server should take over formatting.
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

(ert-deftest my/mode-selection-bazel-tree-sitter-xref ()
  (let* ((dir (make-temp-file "bazel-xref-" t))
         (build (expand-file-name "BUILD.bazel" dir))
         (defs (expand-file-name "defs.bzl" dir))
         (library (expand-file-name "library.bzl" dir)))
    (unwind-protect
        (progn
          ;; Include a commented-out target to check that xref uses real syntax.
          (write-region "" nil (expand-file-name "MODULE.bazel" dir) nil 'silent)
          (write-region (concat "# filegroup(name = 'lib')\n"
                                "filegroup(name = 'lib')\n"
                                "filegroup(name = 'app', srcs = [':lib'])\n")
                        nil build nil 'silent)
          (write-region "load('//:library.bzl', 'example')\n" nil defs nil 'silent)
          (write-region "example = 1\n" nil library nil 'silent)
          (dolist (case `((,build bazel-build-ts-mode ":lib" ,build 2)
                          (,defs bazel-starlark-ts-mode "//:library.bzl" ,library 1)))
            (pcase-let ((`(,file ,mode ,label ,target ,line) case))
              (with-current-buffer (find-file-noselect file)
                (should (eq major-mode mode))
                (goto-char (point-max))
                (search-backward label)
                ;; Use the same backend selection and lookup as M-., without Eglot.
                (let* ((backend (xref-find-backend))
                       (identifier (xref-backend-identifier-at-point backend))
                       (location (xref-item-location
                                  (car (xref-backend-definitions backend identifier))))
                       (marker (xref-location-marker location)))
                  (should (eq backend 'bazel-mode))
                  (with-current-buffer (marker-buffer marker)
                    (should (file-equal-p buffer-file-name target))
                    (should (= (line-number-at-pos marker) line))))))))
      (dolist (file (list build defs library))
        (when-let* ((buffer (get-file-buffer file)))
          (kill-buffer buffer)))
      (delete-directory dir t))))

(ert-deftest my/mode-selection-eglot-hooks-and-availability ()
  (dolist (pair '((bash-ts-mode . "bash-language-server")
                  (bazel-build-ts-mode . "starpls")
                  (go-ts-mode . "gopls")
                  (jsonnet-mode . "jsonnet-language-server")
                  (nix-ts-mode . "nixd")
                  (python-ts-mode . "pylsp")
                  (rego-mode . "regal")
                  (rust-ts-mode . "rust-analyzer")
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
                  ("main.rs" rust-ts-mode "rust-analyzer")
                  ("script.ts" typescript-ts-mode "typescript-language-server")
                  ("component.tsx" tsx-ts-mode "typescript-language-server")
                  ("script.js" js-ts-mode nil)
                  ("BUILD" bazel-build-ts-mode "starpls")
                  ("BUILD.bazel" bazel-build-ts-mode "starpls")
                  ("MODULE.bazel" bazel-module-ts-mode "starpls")
                  ("rules.bzl" bazel-starlark-ts-mode "starpls")
                  ;; Same major mode as .bzl, but don't start Starpls for .star.
                  ("script.star" bazel-starlark-ts-mode nil)
                  ("WORKSPACE" bazel-workspace-mode "starpls")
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
  ;; Give two linked worktrees both root and nested application POMs.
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
              (write-region "<project/>\n" nil (expand-file-name "pom.xml" root))
              (with-temp-buffer
                (setq default-directory module
                      buffer-file-name (expand-file-name "Example.java" module))
                (cl-letf (((symbol-function 'executable-find)
                           (lambda (_program &optional _remote) "/test/server"))
                          ((symbol-function 'eglot-ensure)
                           (lambda () (ert-fail "Java must not auto-start Eglot"))))
                  (set-auto-mode))
                (should-error (my/jdtls-command nil (cons 'transient root))
                              :type 'user-error)
                ;; Resolve the project and command Eglot would use when started manually.
                (should-not (my/jdtls-project module))
                (pcase-let ((`(,_ ,project ,_ ,command ,_) (eglot--guess-contact)))
                  (should (equal (project-root project) (file-truename module)))
                  (should (equal (seq-take command 2) '("jdtls" "-data")))
                  (should (equal (nthcdr 3 command)
                                 '(:initializationOptions (:extendedClientCapabilities
                                                           (:classFileContentsSupport t)))))
                  (should (string-prefix-p (expand-file-name "jdtls/worktrees/module-" cache)
                                           (nth 2 command)))
                  (push (nth 2 command) data-paths)))))
          ;; Worktrees do not share indexes, even when their basenames match.
          (should-not (equal (car data-paths) (cadr data-paths))))
      (delete-directory dir t))))

(ert-deftest my/mode-selection-jdtls-remote-cache ()
  (require 'tramp-rpc)
  ;; Use TRAMP RPC's real filename handling without connecting to a devbox.
  (let* ((root "/rpc:devbox:/worktrees/checkout/app/")
         (abbreviated-root "/rpc:devbox:~/checkout/app/")
         (project (cons 'transient root))
         (suffix (concat "/jdtls/worktrees/app-"
                         (substring (secure-hash 'sha256 "/worktrees/checkout/app") 0 12)))
         (xdg-cache "/home/dev/cache"))
    (cl-letf (((symbol-function 'file-truename) #'identity)
              ((symbol-function 'my/java-maven-root) (lambda (_) abbreviated-root))
              ((symbol-function 'file-equal-p)
               (lambda (a b) (and (equal a abbreviated-root) (equal b root))))
              ((symbol-function 'tramp-rpc-handle-get-home-directory)
               (lambda (&rest _) "/home/dev"))
              ((symbol-function 'process-file)
               (lambda (program _infile _destination _display variable)
                 (should (equal default-directory root))
                 (should (equal (list program variable) '("printenv" "XDG_CACHE_HOME")))
                 (if xdg-cache
                     (progn (insert xdg-cache "\n") 0)
                   1))))
      ;; Use the remote XDG cache without a TRAMP prefix in the argument.
      (should (equal (nth 2 (my/jdtls-command nil project)) (concat xdg-cache suffix)))
      ;; When XDG_CACHE_HOME is unset, use the remote home, not Emacs's home.
      (setq xdg-cache nil)
      (should (equal (nth 2 (my/jdtls-command nil project)) (concat "/home/dev/.cache" suffix))))))

(ert-deftest my/mode-selection-jdtls-class-file-source ()
  (let ((uri "jdt://contents/example.jar/pkg/Example.java?handle")
        (source "package pkg;\nclass Example {}\n")
        (kill-emacs-hook nil)
        (my/jdtls-source-directory nil))
    (unwind-protect
        (cl-letf (((symbol-function 'eglot-current-server) (lambda () 'test-jdtls))
                  ((symbol-function 'jsonrpc-request)
                   (lambda (server method params)
                     (should (eq server 'test-jdtls))
                     (should (eq method :java/classFileContents))
                     (should (equal params (list :uri uri)))
                     source)))
          ;; Resolve a real Eglot URI into a local, read-only Java file.
          (let ((file (eglot-uri-to-path uri)))
            (should-not (file-remote-p file))
            (should (file-in-directory-p file my/jdtls-source-directory))
            (should (equal (file-name-nondirectory file) "Example.java"))
            (should (= (file-modes file) #o400))
            (with-temp-buffer
              (insert-file-contents file)
              (should (equal (buffer-string) source)))
            (should (equal (eglot-uri-to-path uri) file))
            ;; When the JAR changes, the same URI must not reopen stale source.
            (setq source "package pkg;\nclass Example { int changed; }\n")
            (should-not (equal (eglot-uri-to-path uri) file)))
          ;; Non-JDT URIs still go through the normal resolver, including plist keys.
          (should (eq (my/jdtls-uri-to-path #'identity :file:///example.java)
                      :file:///example.java)))
      (my/jdtls-clean-source-directory))))

(ert-deftest my/mode-selection-eglot-hover-prefers-the-signature-to-a-repeated-title ()
  (require 'markdown-mode)
  ;; Starva puts an escaped Markdown name before the fenced signature.
  (let* ((markup (concat "## ipv6\\_gateway\\_select\n\n"
                         "```python\ndef ipv6_gateway_select(ipv6_value, default_value)\n```\n\n"
                         "Select the target configuration."))
         (hover (eglot--hover-info markup)))
    ;; The signature is the first visible line, and the prose still follows it.
    (should (equal (substring-no-properties hover)
                   (substring markup (string-match "```" markup))))
    (should (get-text-property (string-match "\n" hover) 'invisible hover))))

(ert-deftest my/mode-selection-eglot-hover-keeps-other-headings-but-at-normal-size ()
  (require 'markdown-mode)
  ;; A meaningful heading isn't removed, even if followed by a signature.
  (let* ((markup "## Usage\n\n```python\ndef ipv6_gateway_select(value)\n```\n\nText.")
         (original (eglot--format-markup markup))
         (hover (eglot--hover-info markup))
         (title (string-match "Usage" markup)))
    (should (equal (substring-no-properties hover) markup))
    (should (eq (get-text-property title 'face original) 'markdown-header-face-2))
    (should (eq (get-text-property title 'face hover) 'bold))
    (should (equal (eglot--hover-info '(:kind "plaintext" :value "## Plain text"))
                   "## Plain text"))))

(ert-deftest my/mode-selection-eglot-fontifies-starlark-fences ()
  (skip-unless (treesit-ready-p 'starlark t))
  (require 'markdown-mode)
  ;; The fence uses the standalone grammar, not just Markdown's block face.
  (let* ((hover (eglot--hover-info "```starlark\ndef make():\n    return 123\n```"))
         (name-face (get-text-property (string-match "make" hover) 'face hover))
         (number-face (get-text-property (string-match "123" hover) 'face hover)))
    (should (eq (markdown-get-lang-mode "starlark") 'my/starlark-fence-mode))
    (should (memq 'font-lock-function-name-face (ensure-list name-face)))
    (should (memq 'font-lock-number-face (ensure-list number-face)))))

(ert-deftest my/mode-selection-starlark-fence-without-a-grammar-stays-plain ()
  (require 'my-starlark-ts-mode)
  ;; Fontifying a fence must not try to install a missing grammar.
  (with-temp-buffer
    (cl-letf (((symbol-function 'treesit-ready-p) (lambda (&rest _) nil))
              ((symbol-function 'treesit-ensure-installed) (lambda (&rest _) (ert-fail "Unexpected installation"))))
      (my/starlark-fence-mode)
      (should (eq major-mode 'fundamental-mode)))))

(ert-deftest my/mode-selection-starlark-echo-compacts-literals-and-selects ()
  (skip-unless (treesit-ready-p 'starlark t))
  ;; Reflow by syntax, not by joining arbitrary lines or changing string contents.
  (let ((map "```starlark\n_PORT_MAP = {\n    443: 9000,\n    \"a, b\": [80, 81],\n}\n```"))
    (should (equal (my/starlark-hover-echo map 80) "_PORT_MAP = {443: 9000, \"a, b\": [80, 81]}"))
    (should-not (my/starlark-hover-echo map 20)))
  (should (equal (my/starlark-hover-echo "```starlark\nCOUNT = select(\n    prod = 200,\n)\n```" 80)
                 "COUNT = select(prod = 200)"))
  (should-not (my/starlark-hover-echo "```starlark\nPORTS = {\n    443: port(),\n}\n```" 80))
  ;; A preview shouldn't recurse indefinitely through nested literals.
  (should-not (my/starlark-hover-echo
               (concat "```starlark\nVALUE = " (make-string 20 ?\[) "\n0\n"
                       (make-string 20 ?\]) "\n```") 90)))

(ert-deftest my/mode-selection-starlark-echo-previews-named-select-cases ()
  (skip-unless (treesit-ready-p 'starlark t))
  ;; Prefer a named case and the default over dumping the whole selector.
  (let ((hover (concat "```starlark\nCOUNT = select(\n    prod = 200,\n"
                       "    test = get_count(),\n    staging = 2,\n    default = 6,\n)\n```")))
    (should (equal (my/starlark-hover-echo hover 80) "COUNT = select(prod = 200, default = 6, …)"))
    (should (equal (my/starlark-hover-echo hover 32) "COUNT = select(prod = 200, …)"))
    (should (equal (my/starlark-hover-echo hover 22) "COUNT = select(…)")))
  ;; Without a default, show two named cases and skip computed values.
  (let ((hover "```starlark\nCOUNT = select(\n    prod = get_count(),\n    test = 1,\n    staging = 2,\n)\n```"))
    (should (equal (my/starlark-hover-echo hover 80) "COUNT = select(test = 1, staging = 2, …)")))
  ;; Reflow a long single line, choosing a pair that fits together.
  (let ((hover "```starlark\nCOUNT = select(very_long_production_name = 200, test = 2, default = 6)\n```"))
    (should (equal (my/starlark-hover-echo hover 43) "COUNT = select(test = 2, default = 6, …)"))))

(ert-deftest my/mode-selection-starlark-echo-keeps-required-parameters-in-long-signatures ()
  (skip-unless (treesit-ready-p 'starlark t))
  ;; A multiline declaration can still fit, including a nested default and return type.
  (should (equal (my/starlark-hover-echo "```python\ndef f(\n    a: int,\n    b = pair(1, 2),\n) -> str\n```" 80)
                 "def f(a: int, b = pair(1, 2)) -> str"))
  ;; Width, not the number of source lines, determines when to abbreviate.
  (should (equal (my/starlark-hover-echo "```python\ndef f(*, a: int, b = a_long_default(1, 2))\n```" 28)
                 "def f(*, a: int, …)"))
  ;; A long variadic name doesn't hide the required keyword that follows it.
  (should (equal (my/starlark-hover-echo "```python\ndef f(port: int, *very_long_extra_arguments, enabled: bool)\n```" 40)
                 "def f(port: int, *, enabled: bool, …)"))
  ;; The larger optional parameter should not hide required keyword arguments.
  (let ((hover (concat "```starlark\ndef port_mapping(\n    *,\n    port: int,\n"
                       "    target_port: int,\n    protocol: Enum | None = default(\n"
                       "        \"TCP\",\n    ),\n) -> port_mapping_record:\n```")))
    (should (equal (my/starlark-hover-echo hover 75)
                   "def port_mapping(*, port: int, target_port: int, …)"))))

(ert-deftest my/mode-selection-starlark-echo-fontifies-previews-with-omissions ()
  (skip-unless (treesit-ready-p 'starlark t))
  ;; Fontify a real token next to an omission without coloring the placeholder.
  (let* ((preview "COUNT = select(prod = 200, …)")
         (colored (my/starlark-hover-fontify-echo preview)))
    (should (equal preview (substring-no-properties colored)))
    (should (memq 'font-lock-number-face
                  (ensure-list (get-text-property (string-match "200" colored) 'face colored))))
    (should (eq (get-text-property (string-match "…" colored) 'face colored)
                'markdown-code-face)))
  ;; A bare signature can be colored; genuinely unparseable syntax stays plain.
  (let ((signature (my/starlark-hover-fontify-echo "def make(*, port: int, …)")))
    (should (memq 'font-lock-function-name-face
                  (ensure-list (get-text-property 4 'face signature)))))
  (should (equal-including-properties (my/starlark-hover-fontify-echo "items = [") "items = [")))

(ert-deftest my/mode-selection-starlark-echo-leaves-full-eldoc-and-other-providers-alone ()
  (skip-unless (treesit-ready-p 'starlark t))
  (let* ((source "```starlark\nPORTS = {\n    443: 9000,\n}\n```\n\nFull docs.")
         (doc (list source :origin 'eglot-hover-eldoc-function :echo 22))
         (other (list source :origin 'eglot-signature-eldoc-function :echo 22))
         (args (list (list doc other) nil)))
    (with-temp-buffer
      (setq major-mode 'my/starlark-ts-mode)
      ;; Only the copied hover entry gets an echo override. The full sibling
      ;; display sees the same records it would have seen without the advice.
      (pcase-let ((`((,hover ,signature) nil) (my/starlark-hover-echo-args args)))
        (should (eq (car hover) source))
        (should (equal (plist-get (cdr hover) :echo) "PORTS = {443: 9000}"))
        (should (eq signature other))
        (should (= (plist-get (cdr doc) :echo) 22))))
    (with-temp-buffer
      (should (eq (my/starlark-hover-echo-args args) args)))))

(ert-deftest my/mode-selection-eglot-server-settings ()
  ;; Check actual Eglot mode matching, including IDs used by multi-mode servers.
  (dolist (case '((yaml-ts-mode "yaml" "yaml-language-server" "--stdio")
                  (js-ts-mode "javascript" "typescript-language-server" "--stdio")
                  (tsx-ts-mode "typescriptreact" "typescript-language-server" "--stdio")
                  (rust-ts-mode "rust" "rust-analyzer")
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
  (should (equal (plist-get (default-value 'eglot-workspace-configuration) :gopls)
                 '(:gofumpt t)))
  (should (equal (plist-get (default-value 'eglot-workspace-configuration) :pylsp)
                 '(:plugins (:ruff (:enabled t :formatEnabled t)))))
  (should (equal (plist-get (default-value 'eglot-workspace-configuration) :formatting)
                 '(:StringStyle "double"))))

(ert-deftest my/mode-selection-starlark-server-isolation ()
  (require 'my-starlark-ts-mode)
  (let* ((project (cons 'transient temporary-file-directory))
         (eglot-server-programs
          (cons '((my/starlark-ts-mode :language-id "starlark") . ("example-lsp"))
                eglot-server-programs))
         (bazel (car (eglot--lookup-mode 'bazel-starlark-ts-mode)))
         (standalone (car (eglot--lookup-mode 'my/starlark-ts-mode)))
         (eglot--servers-by-project (make-hash-table :test #'equal)))
    (should (equal standalone '((my/starlark-ts-mode . "starlark"))))
    ;; Use the real Eglot reuse logic with in-memory servers (their language maps).
    (cl-letf (((symbol-function 'eglot--current-project) (lambda () project))
              ((symbol-function 'eglot--languages) #'identity))
      (dolist (case `((my/starlark-ts-mode ,standalone ,bazel)
                      (bazel-starlark-ts-mode ,bazel ,standalone)
                      (bazel-build-ts-mode ,bazel ,standalone)))
        (pcase-let ((`(,mode ,expected ,other) case))
          (with-temp-buffer
            (setq major-mode mode)
            ;; A server started first must not claim the other mode's buffer.
            (puthash project (list other) eglot--servers-by-project)
            (should-not (eglot-current-server))
            (puthash project (list other expected) eglot--servers-by-project)
            (should (eq (eglot-current-server) expected))))))))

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

;; Saving YAML should run Prettier alone, with two-space indented lists and
;; the author's blank lines and quoting left as they were.
(ert-deftest my/mode-selection-apheleia-formats-yaml ()
  (let ((file (make-temp-file "apheleia-" nil ".yaml")))
    (unwind-protect
        (with-current-buffer (find-file-noselect file)
          (should apheleia-mode)
          (should (= tab-width 2))
          (cl-letf (((symbol-function 'eglot-managed-p) (lambda () t)))
            (run-hooks 'eglot-managed-mode-hook))
          (should-not (memq #'eglot-format-buffer before-save-hook))
          (insert "a:    \"q\"\n\nlist:\n- x\n")
          (my/mode-selection-test--save-and-wait-for-apheleia)
          (should (equal (buffer-string) "a: \"q\"\n\nlist:\n  - x\n"))
          (kill-buffer))
      (delete-file file))))

(defun my/mode-selection-test--save-and-wait-for-apheleia ()
  "Save the current buffer and wait for Apheleia's asynchronous resave."
  (let ((deadline (+ (float-time) 10))
        (finished nil))
    (add-hook 'apheleia-post-format-hook (lambda () (setq finished t)) nil t)
    (save-buffer)
    (while (and (not finished) (< (float-time) deadline))
      (accept-process-output nil 0.05))
    (should finished)))

(ert-deftest my/mode-selection-java-formats-on-save ()
  (let ((directory (make-temp-file "java-format-test-" t))
        (formatted "class Example {\n  int value = 1;\n}\n"))
    (unwind-protect
        (dolist (mode '(java-mode java-ts-mode))
          (with-temp-buffer
            (setq buffer-file-name (expand-file-name "Example.java" directory))
            (funcall mode)
            (insert "class Example {int value=1;}\n")

            ;; Saving without a language server still persists formatted text.
            (should apheleia-mode)
            (my/mode-selection-test--save-and-wait-for-apheleia)
            (should (equal (buffer-string) formatted))
            (with-temp-buffer
              (insert-file-contents (expand-file-name "Example.java" directory))
              (should (equal (buffer-string) formatted)))

            ;; Connecting Eglot doesn't register a second formatter.
            (cl-letf (((symbol-function 'eglot-managed-p) (lambda () t)))
              (run-hooks 'eglot-managed-mode-hook))
            (should-not (memq #'eglot-format-buffer before-save-hook))
            (delete-file buffer-file-name)))
      (delete-directory directory t))))

(ert-deftest my/mode-selection-java-format-command-override ()
  (let ((directory (make-temp-file "java-format-test-" t)))
    (unwind-protect
        (with-temp-buffer
          (setq buffer-file-name (expand-file-name "Example.java" directory))
          (java-mode)
          (insert "class Example {}\n")

          ;; A buffer-local selection uses its command and the visited path.
          (setq-local apheleia-formatter 'test-java)
          (let ((apheleia-formatters
                 `((test-java . ("sh" "-c" "test \"$1\" = \"$2\" && tr a-z A-Z"
                                 "test-java" filepath ,buffer-file-name)))))
            (my/mode-selection-test--save-and-wait-for-apheleia))
          (should (equal (buffer-string) "CLASS EXAMPLE {}\n")))
      (delete-directory directory t))))

(provide 'my-emacs-mode-selection-tests)
;;; my-emacs-mode-selection-tests.el ends here