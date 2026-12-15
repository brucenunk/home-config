;;; my-starlark-ts-mode.el --- Standalone Starlark Tree-sitter mode -*- lexical-binding: t; -*-

;;; Commentary:

;; A separate mode for downstream Starlark dialects and language servers.

;;; Code:

(require 'bazel-ts-mode)

;; A sibling, not a child: Eglot matches derived modes when reusing servers.
(define-derived-mode my/starlark-ts-mode bazel-ts--base-mode "Starlark"
  "Major mode for Starlark files outside the Bazel dialect.")

(defun my/starlark-hinted-mode ()
  "Honor a Starlark mode hint without overriding recognized Bazel filenames."
  (interactive)
  (let ((mode (and buffer-file-name
                   (not (string-suffix-p ".star" buffer-file-name t))
                   (assoc-default buffer-file-name auto-mode-alist #'string-match-p))))
    (if (and (symbolp mode) (string-prefix-p "bazel-" (symbol-name mode)))
        (funcall (major-mode-remap mode))
      (my/starlark-ts-mode))))

(defun my/starlark-fence-mode ()
  "Fontify fenced snippets without prompting to install the grammar.
Use a distinct mode name so Markdown can cache its fontification buffer."
  (interactive)
  (if (treesit-ready-p 'starlark t)
      (progn
        (my/starlark-ts-mode)
        (setq major-mode 'my/starlark-fence-mode mode-name "Starlark Fence"))
    (fundamental-mode)))

(provide 'my-starlark-ts-mode)

;;; my-starlark-ts-mode.el ends here