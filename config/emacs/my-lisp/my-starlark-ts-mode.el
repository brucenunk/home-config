;;; my-starlark-ts-mode.el --- Standalone Starlark Tree-sitter mode -*- lexical-binding: t; -*-

;;; Commentary:

;; A separate mode for downstream Starlark dialects and language servers.

;;; Code:

(require 'bazel-ts-mode)

;; A sibling, not a child: Eglot matches derived modes when reusing servers.
(define-derived-mode my/starlark-ts-mode bazel-ts--base-mode "Starlark"
  "Major mode for Starlark files outside the Bazel dialect.")

(provide 'my-starlark-ts-mode)

;;; my-starlark-ts-mode.el ends here