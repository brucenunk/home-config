;;; my-starlark-hover.el --- Compact Starlark echo previews -*- lexical-binding: t; -*-

(require 'cl-lib)
(require 'subr-x)
(require 'treesit)

(declare-function my/starlark-fence-mode "my-starlark-ts-mode")

(defun my/starlark-hover--node-p (node type)
  "Return non-nil when NODE has Tree-sitter TYPE."
  (and node (equal (treesit-node-type node) type)))

(defun my/starlark-hover--one-line (node)
  "Return NODE's original source if it can be displayed on one line."
  (when node
    (let ((text (treesit-node-text node t)))
      (unless (string-match-p "[\r\n]" text) text))))

(defun my/starlark-hover--literal (node &optional depth)
  "Compact a supported literal NODE without changing its values or order.
Return nil for comments, computed expressions, or multiline strings.
Limit nesting with DEPTH; an echo preview doesn't need an arbitrary subtree."
  (when (< (or depth 0) 12)
    (let* ((next (1+ (or depth 0)))
           (type (treesit-node-type node))
           (delimiters (assoc type '(("dictionary" "{" "}") ("list" "[" "]")
                                    ("tuple" "(" ")")))))
      (cond
       (delimiters
        (let ((parts (mapcar (lambda (child) (my/starlark-hover--literal child next))
                             (treesit-node-children node t))))
          (when (cl-every #'stringp parts)
            (concat (nth 1 delimiters) (string-join parts ", ")
                    (when (and (equal type "tuple") (= (length parts) 1)) ",")
                    (nth 2 delimiters)))))
       ((equal type "pair")
        (let ((key (my/starlark-hover--literal (treesit-node-child-by-field-name node "key") next))
              (value (my/starlark-hover--literal (treesit-node-child-by-field-name node "value") next)))
          (when (and key value) (concat key ": " value))))
       ((member type '("integer" "float" "string" "true" "false" "none"))
        (my/starlark-hover--one-line node))))))

(defun my/starlark-hover--select (call width)
  "Preview up to two literal keyword cases in select CALL within WIDTH.
Prefer a named case and the default when both fit; never choose a branch.
Mark omitted cases, including expressions that can't be previewed safely."
  (let* ((args (cl-remove-if (lambda (arg) (my/starlark-hover--node-p arg "comment"))
                             (treesit-node-children (treesit-node-child-by-field-name call "arguments") t)))
         (cases (cl-loop for arg in args
                         for name = (when (my/starlark-hover--node-p arg "keyword_argument")
                                      (treesit-node-text (treesit-node-child-by-field-name arg "name") t))
                         for value = (and name (my/starlark-hover--literal
                                               (treesit-node-child-by-field-name arg "value")))
                         when value collect (cons name (concat name " = " value))))
         (default (assoc "default" cases))
         (named (cl-remove "default" cases :key #'car :test #'equal))
         (preferred (delq nil (append (list (car named) default) (cdr named))))
         (shown nil))
    (cl-labels ((render (labels)
                  (concat "select(" (string-join (if (= (length labels) (length args))
                                                     labels
                                                   (append labels '("…"))) ", ") ")")))
      (setq shown (when default
                    (cl-loop for entry in named
                             for pair = (list (cdr entry) (cdr default))
                             when (<= (string-width (render pair)) width)
                             return pair)))
      (unless shown
        (dolist (entry preferred)
          (when (< (length shown) 2)
            (let ((candidate (append shown (list (cdr entry)))))
              (when (<= (string-width (render candidate)) width)
                (setq shown candidate))))))
      (render shown))))

(defun my/starlark-hover--assignment (node width)
  "Summarize a simple assignment NODE within WIDTH columns without evaluation."
  (let* ((left (treesit-node-child-by-field-name node "left"))
         (right (treesit-node-child-by-field-name node "right"))
         (callee (and (my/starlark-hover--node-p right "call")
                      (treesit-node-child-by-field-name right "function"))))
    (when (and (my/starlark-hover--node-p left "identifier")
               (not (treesit-node-child-by-field-name node "type")))
      (when-let* ((prefix (concat (treesit-node-text left t) " = "))
                  (value (if (and (my/starlark-hover--node-p callee "identifier")
                                  (equal (treesit-node-text callee t) "select"))
                            (my/starlark-hover--select right (- width (string-width prefix)))
                          (my/starlark-hover--literal right))))
        (concat prefix value)))))

(defun my/starlark-hover--signature (node width)
  "Summarize a function definition NODE within WIDTH columns.
Prefer the complete signature. Otherwise prefer required parameters and
mark omissions explicitly instead of truncating a nested default value."
  (let* ((prefix (concat "def " (treesit-node-text (treesit-node-child-by-field-name node "name") t) "("))
         (params (cl-remove-if (lambda (p) (my/starlark-hover--node-p p "comment"))
                               (treesit-node-children (treesit-node-child-by-field-name node "parameters") t)))
         (labels (mapcar #'my/starlark-hover--one-line params))
         (result (treesit-node-child-by-field-name node "return_type"))
         (suffix (if result
                     (when-let* ((type (my/starlark-hover--one-line result))) (concat " -> " type))
                   ""))
         (head (and (cl-every #'stringp labels)
                    (concat prefix (string-join labels ", ") ")")))
         (full (and head suffix (concat head suffix))))
    (cond
     ((and full (<= (string-width full) width)) full)
     ((and head (<= (string-width (concat head " -> …")) width)) (concat head " -> …"))
     ((and head (<= (string-width head) width)) head)
     (t
      (let ((kept prefix))
        (cl-loop for param in params
                 for original in labels
                 for label = (if (my/starlark-hover--node-p param "list_splat_pattern") "*" original)
                 unless (or (member (treesit-node-type param)
                                    '("default_parameter" "typed_default_parameter"
                                      "dictionary_splat_pattern"))
                            (and (equal kept prefix)
                                 (my/starlark-hover--node-p param "positional_separator")))
                 do (if (and label (<= (string-width (concat kept label ", …)")) width))
                        (setq kept (concat kept label ", "))
                      (cl-return)))
        (concat kept "…)"))))))

(defun my/starlark-hover--source (hover width)
  "Extract the leading code fence from HOVER if reflow could help at WIDTH.
Leave previews that already fit on one line alone."
  (let ((case-fold-search nil))
    (save-match-data
      (when (string-match "\\````\\(?:starlark\\|python\\)[ \t]*\n" hover)
        (let ((start (match-end 0)))
          (when (and (string-match "^```[ \t]*$" hover start)
                     (<= (- (match-beginning 0) start) 4096))
            (let ((code (string-trim-right (substring-no-properties hover start (match-beginning 0)))))
              (when (or (string-match-p "\n" code) (> (string-width code) width))
                code))))))))

(defun my/starlark-hover--insert-source (code)
  "Insert CODE for parsing, completing a bare signature with a synthetic body."
  (insert code)
  ;; LSP signatures are commonly headers without a body or colon.
  (when (string-prefix-p "def " code)
    (unless (string-suffix-p ":" code) (insert ":"))
    (insert "\n    pass")))

(defun my/starlark-hover--preview-source (code width)
  "Parse CODE and make a one-line preview within WIDTH for one supported statement."
  (with-temp-buffer
    (my/starlark-hover--insert-source code)
    (let* ((root (treesit-parser-root-node (treesit-parser-create 'starlark)))
           (node (treesit-node-child root 0 t)))
      (when (and (= (treesit-node-child-count root t) 1)
                 (not (treesit-node-check root 'has-error)))
        (cond
         ((my/starlark-hover--node-p node "function_definition")
          (my/starlark-hover--signature node width))
         ((my/starlark-hover--node-p node "expression_statement")
          (let ((assignment (treesit-node-child node 0 t)))
            (when (my/starlark-hover--node-p assignment "assignment")
              (my/starlark-hover--assignment assignment width)))))))))

(defun my/starlark-hover-echo (hover width)
  "Return a compact echo preview for rendered HOVER, or nil to keep the default.
The hover text itself is not edited, so ElDoc retains the original layout."
  (when-let* ((code (my/starlark-hover--source hover width))
              ((treesit-ready-p 'starlark t))
              (preview (my/starlark-hover--preview-source code width))
              ((<= (string-width preview) width)))
    preview))

(defun my/starlark-hover-fontify-echo (preview)
  "Apply Starlark faces to PREVIEW without changing what ElDoc displays.
Use a one-character placeholder to parse the omission marker and copy only
faces back, not the placeholder's color or any parser state. If the preview
still isn't valid Starlark, leave its text plain."
  (or (when (and (fboundp 'my/starlark-fence-mode) (treesit-ready-p 'starlark t))
        (let* ((marker (save-match-data
                         (when (string-match "\\(?:[(,][ ]*\\| -> \\)\\(…\\))?\\'" preview)
                           (match-beginning 1))))
               (code (if marker
                         (concat (substring preview 0 marker) "_" (substring preview (1+ marker)))
                       preview)))
          (with-temp-buffer
            (my/starlark-hover--insert-source code)
            (delay-mode-hooks (my/starlark-fence-mode))
            (unless (treesit-node-check (treesit-buffer-root-node 'starlark) 'has-error)
              (let ((result (propertize preview 'face 'markdown-code-face))
                    (pos (point-min))
                    (end (1+ (length preview))))
                (font-lock-ensure pos end)
                (while (< pos end)
                  (let ((next (next-single-property-change pos 'face nil end))
                        (face (get-text-property pos 'face)))
                    (when face (add-face-text-property (1- pos) (1- next) face nil result))
                    (setq pos next)))
                (when marker
                  (put-text-property marker (1+ marker) 'face 'markdown-code-face result))
                result)))))
      preview))

(defun my/starlark-hover-echo-args (args)
  "Supply compact :echo strings for Starlark Eglot hovers in display ARGS.
Copy the affected entries so ElDoc's other display functions see the
original documentation and metadata. Respect explicit non-numeric previews."
  (if (not (derived-mode-p 'my/starlark-ts-mode 'bazel-ts--base-mode 'bazel-starlark-mode))
      args
    (let ((width (min 100 (1- (window-width (minibuffer-window))))))
      (cons (mapcar (lambda (doc)
                      (if-let* ((props (cdr doc))
                                ((eq (plist-get props :origin) 'eglot-hover-eldoc-function))
                                ((numberp (plist-get props :echo)))
                                (preview (condition-case-unless-debug nil
                                             (when-let* ((text (my/starlark-hover-echo (car doc) width)))
                                               (my/starlark-hover-fontify-echo text))
                                           (error nil))))
                          (cons (car doc) (plist-put (copy-sequence props) :echo preview))
                        doc))
                    (car args))
            (cdr args)))))

(provide 'my-starlark-hover)
;;; my-starlark-hover.el ends here
