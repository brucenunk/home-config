;;; my-starlark-ts-mode.el --- Standalone Starlark Tree-sitter mode -*- lexical-binding: t; -*-

;;; Commentary:

;; A separate mode for downstream Starlark dialects and language servers.

;;; Code:

(require 'bazel-ts-mode)

;; A sibling, not a child: Eglot matches derived modes when reusing servers.
(define-derived-mode my/starlark-ts-mode bazel-ts--base-mode "Starlark"
  "Major mode for Starlark files outside the Bazel dialect.")

;; Markdown skips `*-ts-mode' symbols that aren't registered for files.
;; Give fences their own mode without changing how Starlark files are opened.
(define-derived-mode my/starlark-fence-mode my/starlark-ts-mode "Starlark Fence"
  "Fontify Starlark fences in Markdown and Eglot hovers.")

(provide 'my-starlark-ts-mode)

;;; my-starlark-ts-mode.el ends here