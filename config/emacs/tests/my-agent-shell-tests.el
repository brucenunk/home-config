;;; my-agent-shell-tests.el --- Isolated agent-shell policy tests -*- lexical-binding: t -*-

;;; Commentary:
;; No daemon, live agents, remote connections or user worktrees are used.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'markdown-mode)
(require 'my-modeline)
(require 'rainbow-delimiters)
(require 'agent-shell-compose-tests)
(require 'agent-shell-compose-block-edit-tests)
;; Match configured language hooks before native Markdown creates its cached
;; language buffers.  No other programming-mode services run in this suite.
(add-hook 'prog-mode-hook #'rainbow-delimiters-mode)
(add-hook 'emacs-lisp-mode-hook #'rainbow-delimiters-mode)
(require 'agent-shell-gc)
;; Load policy without starting global tracking outside a disposable fixture.
(cl-letf (((symbol-function 'agent-shell-gc-mode) #'ignore))
  (require 'my-emacs-agents))

(defvar my/agent-shell-test--buffers nil)

(defmacro my/agent-shell-test--isolated (&rest body)
  "Run BODY with isolated GC state and a disposable filesystem root."
  (declare (indent 0))
  `(let* ((agent-shell-compose-markup 'markdown)
          (root (make-temp-file "agent-gc-policy-" t))
          (default-directory (file-name-as-directory root))
          (user-emacs-directory default-directory)
          (my/agent-shell-directory (expand-file-name "artifacts/" root))
          (my/agent-shell-transcript-directory (expand-file-name "transcripts/" root))
          (agent-shell-gc-store-file (expand-file-name "gc/state.eld" root))
          (agent-shell-gc--sessions (make-hash-table :test 'equal))
          (agent-shell-gc--worktrees (make-hash-table :test 'equal))
          (agent-shell-gc--worktree-cache (make-hash-table :test 'equal))
          (agent-shell-gc--store-loaded nil)
          (agent-shell-gc--timer nil)
          (agent-shell-gc--save-timer nil)
          (agent-shell-gc--last-tick nil)
          (agent-shell-gc--grace-until 0)
          (agent-shell-gc-notify-function #'ignore)
          (agent-shell-gc-mode nil)
          (my/agent-shell-test--buffers nil))
     (unwind-protect
         (progn ,@body)
       (agent-shell-gc-mode -1)
       (dolist (buffer my/agent-shell-test--buffers)
         (when (buffer-live-p buffer)
           (let ((kill-buffer-query-functions nil)) (kill-buffer buffer))))
       (when (timerp agent-shell-gc--save-timer)
         (cancel-timer agent-shell-gc--save-timer))
       (delete-directory root t))))

(defun my/agent-shell-test--shell ()
  "Start a native Pi shell, replacing only ACP bootstrapping."
  (let ((agent-shell-pi-acp-command (list (executable-find "git")))
        (agent-shell-show-welcome-message nil)
        (agent-shell-show-busy-indicator nil)
        (agent-shell-session-strategy 'new))
    (cl-letf (((symbol-function 'agent-shell--handle) #'ignore))
      (let* ((shell (agent-shell-start :config (agent-shell-pi-make-agent-config)))
             (viewport (agent-shell-viewport--buffer :shell-buffer shell)))
        (push shell my/agent-shell-test--buffers)
        (when viewport (push viewport my/agent-shell-test--buffers))
        (with-current-buffer shell
          (setf (map-elt agent-shell--state :session)
                (list (cons :id (buffer-name shell))))
          (agent-shell--emit-event :event 'init-finished)
          (agent-shell--append-transcript :text "Fixture session\n"
                                          :file-path agent-shell--transcript-file))
        shell))))

(defun my/agent-shell-test--expire (shell)
  "Give SHELL activity older than the configured session TTL."
  (with-current-buffer shell
    (setq agent-shell-gc--activity
          (- (float-time) agent-shell-gc-idle-session-ttl 60))))

(defun my/agent-shell-test--git (dir &rest args)
  "Run Git ARGS in fixture DIR, failing on errors."
  (let ((default-directory (file-name-as-directory dir)))
    (with-temp-buffer
      (unless (zerop (apply #'process-file "git" nil t nil args))
        (error "Fixture git %S failed: %s" args (buffer-string)))
      (string-trim (buffer-string)))))

(defun my/agent-shell-test--repo (root &optional bare)
  "Create a source and linked task worktree beneath ROOT.
When BARE is non-nil, use a bare source like the supported launcher layout."
  (let ((main (expand-file-name "main" root))
        (task (expand-file-name "task" root)))
    (make-directory main)
    (my/agent-shell-test--git main "init" "-q" "-b" "main")
    (my/agent-shell-test--git main "config" "user.name" "GC Test")
    (my/agent-shell-test--git main "config" "user.email" "gc@example.invalid")
    (my/agent-shell-test--git main "config" "commit.gpgsign" "false")
    (my/agent-shell-test--git main "commit" "-qm" "Initial" "--allow-empty")
    (when bare
      (let ((source (expand-file-name "master.git" root)))
        (my/agent-shell-test--git root "clone" "--bare" main source)
        (setq main source)))
    (my/agent-shell-test--git main "worktree" "add" "-qb" "task" task)
    (list main task)))

(defconst my/agent-shell-test--png
  (base64-decode-string
   "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aD1sAAAAASUVORK5CYII=")
  "Synthetic one-pixel PNG; never uses screen or clipboard contents.")

(defun my/agent-shell-test--write-png (path)
  "Write the synthetic PNG to PATH."
  (let ((coding-system-for-write 'binary))
    (write-region my/agent-shell-test--png nil path nil 'silent)))

(defmacro my/agent-shell-test--region (text &rest body)
  "Run BODY with TEXT selected in a disposable source buffer."
  (declare (indent 1))
  `(with-temp-buffer
     (insert ,text)
     (goto-char (point-min))
     (push-mark (point-max) t t)
     (let ((transient-mark-mode t)) ,@body)))

(defun my/agent-shell-test--markdown-compose ()
  "Enter a native composer with the existing Markdown policy under test."
  (let ((agent-shell-compose-markup 'markdown))
    (agent-shell-viewport-edit-mode)))

(defun my/agent-shell-test--faces-at (text)
  "Return faces at the beginning of TEXT, leaving point after it."
  (goto-char (point-min))
  (search-forward text)
  (let ((faces (get-text-property (- (point) (length text)) 'face)))
    (if (listp faces) faces (list faces))))

(ert-deftest my/agent-shell-compose-markdown-faces-and-visible-markup ()
  (let ((markdown-hide-markup t))
    (cl-letf (((symbol-function 'agent-shell-viewport--update-header) #'ignore))
      (with-temp-buffer
        (my/agent-shell-test--markdown-compose)
        (let ((draft (concat "# Heading\n\nProse with `identifier` and **bold**.\n\n"
                             "```elisp\n(let ((x \"hello\")) x)\n```\n\n"
                             "```diff\n@@ -1 +1 @@\n-old\n+new\n```\n\n"
                             "```unknown-language\nunknown body\n```\n\n"
                             "```\nuntyped body\n```\n")))
          (insert draft)
          (set-buffer-modified-p nil)
          (font-lock-ensure)
          (should-not (buffer-modified-p))
          (should (equal (buffer-substring-no-properties (point-min) (point-max)) draft))
          (should (memq 'markdown-inline-code-face (my/agent-shell-test--faces-at "identifier")))
          (should (memq 'font-lock-keyword-face (my/agent-shell-test--faces-at "let")))
          (should (memq 'font-lock-string-face (my/agent-shell-test--faces-at "hello")))
          (should (memq 'rainbow-delimiters-depth-1-face
                        (my/agent-shell-test--faces-at "(let")))
          (dolist (pair '(("@@ -1" . diff-hunk-header)
                          ("old\n" . diff-removed) ("new\n" . diff-added)
                          ("unknown body" . markdown-code-face)
                          ("untyped body" . markdown-code-face)))
            (should (memq (cdr pair) (my/agent-shell-test--faces-at (car pair)))))
          (dotimes (offset (buffer-size))
            (should-not (invisible-p (1+ offset)))
            (should-not (get-text-property (1+ offset) 'invisible))
            (should-not (get-text-property (1+ offset) 'display)))
          (should-not markdown-hide-markup))))))

(ert-deftest my/agent-shell-compose-markdown-incremental-fences ()
  (cl-letf (((symbol-function 'agent-shell-viewport--update-header) #'ignore))
    (with-temp-buffer
      (my/agent-shell-test--markdown-compose)
      ;; Batch Emacs leaves font-lock-mode disabled.  Install the interactive
      ;; change tracking so these edits exercise actual JIT invalidation.
      (setq font-lock-mode t)
      (font-lock-mode-internal t)
      (insert "Before.\n\n```elisp\n(message \"first\")\n")
      (font-lock-ensure)
      ;; Native Markdown waits for a closing fence before language colouring.
      (should-not (memq 'font-lock-string-face (my/agent-shell-test--faces-at "first")))
      ;; Continue an unfinished block, then close it and add prose.
      (goto-char (point-max))
      (let ((start (point)))
        (insert "(message \"second\")\n```\n\nAfter.\n")
        (font-lock-ensure start (point-max)))
      (should (memq 'font-lock-string-face (my/agent-shell-test--faces-at "second")))
      (should-not (memq 'markdown-code-face (my/agent-shell-test--faces-at "After")))
      ;; Only request the edited region: installed extension hooks must
      ;; invalidate the rest of the block, not a test's full-buffer flush.
      (goto-char (point-min))
      (search-forward "elisp")
      (replace-match "diff")
      (font-lock-ensure (- (point) 4) (point))
      (should-not (memq 'font-lock-string-face (my/agent-shell-test--faces-at "first")))
      (goto-char (point-min))
      (search-forward "```diff\n")
      (replace-match "")
      (font-lock-ensure (point) (1+ (point)))
      (should-not (memq 'markdown-code-face (my/agent-shell-test--faces-at "first")))
      ;; An unfinished fence must remain editable.  Reclosing it must leave
      ;; following prose outside the block; native incomplete-block colours
      ;; can depend on whether the block was previously closed.
      (erase-buffer)
      (insert "```elisp\n(message \"inside\")\n```\n\n(message \"outside\")\n")
      (font-lock-ensure)
      (goto-char (point-min))
      (forward-line 2)
      (delete-region (point) (line-beginning-position 2))
      (font-lock-ensure (point) (1+ (point)))
      (insert "```\n")
      (font-lock-ensure (- (point) 4) (point))
      (should-not (memq 'font-lock-string-face (my/agent-shell-test--faces-at "outside"))))))

(ert-deftest my/agent-shell-compose-fontification-preserves-native-layout ()
  (my/agent-shell-test--isolated
    (let* ((agent-shell-header-style 'text)
           (shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell)))
      (with-current-buffer viewport
        (agent-shell-viewport--initialize)
        (should (get-text-property (point-min) 'cursor-intangible))
        (font-lock-ensure)
        (should (equal (get-text-property (point-min) 'rear-nonsticky)
                       '(cursor-intangible)))
        (goto-char (point-max))
        (insert "Editable draft")
        (should-not (get-text-property (1- (point)) 'cursor-intangible))))))

(ert-deftest my/agent-shell-compose-fontification-preserves-attachment-properties ()
  (my/agent-shell-test--isolated
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell)))
      (with-current-buffer viewport
        (insert "```elisp\n(message \"hello\")\n```\n\n")
        ;; Use the real native image/link constructor with a display object
        ;; independent of graphical image support in the batch test runner.
        (cl-letf (((symbol-function 'agent-shell--load-image)
                   (lambda (&rest _) '(image :type png :data "fixture"))))
          (insert (agent-shell--get-files-context :files '("/fixture/image.png"))))
        (let ((original (buffer-string)))
          (dotimes (_ 2)
            (font-lock-flush)
            (font-lock-ensure)
            (dotimes (offset (length original))
              (dolist (prop '(composition display invisible rear-nonsticky keymap
                             help-echo mouse-face pointer modification-hooks
                             agent-shell-context-image))
                (should (equal (get-text-property (1+ offset) prop)
                               (get-text-property offset prop original)))))))))))

(ert-deftest my/agent-shell-compose-fontification-does-not-hide-submitted-fences ()
  (my/agent-shell-test--isolated
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell))
           (draft "Explain `code`.\n\n```elisp\n(message \"hello\")\n```")
           sent)
      (with-current-buffer viewport
        (insert draft)
        (font-lock-ensure)
        (cl-letf (((symbol-function 'agent-shell-viewport--busy-p) (lambda (&rest _) nil))
                  ((symbol-function 'agent-shell--insert-to-shell-buffer)
                   (lambda (&rest args) (setq sent args))))
          ;; Exercise the real default submit/view transition and prompt echo,
          ;; stubbing only the final shell transport boundary.
          (let ((agent-shell-viewport-dismiss-on-send nil))
            (agent-shell-viewport-compose-send)))
        (should (equal (plist-get sent :text) draft))
        (should (plist-get sent :submit))
        (should (eq major-mode 'agent-shell-viewport-view-mode))
        (goto-char (point-min))
        (search-forward "```elisp")
        (should-not (invisible-p (1- (point))))
        (dotimes (offset (length draft))
          (should-not (get-text-property offset 'invisible (plist-get sent :text))))))))

(ert-deftest my/agent-shell-compose-markdown-draft-view-round-trip ()
  (my/agent-shell-test--isolated
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell))
           (draft "Keep `inline`.\n\n```elisp\n(message \"draft\")\n```\n"))
      (with-current-buffer viewport
        (insert draft)
        (goto-char 8)
        (font-lock-ensure)
        ;; Keep native snapshot/restore paths; supply only a history item.
        (cl-letf (((symbol-function 'shell-maker-history-position)
                   (lambda () '((:current . 1) (:total . 1))))
                  ((symbol-function 'agent-shell-goto-last-interaction) #'ignore)
                  ((symbol-function 'agent-shell-interaction-at-point)
                   (lambda () '((:prompt . "Question") (:response . "Response")))))
          (agent-shell-viewport-compose-peek-last))
        (should (eq major-mode 'agent-shell-viewport-view-mode))
        (should-not (local-variable-p 'markdown-fontify-code-blocks-natively))
        (should-not (eq syntax-propertize-function #'markdown-syntax-propertize))
        (should-not (memq #'markdown-font-lock-extend-region font-lock-extend-region-functions))
        (save-window-excursion
          (agent-shell-viewport--show-buffer :shell-buffer shell :edit t))
        (should (eq major-mode 'agent-shell-viewport-edit-mode))
        ;; Native restore currently prefixes a newline to snapshots.
        (should (equal (string-trim-left (buffer-substring-no-properties
                                         (point-min) (point-max)) "\n") draft))
        (should (= (point) 8))
        (font-lock-ensure)
        (should (memq 'markdown-inline-code-face (my/agent-shell-test--faces-at "inline")))
        (should-not agent-shell-viewport--compose-snapshot)))))

(ert-deftest my/agent-shell-compose-markdown-send-and-queue ()
  (my/agent-shell-test--isolated
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell))
           (draft "Explain `code`.\n\n```elisp\n(message \"hello\")\n```"))
      (dolist (busy '(nil t))
        (let (sent queued)
          (with-current-buffer viewport
            (my/agent-shell-test--markdown-compose)
            (insert draft)
            (font-lock-ensure)
            (cl-letf (((symbol-function 'agent-shell-viewport--busy-p) (lambda (&rest _) busy))
                      ((symbol-function 'agent-shell--insert-to-shell-buffer)
                       (lambda (&rest args) (setq sent args)))
                      ((symbol-function 'agent-shell--busy-submit)
                       (lambda (&rest args) (setq queued args))))
              (agent-shell-viewport-compose-send t))
            (should (equal (plist-get (if busy queued sent) (if busy :prompt :text)) draft))
            (should-not (if busy sent queued))
            (unless busy (should (plist-get sent :submit)))
            (should (eq major-mode 'agent-shell-viewport-edit-mode))
            (should (string-empty-p (string-trim (buffer-string))))))))))

(defun my/agent-shell-test--reply-view (response snapshot)
  "Show RESPONSE in the current native viewport with parked SNAPSHOT."
  (agent-shell-viewport-view-mode)
  (agent-shell-viewport--initialize
   :prompt "Fixture prompt\n\n"
   :response (propertize response 'display "rendered" 'invisible t
                         'wrap-prefix "response indent" 'face 'bold))
  (setq agent-shell-viewport--compose-snapshot snapshot)
  (goto-char (or (agent-shell-viewport--response-start) (point-max))))

(ert-deftest my/agent-shell-viewport-replies-respect-destination-markup ()
  (dolist (markup '(org markdown))
    (dolist (command '(agent-shell-viewport-reply agent-shell-viewport-quote-reply))
      (dolist (with-draft '(nil t))
        (my/agent-shell-test--isolated
          (let* ((agent-shell-compose-markup markup)
                 (shell (my/agent-shell-test--shell))
                 (viewport (agent-shell-viewport--buffer :shell-buffer shell))
                 (draft (propertize "Saved draft [image]" 'display "draft preview"
                                    'agent-shell-context-image 'fixture))
                 (snapshot (when with-draft `((:content . ,draft) (:location . 3)))))
            (dolist (body '("  **bold** /italic/ `code` [[file:test][link]]  "
                            "λ\n\n> nested\n```text\nbody\n```\n" ""))
              (save-window-excursion
                (switch-to-buffer viewport)
                (my/agent-shell-test--reply-view
                 (if (eq command 'agent-shell-viewport-reply)
                     (concat "BEFORE" body "AFTER") body)
                 snapshot)
                (when (eq command 'agent-shell-viewport-reply)
                  (forward-char (length "BEFORE"))
                  (push-mark (+ (point) (length body)) t t)
                  (when (string-empty-p body) (deactivate-mark t)))
                ;; Changing the default must not change this viewport's choice.
                (let ((agent-shell-compose-markup (if (eq markup 'org) 'markdown 'org))
                      (transient-mark-mode t))
                  (cl-letf (((symbol-function 'agent-shell--send-request)
                             (lambda (&rest _) (ert-fail "Reply submitted a prompt")))
                            ((symbol-function 'agent-shell-viewport-compose-send)
                             (lambda (&rest _) (ert-fail "Reply invoked send"))))
                    (call-interactively command)))
                (let* ((text (string-trim body))
                       ;; An empty region is no selection, unlike a whole empty
                       ;; response, which upstream deliberately quotes.
                       (quoted (or (eq command 'agent-shell-viewport-quote-reply)
                                   (not (string-empty-p body))))
                       (quote (when quoted
                                (if (eq markup 'org)
                                    (concat "#+begin_quote\n" text "\n#+end_quote")
                                  (agent-shell--block-quote text))))
                       (expected (concat "\n" draft)))
                  (unless with-draft (setq expected "\n"))
                  (when quoted
                    (setq expected (concat expected (when with-draft "\n\n") quote "\n\n")))
                  (should (eq major-mode 'agent-shell-viewport-edit-mode))
                  (should (eq (agent-shell-compose-selected-markup) markup))
                  (should (equal (buffer-substring-no-properties (point-min) (point-max))
                                 (substring-no-properties expected)))
                  (should-not agent-shell-viewport--compose-snapshot)
                  (should (= (point) (point-max)))
                  (should agent-shell-viewport--peek-location)
                  (when with-draft
                    (should (equal-including-properties
                             (buffer-substring 2 (+ 2 (length draft))) draft)))
                  (when quoted
                    (let* ((beg (- (point-max) (length quote) 2))
                           (inserted (buffer-substring beg (+ beg (length quote)))))
                      (should (equal-including-properties inserted quote)))))))))))))

(ert-deftest my/agent-shell-viewport-org-unsafe-reply-preserves-view-and-draft ()
  (dolist (command '(agent-shell-viewport-reply agent-shell-viewport-quote-reply))
    (dolist (body '("before\n#+END_QUOTE\nafter" "* Heading"
                    "#+begin_src org\n#+end_quote\n#+end_src"))
      (my/agent-shell-test--isolated
        (let* ((agent-shell-compose-markup 'org)
               (shell (my/agent-shell-test--shell))
               (viewport (agent-shell-viewport--buffer :shell-buffer shell)))
          (save-window-excursion
            (switch-to-buffer viewport)
            (my/agent-shell-test--reply-view body
             `((:content . ,(propertize "Saved image draft" 'display "image"
                                       'agent-shell-context-image 'fixture))
               (:location . 3)))
            (push-mark (point-max) t t)
            (let ((before (buffer-string)) (pos (point))
                  (snapshot agent-shell-viewport--compose-snapshot)
                  (peek agent-shell-viewport--peek-location)
                  (shell-pos (with-current-buffer shell (point)))
                  (formatter (symbol-function 'agent-shell--block-quote))
                  (transient-mark-mode t))
              (should-error (call-interactively command) :type 'user-error)
              (should (eq major-mode 'agent-shell-viewport-view-mode))
              (should (equal-including-properties (buffer-string) before))
              (should (= (point) pos))
              (should (eq agent-shell-viewport--compose-snapshot snapshot))
              (should (eq agent-shell-viewport--peek-location peek))
              (should (= (with-current-buffer shell (point)) shell-pos))
              (should (eq (symbol-function 'agent-shell--block-quote) formatter)))))))))

(ert-deftest my/agent-shell-viewport-markdown-quotes-org-delimiters-unchanged ()
  (my/agent-shell-test--isolated
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell))
           (body "* Heading\n#+end_quote"))
      (save-window-excursion
        (switch-to-buffer viewport)
        (my/agent-shell-test--reply-view body nil)
        (agent-shell-viewport-quote-reply)
        (should (equal-including-properties
                 (buffer-substring 2 (point-max))
                 (concat (agent-shell--block-quote body) "\n\n")))))))

(ert-deftest my/agent-shell-quote-exact-text-and-editable-draft ()
  (my/agent-shell-test--isolated
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell)))
      (cl-letf (((symbol-function 'agent-shell-project-buffers) (lambda () (list shell)))
                ((symbol-function 'agent-shell--send-request)
                 (lambda (&rest _) (ert-fail "Quote submitted a prompt"))))
        (dolist (text '("-  old\n+  new" "  partial  " "a\n\nb\n" "\tλ\n> nested"
                        "```\n````"))
          (with-current-buffer viewport
            (my/agent-shell-test--markdown-compose)
            (erase-buffer)
            (insert "Existing draft"))
          (save-window-excursion
            ;; Select only the interior; neither surrounding text nor face
            ;; properties should become part of the quote.
            (with-temp-buffer
              (insert "BEFORE" (propertize text 'face 'bold) "AFTER")
              (goto-char (+ (point-min) 6))
              (push-mark (+ (point) (length text)) t t)
              (let ((transient-mark-mode t))
                (call-interactively #'my/agent-shell-quote-region)))
            (with-current-buffer viewport
              (should (derived-mode-p 'agent-shell-viewport-edit-mode))
              ;; Native append leaves a blank line for a question above the quote.
              (should (equal (buffer-substring-no-properties (point-min) (point-max))
                             (let ((fence (if (string-match-p "````" text) "`````" "```")))
                               (concat "Existing draft\n\n\n\n" fence "diff\n" text
                                       (unless (string-suffix-p "\n" text) "\n")
                                       fence "\n\n"))))
              (should (= (point) (point-max)))
              (insert "Explain this change.")
              (should (string-suffix-p "\n\nExplain this change." (buffer-string))))))))))

(ert-deftest my/agent-shell-quote-fontifies-as-diff ()
  (my/agent-shell-test--isolated
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell)))
      (cl-letf (((symbol-function 'agent-shell-project-buffers) (lambda () (list shell))))
        (save-window-excursion
          (my/agent-shell-test--region "@@ -1 +1 @@\n-old\n+new"
            (my/agent-shell-quote-region))))
      (with-current-buffer viewport
        (font-lock-ensure)
        (should (memq 'diff-removed (my/agent-shell-test--faces-at "old")))
        (should (memq 'diff-added (my/agent-shell-test--faces-at "new")))))))

(ert-deftest my/agent-shell-quote-restores-view-mode-draft-while-busy ()
  (my/agent-shell-test--isolated
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell)))
      (with-current-buffer viewport
        (agent-shell-viewport-view-mode)
        (setq agent-shell-viewport--compose-snapshot
              '((:content . "Saved draft") (:location . 3))))
      (cl-letf (((symbol-function 'agent-shell-project-buffers) (lambda () (list shell)))
                ((symbol-function 'agent-shell-viewport--busy-p) (lambda () t))
                ((symbol-function 'agent-shell--send-request)
                 (lambda (&rest _) (ert-fail "Quote submitted while busy"))))
        (save-window-excursion
          (my/agent-shell-test--region "+ change"
            (my/agent-shell-quote-region)))
        (with-current-buffer viewport
          (should (derived-mode-p 'agent-shell-viewport-edit-mode))
          (should (equal (buffer-substring-no-properties (point-min) (point-max))
                         "\nSaved draft\n\n\n\n```diff\n+ change\n```\n\n"))
          (should (= (point) (point-max)))
          (should-not agent-shell-viewport--compose-snapshot))))))

(ert-deftest my/agent-shell-quote-routes-to-worktree-or-chosen-session ()
  (my/agent-shell-test--isolated
    (pcase-let* ((`(,main ,task) (my/agent-shell-test--repo root))
                 (default-directory (file-name-as-directory main))
                 (other (my/agent-shell-test--shell))
                 (default-directory (file-name-as-directory task))
                 (local (my/agent-shell-test--shell))
                 (selected nil)
                 (inserted nil))
      (cl-letf (((symbol-function 'agent-shell-insert)
                 (lambda (&rest args) (setq inserted (plist-get args :shell-buffer)) nil))
                ((symbol-function 'completing-read)
                 (lambda (_prompt candidates &rest _)
                   (setq selected t)
                   (seq-find (lambda (name)
                               (string-prefix-p "main " name))
                             (all-completions "" candidates)))))
        (my/agent-shell-test--region "change"
          (my/agent-shell-quote-region)
          (should (eq inserted local))
          (should-not selected)
          (my/agent-shell-quote-region t)
          (should selected)
          (should (eq inserted other))
          (setq selected nil inserted nil)
          (let ((default-directory (file-name-as-directory root)))
            (my/agent-shell-quote-region))
          (should selected)
          (should (eq inserted other)))))))

(ert-deftest my/agent-shell-quote-errors-and-cancellation-do-not-insert ()
  (my/agent-shell-test--isolated
    (cl-letf (((symbol-function 'agent-shell-insert)
               (lambda (&rest _) (ert-fail "Unexpected insertion"))))
      (with-temp-buffer
        (should-error (my/agent-shell-quote-region) :type 'user-error))
      (my/agent-shell-test--region "change"
        ;; No existing session: the chooser must error, not create one.
        (cl-letf (((symbol-function 'agent-shell--start)
                   (lambda (&rest _) (ert-fail "Quote started a session"))))
          (should-error (my/agent-shell-quote-region) :type 'user-error)
          (should-error (my/agent-shell-quote-region t) :type 'user-error)))
      (let* ((shell (my/agent-shell-test--shell))
             (viewport (agent-shell-viewport--buffer :shell-buffer shell)))
        (with-current-buffer viewport (insert "Keep draft"))
        (cl-letf (((symbol-function 'completing-read)
                   (lambda (&rest _) (signal 'quit nil))))
          (my/agent-shell-test--region "change"
            (should (eq (condition-case nil
                            (my/agent-shell-quote-region t)
                          (quit 'cancelled))
                        'cancelled))
            (should (equal (buffer-string) "change"))
            (should (use-region-p))))
        (with-current-buffer viewport (should (equal (buffer-string) "Keep draft")))))))

(ert-deftest my/agent-shell-artifact-paths-and-bindings ()
  (my/agent-shell-test--isolated
    (should (eq agent-shell-dot-subdir-function #'my/agent-shell--dot-subdir))
    (should (equal (lookup-key agent-shell-viewport-edit-mode-map (kbd "C-c C-y"))
                   #'agent-shell-send-clipboard-image))
    (should (eq (lookup-key agent-shell-viewport-edit-mode-map (kbd "C-c C-s"))
                (when (eq system-type 'darwin) #'agent-shell-send-screenshot)))
    (when (eq system-type 'darwin)
      (should (equal agent-shell-screenshot-command '("/usr/sbin/screencapture" "-i"))))
    (dolist (cwd (list root "/rpc:user@fixture.invalid:/srv/repo/"))
      (let ((default-directory cwd))
        (should (equal (funcall agent-shell-dot-subdir-function "screenshots")
                       (expand-file-name "screenshots" my/agent-shell-directory)))
        (should-not (file-remote-p (my/agent-shell--transcript-file-path)))))
    (should-not (file-exists-p my/agent-shell-directory))
    (should-not (file-exists-p my/agent-shell-transcript-directory))))

(ert-deftest my/agent-shell-attachments-preserve-draft-and-clean-worktree ()
  (my/agent-shell-test--isolated
    (pcase-let* ((`(,source ,task) (my/agent-shell-test--repo root))
                 (default-directory (file-name-as-directory task))
                 (exclude (expand-file-name ".git/info/exclude" source))
                 (before (with-temp-buffer (insert-file-contents exclude) (buffer-string)))
                 (shell (my/agent-shell-test--shell))
                 (viewport (agent-shell-viewport--buffer :shell-buffer shell))
                 (real-call-process (symbol-function 'call-process))
                 (real-executable-find (symbol-function 'executable-find)))
      (cl-letf (((symbol-function 'window-system) (lambda (&optional _) 'fixture))
                ((symbol-function 'executable-find)
                 (lambda (name &rest args)
                   (cond ((equal name "pngpaste") "/fixture/pngpaste")
                         ((member name '("wl-paste" "xclip" "powershell")) nil)
                         (t (apply real-executable-find name args)))))
                ((symbol-function 'call-process)
                 (lambda (program &rest args)
                   (if (equal (file-name-nondirectory program) "git")
                       (apply real-call-process program args)
                     (should (member program '("pngpaste" "/usr/sbin/screencapture")))
                     (my/agent-shell-test--write-png (car (last args)))
                     0)))
                ((symbol-function 'agent-shell--display-buffer) #'ignore)
                ((symbol-function 'agent-shell--send-request)
                 (lambda (&rest _) (ert-fail "Attachment submitted a prompt"))))
        (with-current-buffer viewport
          (my/agent-shell-test--markdown-compose)
          (erase-buffer)
          (insert "Existing draft")
          (agent-shell-send-clipboard-image)
          (let ((agent-shell-screenshot-command '("/usr/sbin/screencapture" "-i")))
            (agent-shell-send-screenshot))
          (should (derived-mode-p 'agent-shell-viewport-edit-mode))
          (should (string-prefix-p "Existing draft" (buffer-string)))
          (should (= 2 (length (agent-shell--parse-file-mentions (buffer-string)))))
          ;; Still editable; no submission was needed to append more text.
          (goto-char (point-max))
          (insert "\nPlease explain this image.")
          (dolist (mention (agent-shell--parse-file-mentions (buffer-string)))
            (let ((path (map-elt mention :path)))
              (should (file-in-directory-p path my/agent-shell-directory))
              (should-not (file-remote-p path)))))
        (should (equal "" (my/agent-shell-test--git task "status" "--porcelain" "--untracked-files=all")))
        (should-not (file-exists-p (expand-file-name ".agent-shell" task)))
        (should (equal before (with-temp-buffer (insert-file-contents exclude) (buffer-string))))))))

(ert-deftest my/agent-shell-attachment-failures-leave-draft-intact ()
  (my/agent-shell-test--isolated
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell))
           (agent-shell-screenshot-command '("fixture-capture")))
      (cl-letf (((symbol-function 'window-system) (lambda (&optional _) 'fixture))
                ((symbol-function 'agent-shell--send-request)
                 (lambda (&rest _) (ert-fail "Failure submitted a prompt"))))
        (with-current-buffer viewport
          (my/agent-shell-test--markdown-compose)
          (erase-buffer)
          (insert "Keep this draft")
          ;; Nonzero capture, cancellation with no output, and empty output.
          (dolist (result '(failure cancelled empty))
            (cl-letf (((symbol-function 'call-process)
                       (lambda (_program &rest args)
                         (when (eq result 'empty)
                           (write-region "" nil (car (last args)) nil 'silent))
                         (if (eq result 'failure) 1 0))))
              (should-error (agent-shell-send-screenshot))
              (should (equal "Keep this draft" (buffer-string)))))
          ;; Missing tool, tool error (including non-image clipboard), and empty PNG.
          (dolist (result '(missing failure empty))
            (cl-letf (((symbol-function 'executable-find)
                       (lambda (name &rest _)
                         (when (and (not (eq result 'missing)) (equal name "pngpaste"))
                           "/fixture/pngpaste")))
                      ((symbol-function 'call-process)
                       (lambda (_program &rest args)
                         (when (eq result 'empty)
                           (write-region "" nil (car (last args)) nil 'silent))
                         (if (eq result 'failure) 1 0))))
              (should-error (agent-shell-send-clipboard-image))
              (should (equal "Keep this draft" (buffer-string))))))))))

(ert-deftest my/agent-shell-wayland-handler-writes-fixture-bytes ()
  (my/agent-shell-test--isolated
    (let ((destination (agent-shell--dot-subdir "screenshots")))
      (cl-letf (((symbol-function 'executable-find)
                 (lambda (name &rest _) (when (equal name "wl-paste") "/fixture/wl-paste")))
                ((symbol-function 'call-process)
                 (lambda (program infile output _display &rest args)
                   (should (equal program "wl-paste"))
                   (should-not infile)
                   (should (equal output '(t nil)))
                   (should (equal args '("--type" "image/png")))
                   (insert my/agent-shell-test--png)
                   0)))
        (let ((path (agent-shell--save-clipboard-image :destination-dir destination)))
          (with-temp-buffer
            (set-buffer-multibyte nil)
            (insert-file-contents-literally path)
            (should (equal my/agent-shell-test--png (buffer-string)))))))))

(ert-deftest my/agent-shell-local-images-embed-bytes-for-local-and-rpc-agents ()
  (my/agent-shell-test--isolated
    (let ((image (expand-file-name "fixture.png" root)))
      (my/agent-shell-test--write-png image)
      (dolist (cwd (list root "/rpc:user@fixture.invalid:/srv/repo/"))
        (let ((agent-shell-cwd-function (lambda () cwd))
              (agent-shell--state '((:prompt-capabilities . ((:image . t))))))
          (cl-letf (((symbol-function 'tramp-maybe-open-connection)
                     (lambda (&rest _) (ert-fail "Image encoding attempted a remote connection"))))
            (let* ((blocks (agent-shell--build-content-blocks
                            (concat "Explain " (agent-shell--file-mention image))))
                   (block (seq-find (lambda (item) (equal (map-elt item 'type) "image")) blocks)))
              (should block)
              (should (equal (map-elt block 'mimeType) "image/png"))
              (should (equal (base64-decode-string (map-elt block 'data)) my/agent-shell-test--png))
              ;; Optional fixture artifact for the installed Pi ACP translator check.
              (when-let* ((output (getenv "MY_AGENT_SHELL_IMAGE_BLOCKS")))
                (with-temp-file output
                  (insert (json-encode (vconcat blocks))))))))))))

(ert-deftest my/agent-shell-gc-configured-mode-and-settings ()
  (my/agent-shell-test--isolated
    ;; Exercise the actual :config enablement, not a mocked mode call.
    (load "my-emacs-agents" nil t)
    (should agent-shell-gc-mode)
    (should (timerp agent-shell-gc--timer))
    (should (agent-shell-gc--in-grace-p))
    (should (= agent-shell-gc-idle-session-ttl (* 4 86400)))
    (should-not agent-shell-gc-idle-worktree-ttl)
    (should (= agent-shell-gc-poll-interval 60))
    (should (= agent-shell-gc-grace 300))
    (should-not agent-shell-gc-delete-worktree-branch)
    (should-not agent-shell-gc-dry-run)
    (should (equal agent-shell-gc-session-protect-functions
                   '(my/agent-shell-gc-protect-in-flight-p
                     my/agent-shell-gc-protect-queued-input-p
                     agent-shell-gc-protect-pending-input-p
                     my/agent-shell-gc-protect-viewport-draft-p
                     agent-shell-gc-protect-kept-p)))
    (should (eq agent-shell-preferred-agent-config 'pi))
    (should agent-shell-prefer-viewport-interaction)
    (should agent-shell-tramp-mode)
    (should (eq agent-shell-transcript-file-path-function
                #'my/agent-shell--transcript-file-path))))

(ert-deftest my/agent-shell-gc-protects-busy-blocked-and-unknown-status ()
  (my/agent-shell-test--isolated
    (agent-shell-gc-mode 1)
    (let ((shell (my/agent-shell-test--shell)))
      (my/agent-shell-test--expire shell)
      ;; Use the pinned public status implementation, including its busy guard.
      (dolist (blocked '(nil permission elicitation))
        (cl-letf (((symbol-function 'shell-maker-busy) (lambda () t))
                  ((symbol-function 'agent-shell--permission-pending-p)
                   (lambda (&rest _) (eq blocked 'permission)))
                  ((symbol-function 'agent-shell-elicitation--pending-p)
                   (lambda (&rest _) (eq blocked 'elicitation))))
          (should (eq (agent-shell-status :shell-buffer shell)
                      (if blocked 'blocked 'busy)))
          (agent-shell-gc--sweep-sessions)
          (should (buffer-live-p shell))))
      (cl-letf (((symbol-function 'agent-shell-status)
                 (lambda (&rest _) (error "Unknown status"))))
        (agent-shell-gc--sweep-sessions)
        (should (buffer-live-p shell))))))

(ert-deftest my/agent-shell-gc-ready-session-with-queued-input-is-protected ()
  (my/agent-shell-test--isolated
    (agent-shell-gc-mode 1)
    (let ((shell (my/agent-shell-test--shell)))
      (my/agent-shell-test--expire shell)
      (with-current-buffer shell
        (setf (map-elt agent-shell--state :pending-prompts) '("Unsent queued prompt")))
      (should (eq (agent-shell-status :shell-buffer shell) 'ready))
      (should (eq (agent-shell-gc--protected-by shell)
                  #'my/agent-shell-gc-protect-queued-input-p))
      (agent-shell-gc--sweep-sessions)
      (should (buffer-live-p shell))
      (with-current-buffer shell
        (setf (map-elt agent-shell--state :pending-prompts) nil))
      (agent-shell-gc--sweep-sessions)
      (should-not (buffer-live-p shell)))))

(ert-deftest my/agent-shell-gc-drafts-pin-and-viewport-activity ()
  (my/agent-shell-test--isolated
    (agent-shell-gc-mode 1)
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell :existing-only t)))
      (should (buffer-live-p viewport))
      (my/agent-shell-test--expire shell)
      (with-current-buffer viewport (insert "Unsent draft"))
      (should (my/agent-shell-gc-protect-viewport-draft-p shell))
      (agent-shell-gc--sweep-sessions)
      (should (buffer-live-p shell))
      ;; A draft stashed while viewing output is still work worth keeping.
      (with-current-buffer viewport
        (setq agent-shell-viewport--compose-snapshot '((:content . "Saved draft")))
        (agent-shell-viewport-view-mode))
      (should (my/agent-shell-gc-protect-viewport-draft-p shell))
      (with-current-buffer viewport
        (setq agent-shell-viewport--compose-snapshot nil)
        (my/agent-shell-test--markdown-compose)
        (insert "  \n"))
      (should-not (my/agent-shell-gc-protect-viewport-draft-p shell))
      (with-current-buffer shell
        (goto-char (point-max))
        (insert "Shell draft"))
      (should (agent-shell-gc-protect-pending-input-p shell))
      (agent-shell-gc--sweep-sessions)
      (should (buffer-live-p shell))
      (with-current-buffer shell
        (delete-region (marker-position (cdr comint-last-prompt)) (point-max)))
      (with-current-buffer viewport (agent-shell-gc-toggle-keep))
      (agent-shell-gc--sweep-sessions)
      (should (buffer-live-p shell))
      (with-current-buffer viewport
        (agent-shell-gc-toggle-keep)
        (run-hooks 'post-command-hook))
      (should (< (agent-shell-gc--idle shell) 5))
      (agent-shell-gc--sweep-sessions)
      (should (buffer-live-p shell)))))

(ert-deftest my/agent-shell-gc-closes-visible-session-process-and-viewport-only ()
  (my/agent-shell-test--isolated
    (agent-shell-gc-mode 1)
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell :existing-only t))
           (client (acp-make-client :command "cat" :context-buffer shell))
           (process (make-process :name "gc-fixture-client" :command '("cat") :noquery t))
           (transcript (with-current-buffer shell agent-shell--transcript-file))
           (saved-session (expand-file-name "saved-session.json" root)))
      (setf (map-elt client :process) process)
      (with-current-buffer shell
        (setf (map-elt agent-shell--state :client) client)
        (should-not agent-shell--pending-directory-cleanup)
        (agent-shell--append-transcript :text "Keep transcript\n" :file-path transcript))
      (write-region "Persisted agent session" nil saved-session)
      (save-window-excursion
        ;; Visible shell and viewport are both eligible after the TTL.
        (dolist (buffer (list shell viewport))
          (set-window-buffer (selected-window) buffer)
          (should (get-buffer-window buffer))
          (should-not (agent-shell-gc--protected-by shell)))
        (my/agent-shell-test--expire shell)
        (should (process-live-p process))
        (agent-shell-gc-now))
      (should-not (buffer-live-p shell))
      (should-not (buffer-live-p viewport))
      ;; ACP asks the subprocess to exit, then reaps it asynchronously.
      (with-timeout ((1+ acp--shutdown-grace-period))
        (while (process-live-p process)
          (accept-process-output nil 0.05)))
      (should-not (process-live-p process))
      (should (file-exists-p transcript))
      (should (equal (with-temp-buffer (insert-file-contents saved-session) (buffer-string))
                     "Persisted agent session"))
      (should (file-directory-p root)))))

(ert-deftest my/agent-shell-gc-native-temporary-directory-cleanup ()
  (my/agent-shell-test--isolated
    (agent-shell-gc-mode 1)
    (let ((shell (my/agent-shell-test--shell))
          (temporary-session (expand-file-name "temporary-session" root)))
      (make-directory temporary-session)
      ;; Only agent-shell's explicit temporary-session marker causes this.
      (with-current-buffer shell
        (setq agent-shell--pending-directory-cleanup temporary-session))
      (my/agent-shell-test--expire shell)
      (agent-shell-gc--sweep-sessions)
      (should-not (file-exists-p temporary-session))
      (should (file-directory-p root)))))

(ert-deftest my/agent-shell-gc-session-cleanup-preserves-worktree-and-branch ()
  (dolist (bare '(nil t))
    (my/agent-shell-test--isolated
      (pcase-let* ((`(,source ,task) (my/agent-shell-test--repo root bare))
                   (default-directory (file-name-as-directory task)))
        (agent-shell-gc-mode 1)
        (let* ((shell (my/agent-shell-test--shell))
               (transcript (buffer-local-value 'agent-shell--transcript-file shell)))
          ;; Seed an ancient entry too: even tracked worktrees cannot be removed.
          (puthash (agent-shell-gc--normalize-dir task)
                   (list (cons :last-activity 0) (cons :repo source)
                         (cons :branch "task") (cons :origin 'session))
                   agent-shell-gc--worktrees)
          (my/agent-shell-test--expire shell)
          (cl-letf (((symbol-function 'agent-shell-gc--collect-worktree)
                     (lambda (&rest _) (ert-fail "Worktree collection is disabled"))))
            (agent-shell-gc-now))
          (should-not (buffer-live-p shell))
          (should (file-exists-p (expand-file-name ".git" task)))
          (should (file-directory-p source))
          (should (equal (my/agent-shell-test--git source "branch" "--format=%(refname:short)"
                                                 "--list" "task") "task"))
          (should (file-exists-p transcript)))))))

(ert-deftest my/agent-shell-gc-session-cleanup-with-rpc-cwd ()
  (my/agent-shell-test--isolated
    (agent-shell-gc-mode 1)
    (let* ((shell (my/agent-shell-test--shell))
           (transcript (buffer-local-value 'agent-shell--transcript-file shell))
           (remote "/rpc:gc-fixture.invalid:/srv/task/")
           (lookups 0))
      (with-current-buffer shell (setq default-directory remote))
      (my/agent-shell-test--expire shell)
      ;; Worktree resolution is unsupported and deletion disabled.  Simulate
      ;; its nil result at that boundary, without touching a remote filesystem.
      (cl-letf (((symbol-function 'agent-shell-gc--worktree-info)
                 (lambda (dir)
                   (should (equal dir remote))
                   (cl-incf lookups)
                   nil)))
        (agent-shell-gc-now))
      (should (> lookups 0))
      (should-not (buffer-live-p shell))
      (should (file-exists-p transcript)))))

(ert-deftest my/agent-shell-gc-rpc-stat-connection-error-preserves-tracking ()
  (require 'tramp-rpc)
  (my/agent-shell-test--isolated
    (let ((remote "/rpc:gc-fixture.invalid:/srv/task")
          (remote-file-name-inhibit-cache t)
          (calls 0))
      (puthash remote '((:last-activity . 1)) agent-shell-gc--worktrees)
      ;; Exercise pinned RPC's real file-directory-p/stat error conversion.
      ;; Replace only the transport, never connect to a host.
      (cl-letf (((symbol-function 'tramp-rpc--call)
                 (lambda (&rest _)
                   (cl-incf calls)
                   (signal 'file-error '("GC fixture connection unavailable")))))
        (should-error (agent-shell-gc--prune) :type 'file-error))
      (should (> calls 0))
      (should (gethash remote agent-shell-gc--worktrees)))))

(ert-deftest my/agent-shell-gc-unavailable-directory-tracking-is-best-effort ()
  (my/agent-shell-test--isolated
    (let ((remote "/rpc:offline.invalid:/srv/task"))
      (puthash remote '((:last-activity . 1)) agent-shell-gc--worktrees)
      ;; A signalled connection failure aborts pruning without dropping state.
      (cl-letf (((symbol-function 'file-directory-p)
                 (lambda (_) (signal 'file-error '("Connection unavailable")))))
        (should-error (agent-shell-gc--prune) :type 'file-error))
      (should (gethash remote agent-shell-gc--worktrees))
      ;; Accepted upstream limitation: a nil probe is interpreted as absence.
      ;; This test does not assert that real RPC connection errors return nil.
      (cl-letf (((symbol-function 'file-directory-p) (lambda (_) nil)))
        (agent-shell-gc--prune))
      (should-not (gethash remote agent-shell-gc--worktrees)))))

(ert-deftest my/agent-shell-compose-org-send-queue-and-echo ()
  (my/agent-shell-test--isolated
    (let* ((agent-shell-compose-markup 'org)
           (shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell))
           (draft "Explain ~code~.\n\n#+begin_src emacs-lisp\n(message \"hello\")\n#+end_src"))
      (dolist (busy '(nil t))
        (let (sent queued)
          (with-current-buffer viewport
            (agent-shell-viewport-edit-mode)
            (insert draft) (font-lock-ensure)
            (cl-letf (((symbol-function 'agent-shell-viewport--busy-p) (lambda (&rest _) busy))
                      ((symbol-function 'agent-shell--insert-to-shell-buffer)
                       (lambda (&rest args) (setq sent args)))
                      ((symbol-function 'agent-shell--busy-submit)
                       (lambda (&rest args) (setq queued args))))
              (agent-shell-viewport-compose-send t))
            (let ((text (plist-get (if busy queued sent) (if busy :prompt :text))))
              (should (equal text draft))
              (dotimes (n (length text))
                (should-not (get-text-property n 'invisible text))
                (should-not (get-text-property n 'org-src-invisible text))))
            (should-not (if busy sent queued))
            (should (eq major-mode 'agent-shell-viewport-edit-mode))
            (should (string-empty-p (string-trim (buffer-string)))))))
      (with-current-buffer viewport
        (insert draft) (font-lock-ensure)
        (cl-letf (((symbol-function 'agent-shell-viewport--busy-p) (lambda (&rest _) nil))
                  ((symbol-function 'agent-shell--insert-to-shell-buffer) #'ignore))
          (let ((agent-shell-viewport-dismiss-on-send nil))
            (agent-shell-viewport-compose-send)))
        (should (eq major-mode 'agent-shell-viewport-view-mode))
        (goto-char (point-min)) (search-forward "#+begin_src")
        (should-not (invisible-p (1- (point))))))))

(ert-deftest my/agent-shell-compose-org-draft-view-round-trip ()
  (my/agent-shell-test--isolated
    (let* ((agent-shell-compose-markup 'org)
           (shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell))
           (draft "Keep ~code~.\n#+begin_src diff\n-old\n+new\n#+end_src\n"))
      (with-current-buffer viewport
        (insert draft) (goto-char 8) (font-lock-ensure)
        (let ((scratch agent-shell-compose--org-buffer)
              (agent-shell-compose-markup 'markdown))
          (cl-letf (((symbol-function 'shell-maker-history-position)
                     (lambda () '((:current . 1) (:total . 1))))
                    ((symbol-function 'agent-shell-goto-last-interaction) #'ignore)
                    ((symbol-function 'agent-shell-interaction-at-point)
                     (lambda () '((:prompt . "Question") (:response . "Response")))))
            (agent-shell-viewport-compose-peek-last))
          (should (eq major-mode 'agent-shell-viewport-view-mode))
          (should-not (buffer-live-p scratch))
          (save-window-excursion
            (agent-shell-viewport--show-buffer :shell-buffer shell :edit t))
          (should (eq (agent-shell-compose-selected-markup) 'org))
          (should (equal (string-trim-left (buffer-substring-no-properties
                                           (point-min) (point-max)) "\n") draft))
          (should (= (point) 8))
          (font-lock-ensure)
          (should (memq 'org-code (my/agent-shell-test--faces-at "code")))
          (should-not agent-shell-viewport--compose-snapshot))))))

(ert-deftest my/agent-shell-compose-org-preserves-native-attachments-and-layout ()
  (my/agent-shell-test--isolated
    (let* ((agent-shell-compose-markup 'org)
           (agent-shell-header-style 'text)
           (shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell)))
      (with-current-buffer viewport
        (agent-shell-viewport--initialize)
        (goto-char (point-max))
        (insert "#+begin_src emacs-lisp\n(message \"hello\")\n#+end_src\n\n")
        (cl-letf (((symbol-function 'agent-shell--load-image)
                   (lambda (&rest _) '(image :type png :data "fixture"))))
          (insert (agent-shell--get-files-context :files '("/fixture/image.png"))))
        (let ((original (buffer-string)))
          (dotimes (_ 2)
            (font-lock-flush) (font-lock-ensure)
            (dotimes (n (length original))
              (dolist (prop '(composition display invisible rear-nonsticky keymap
                             help-echo mouse-face pointer modification-hooks
                             cursor-intangible agent-shell-context-image))
                (should (equal (get-text-property (1+ n) prop)
                               (get-text-property n prop original)))))))
        (goto-char (point-max)) (insert "Editable draft")
        (should-not (get-text-property (1- (point)) 'cursor-intangible))
        ;; Native image modification hooks delete the entire attachment when
        ;; any character is removed.  The private parser must mirror that too.
        (goto-char (text-property-any (point-min) (point-max) 'agent-shell-context-image t))
        (delete-char 1)
        (font-lock-ensure)
        (let ((draft (buffer-substring-no-properties (point-min) (point-max))))
          (with-current-buffer agent-shell-compose--org-buffer
            (should (equal (buffer-substring-no-properties (point-min) (point-max)) draft))))))))

(ert-deftest my/agent-shell-quote-uses-org-destination-even-when-default-changes ()
  (my/agent-shell-test--isolated
    (let* ((agent-shell-compose-markup 'org)
           (shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell)))
      (with-current-buffer viewport
        (agent-shell-viewport-view-mode)
        (setq agent-shell-viewport--compose-snapshot
              '((:content . "Saved draft") (:location . 3))))
      (let ((agent-shell-compose-markup 'markdown))
        (cl-letf (((symbol-function 'agent-shell-project-buffers) (lambda () (list shell)))
                  ((symbol-function 'agent-shell-viewport--busy-p) (lambda () t))
                  ((symbol-function 'agent-shell--send-request)
                   (lambda (&rest _) (ert-fail "Quote submitted a prompt"))))
          (save-window-excursion
            (my/agent-shell-test--region "@@ -1 +1 @@\n-old\n+new"
              (my/agent-shell-quote-region)))
          (with-current-buffer viewport
            (should (equal (buffer-substring-no-properties (point-min) (point-max))
                           "\nSaved draft\n\n\n\n#+begin_src diff\n@@ -1 +1 @@\n-old\n+new\n#+end_src\n\n"))
            (should (= (point) (point-max)))
            (font-lock-ensure)
            (should (memq 'diff-removed (my/agent-shell-test--faces-at "old")))
            (should (memq 'diff-added (my/agent-shell-test--faces-at "new")))))))))

(ert-deftest my/agent-shell-quote-org-collision-does-not-touch-draft ()
  (my/agent-shell-test--isolated
    (let* ((agent-shell-compose-markup 'org)
           (shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell)))
      (with-current-buffer viewport (insert "Keep draft"))
      (cl-letf (((symbol-function 'agent-shell-project-buffers) (lambda () (list shell))))
        (my/agent-shell-test--region "#+end_src"
          (should-error (my/agent-shell-quote-region) :type 'user-error)))
      (with-current-buffer viewport (should (equal (buffer-string) "Keep draft"))))))

(ert-deftest my/agent-shell-compose-block-edit-binding ()
  (should (eq (lookup-key agent-shell-viewport-edit-mode-map (kbd "C-c '"))
              #'agent-shell-compose-block-edit))
  (should (eq (lookup-key agent-shell-viewport-edit-mode-map (kbd "C-c C-,"))
              #'agent-shell-compose-insert-source-block)))

(ert-deftest my/agent-shell-compose-language-mode-policy ()
  (should (eq (alist-get "go" agent-shell-compose-language-modes nil nil #'equal)
              'go-ts-mode))
  (should (eq (alist-get "yaml" agent-shell-compose-language-modes nil nil #'equal)
              'yaml-ts-mode))
  ;; Mirror the language module's choices for Markdown's mode resolver.
  (let ((auto-mode-alist (cons '("\\.go\\'" . go-ts-mode) auto-mode-alist))
        (major-mode-remap-alist (cons '(yaml-mode . yaml-ts-mode) major-mode-remap-alist)))
    (dolist (markup '(org markdown))
      (agent-shell-compose-test--with-composer markup
        (should (eq (agent-shell-compose-block-mode (list :markup markup :language "go"))
                    'go-ts-mode))
        (should (eq (agent-shell-compose-block-mode (list :markup markup :language "yaml"))
                    'yaml-ts-mode))))))

;; Completion owns the single embark-consult declaration and action registration.
(require 'my-emacs-completion)
(require 'embark-consult)

(defun my/agent-shell-test--grep-candidate (file line)
  "Construct a candidate with Consult's real formatter for FILE at LINE."
  (let* ((sink (consult--async-sink))
         (formatter (funcall (consult--grep-format (lambda (_) '(nil))) sink)))
    (funcall formatter 'setup)
    (funcall formatter "query")
    (funcall formatter (list (format "%s\0%d:match" file line)))
    (prog1 (car (funcall formatter nil))
      (funcall formatter 'destroy))))

(ert-deftest my/agent-shell-reference-file-grep-and-undo ()
  (my/agent-shell-test--isolated
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell))
           (search-directory (expand-file-name "elsewhere/" root))
           (embark--command 'consult-fd)
           (original "Before  after")
           (windows (window-list)))
      (make-directory search-directory)
      (with-current-buffer shell
        (setq-local agent-shell-cwd-function (lambda () default-directory)))
      (save-window-excursion
        (switch-to-buffer viewport)
        (buffer-enable-undo)
        (dolist (case '((file "src/my example.go" nil)
                        (file "../shared.go" nil)
                        (file "../~/notes.md" nil)
                        (file "~/notes.md" nil)
                        (file "$HOME/literal.go" nil)
                        (consult-grep "~/notes.md" 6)
                        (consult-grep "src/a:b.go" 42)
                        (consult-grep "src/my example.go" 7)))
          (erase-buffer)
          (insert original)
          (goto-char 8)
          (setq buffer-undo-list nil)
          (let* ((type (nth 0 case))
                 (file (nth 1 case))
                 (line (nth 2 case))
                 (target (if line (my/agent-shell-test--grep-candidate file line) file))
                 (embark--command (if line 'consult-ripgrep 'consult-fd))
                 (default-directory search-directory)
                 (absolute (expand-file-name (concat "./" file) search-directory))
                 (path (file-relative-name absolute root))
                 (path (if (string-prefix-p "~" path) (concat "./" path) path))
                 (reference (concat (agent-shell--file-mention path)
                                    (if line (format " (line %d)" line) ""))))
            (cl-letf (((symbol-function 'agent-shell-viewport-compose-send)
                       (lambda (&rest _) (ert-fail "Action submitted")))
                      ((symbol-function 'agent-shell--send-request)
                       (lambda (&rest _) (ert-fail "Action sent an ACP request"))))
              (let ((embark-target-finders (list (lambda () (cons type target)))))
                (embark--act #'my/agent-shell-insert-reference
                             (car (embark--targets)) t)))
            (should (equal (buffer-string) (concat "Before " reference " after")))
            (should (equal (mapcar (lambda (mention) (map-elt mention :path))
                                   (agent-shell--parse-file-mentions (buffer-string)))
                           (list path)))
            (should (equal (expand-file-name
                            (map-elt (car (agent-shell--parse-file-mentions (buffer-string)))
                                     :path)
                            root)
                           absolute))
            (should-not (file-exists-p absolute))
            (undo-boundary)
            (undo 1)
            (should (equal (buffer-string) original)))))
      (should (equal windows (window-list))))))

(ert-deftest my/agent-shell-reference-rejects-unsupported-targets ()
  (my/agent-shell-test--isolated
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell)))
      (with-current-buffer shell
        (setq-local agent-shell-cwd-function (lambda () root)))
      (save-window-excursion
        (switch-to-buffer viewport)
        (insert "Keep draft")
        (dolist (case '((consult-fd file "a.go" nil)
                        (find-file file "a.go" t)
                        (consult-fd file "/ssh:other:/a.go" t)
                        (consult-fd file "a\"b.go" t)
                        (consult-fd file "a\nb.go" t)
                        (consult-ripgrep consult-grep "a.go:42:no properties" t)
                        (consult-fd buffer "a.go" t)))
          (let ((embark--command (nth 0 case)))
            (should-error
             (embark--act #'my/agent-shell-insert-reference
                          (list :type (nth 1 case) :target (nth 2 case))
                          (nth 3 case))
             :type 'user-error))
          (should (equal (buffer-string) "Keep draft")))
        (let ((embark--command 'consult-fd)
              (default-directory "/ssh:other:/project/"))
          (should-error
           (embark--act #'my/agent-shell-insert-reference
                        '(:type file :target "a.go") t)
           :type 'user-error))
        (with-current-buffer shell
          ;; The startup hook does not change an existing shell's directory.
          (setq-local default-directory "/ssh:other:/project/"))
        (let ((embark--command 'consult-fd))
          (should-error
           (embark--act #'my/agent-shell-insert-reference
                        '(:type file :target "a.go") t)
           :type 'user-error))
        (should (equal (buffer-string) "Keep draft"))
        (with-temp-buffer
          (let ((embark--command 'consult-fd))
            (should-error
             (my/agent-shell--reference-action :type 'file :target "a.go" :quit t)
             :type 'user-error)))))))

(ert-deftest my/agent-shell-reference-action-maps ()
  (dolist (type '(file consult-grep))
    (should (eq (lookup-key (embark--action-keymap type nil) (kbd "@"))
                #'my/agent-shell-insert-reference)))
  (should-not (memq #'my/agent-shell-insert-reference embark-multitarget-actions)))

(ert-deftest my/agent-shell-reference-preserves-existing-attachments ()
  (my/agent-shell-test--isolated
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell))
           (embark--command 'consult-fd))
      (save-window-excursion
        (switch-to-buffer viewport)
        (insert "Draft\n")
        (cl-letf (((symbol-function 'agent-shell--load-image)
                   (lambda (&rest _) '(image :type png :data "fixture"))))
          (insert (agent-shell--get-files-context :files '("/fixture/image.png"))))
        (let ((original (buffer-string)))
          (goto-char (point-min))
          (embark--act #'my/agent-shell-insert-reference
                       '(:type file :target "example.go") t)
          (should (equal-including-properties
                   (buffer-substring (+ (point-min) (length "@example.go ")) (point-max))
                   original)))))))

(ert-deftest my/agent-shell-reference-consult-exit-restores-origin ()
  (my/agent-shell-test--isolated
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell))
           (other-shell (my/agent-shell-test--shell))
           (other (agent-shell-viewport--buffer :shell-buffer other-shell))
           (file (expand-file-name "example.go" root))
           (previewed nil)
           pending-action
           (map (make-sparse-keymap)))
      (write-region "example" nil file nil 'silent)
      (with-current-buffer shell
        (setq-local agent-shell-cwd-function (lambda () root)))
      (with-current-buffer other (insert "Other draft"))
      (define-key map (kbd "<f7>")
        (lambda ()
          (interactive)
          (let ((embark--command 'consult-fd)
                (consult--completion-candidate-hook (list (lambda () file))))
            (consult--read (list file) :category 'file
                           :state (consult--file-state)
                           :preview-key '(:debounce 0 any)))))
      (define-key map (kbd "<f8>")
        (lambda ()
          (interactive)
          ;; Force a real Consult preview before Embark exits the search.
          ;; The test search is launched by a lambda rather than consult-fd.
          (setq-local embark--command 'consult-fd)
          (funcall consult--preview-function)
          (with-selected-window (minibuffer-selected-window)
            (setq previewed (and (not (eq (current-buffer) viewport))
                                 (equal (buffer-string) "example"))))
          (embark--act #'my/agent-shell-insert-reference
                       (car (embark--targets)) t)))
      (save-window-excursion
        (switch-to-buffer viewport)
        (insert "BeforeAfter")
        (goto-char 7)
        ;; Batch keyboard macros propagate quit through Embark's deferred
        ;; command execution.  Capture only the scheduling boundary, then run
        ;; its real closure after Consult has unwound and restored the window.
        (cl-letf (((symbol-function 'embark--quit-and-run)
                   (lambda (fn &rest args)
                     (setq pending-action (lambda () (apply fn args)))
                     (minibuffer-quit-recursive-edit))))
          (let ((overriding-terminal-local-map map)
                (noninteractive nil))
            (execute-kbd-macro (vconcat (kbd "<f7>") file (kbd "<f8>")))))
        (let ((quit-flag nil)) (funcall pending-action))
        (should previewed)
        (should (eq (window-buffer) viewport))
        (should (equal (buffer-string) "Before @example.go After"))
        (with-current-buffer other (should (equal (buffer-string) "Other draft")))))))

(ert-deftest my/modeline-repository-identifies-linked-worktrees ()
  (require 'time)
  (my/agent-shell-test--isolated
    (dolist (bare '(nil t))
      ;; A non-file buffer in a linked checkout should name the main repo, not task.
      (let* ((fixture (expand-file-name (if bare "bare/" "ordinary/") root))
             (_ (make-directory fixture))
             (repo (my/agent-shell-test--repo fixture bare)))
        (with-temp-buffer
          (setq default-directory (file-name-as-directory (cadr repo)))
          (my/modeline-repository-refresh)
          (cl-letf (((symbol-function 'mode-line-window-selected-p) (lambda () t))
                    ((symbol-function 'window-total-width) (lambda (&rest _) 120)))
            (should (equal (cadr (nth 3 (my/modeline-context)))
                           (if bare "bare" "main")))))))))

(defun my/agent-shell-test--header-model ()
  "Return a model with native usage text and representative session fields."
  (let ((usage '((:context-used . 84000) (:context-size . 200000))))
    (copy-tree `((:buffer-name . "Pi") (:model-name . "GPT-6.1 Sol")
      (:thought-level-name . "Thinking: medium")
      (:mode-name . "Thinking: medium") (:position . "1/1") (:status . "Edit")
      (:font-height . 20) (:font-size . 16)
      (:context-indicator . ,(agent-shell--context-usage-indicator-detailed usage 84000 200000))))))

(ert-deftest my/agent-shell-header-wraps-without-losing-fields ()
  (let* ((fields (my/agent-shell-header--fields (my/agent-shell-test--header-model)))
         (wide (my/agent-shell-header--layout fields 100 #'string-width))
         (narrow (my/agent-shell-header--layout fields 8 #'string-width))
         (text (mapconcat #'car narrow "")))
    (should (equal (mapconcat #'car (car fields) " · ") "Pi · GPT-6.1 Sol · medium"))
    (should (equal (car (nth 1 fields)) "84k/200k (42%)"))
    (should (equal (nthcdr 2 (assoc "84k/200k (42%)" wide))
                   (list (- 100 (string-width "84k/200k (42%)")) 0)))
    (dolist (entry (append (car fields) (list (nth 1 fields))))
      (should (string-match-p (regexp-quote (car entry)) text)))
    (dolist (run narrow)
      (should (<= (+ (nth 2 run) (string-width (car run))) 8)))
    (should (> (apply #'max (mapcar (lambda (run) (nth 3 run)) narrow)) 2))))

(ert-deftest my/agent-shell-header-hides-model-provider ()
  ;; A provider-qualified label should display only its model portion.
  (let ((model (my/agent-shell-test--header-model)))
    (setf (map-elt model :model-name) "openai-proxy/GPT-6.2 Sol")
    (let ((identity-row (car (my/agent-shell-header--fields model))))
      (should (equal (mapconcat #'car identity-row " · ") "Pi · GPT-6.2 Sol · medium")))))

(ert-deftest my/agent-shell-header-fits-title-without-wrapping ()
  ;; Reserve space for the activity before fitting the title.
  (let* ((fields '((("Pi" . default)) nil (("busy" . shadow))
                  "A long session title"))
         (wide (my/agent-shell-header--layout fields 40 #'string-width))
         (narrow (my/agent-shell-header--layout fields 18 #'string-width))
         (tiny (my/agent-shell-header--layout fields 6 #'string-width)))
    (should (equal (assoc "A long session title" wide) '("A long session title" default 0 1)))
    (should (equal (assoc "A long sess…" narrow) '("A long sess…" default 0 1)))
    (should (equal (assoc "busy" narrow) '("busy" shadow 14 1)))
    (should (equal (mapcar #'car tiny) '("Pi" "busy")))
    (should (equal (my/agent-shell-header--text fields 19) "Pi · A long… · busy"))
    (should (equal (my/agent-shell-header--text fields 10) "Pi · busy"))))

(ert-deftest my/agent-shell-header-refreshes-title-in-shell-and-viewport ()
  (my/agent-shell-test--isolated
    (let* ((agent-shell-header-style 'text)
           (shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell)))
      ;; Start without a title, then simulate the fallback and a rename.
      (with-current-buffer shell
        (setf (map-elt agent-shell--state :session)
              (cons (cons :title nil) (map-elt agent-shell--state :session))))
      (dolist (buffer (list shell viewport))
        (with-current-buffer buffer
          (should-not (map-elt (cadr (cadadr header-line-format)) :my-session-title))))
      (dolist (change '(("First prompt\n  with a second line" . "First prompt with a second line")
                        ("Renamed session" . "Renamed session")))
        (with-current-buffer shell
          (agent-shell--set-session-title (car change)))
        (dolist (buffer (list shell viewport))
          (with-current-buffer buffer
            (should (equal (map-elt (cadr (cadadr header-line-format)) :my-session-title)
                           (cdr change)))))))))

(ert-deftest my/agent-shell-header-native-installation-and-redisplay ()
  (my/agent-shell-test--isolated
    (let* ((shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell)))
      (dolist (buffer (list shell viewport))
        (with-current-buffer buffer
          (should (eq (car header-line-format) :eval))
          (cl-letf (((symbol-function 'process-file)
                     (lambda (&rest _) (ert-fail "Redisplay attempted I/O"))))
            (let* ((text (eval (cadr header-line-format) t))
                   (map (get-text-property 0 'local-map text)))
              (should (keymapp (lookup-key map [header-line mouse-1]))))))))))

(ert-deftest my/agent-shell-header-doric-context-and-queued-faces ()
  (let ((themes custom-enabled-themes))
    (unwind-protect
        (dolist (theme '(doric-obsidian doric-earth))
          (mapc #'disable-theme custom-enabled-themes)
          (load-theme theme t)
          (dolist (pair '((42 . shadow) (60 . warning) (85 . error)))
            (let* ((usage '((:context-size . 100)))
                   (indicator (agent-shell--context-usage-indicator-detailed usage (car pair) 100))
                   (face (get-text-property 0 'face indicator)))
              (should (eq face (cdr pair)))))
          (let ((rendered (my/agent-shell-header--svg (my/agent-shell-test--header-model) 600))
                echo)
            (cl-letf (((symbol-function 'agent-shell--echo)
                       (lambda (format-string &rest args)
                         (setq echo (apply #'format format-string args)))))
              (agent-shell--prompt-queue-echo :pending-prompts '("Keep my draft")))
            (should (cl-some (lambda (node)
                               (equal (dom-attr node 'fill) (agent-shell--svg-fill-color 'shadow)))
                             (dom-by-tag rendered 'text)))
            (should (equal (face-foreground (get-text-property 0 'face echo) nil t)
                           (face-foreground 'shadow nil t)))))
      (mapc #'disable-theme custom-enabled-themes)
      (mapc #'enable-theme (reverse themes)))))

(ert-deftest my/agent-shell-header-busy-and-queue-remain-distinct ()
  (let* ((model (my/agent-shell-test--header-model))
         (idle (my/agent-shell-header--fields model)))
    (setf (map-elt model :status) "Edit (queue)")
    (let ((queue (my/agent-shell-header--fields model)))
      (should-not (equal idle queue))
      (should (equal (nth 2 queue) '(("queue" . font-lock-keyword-face)))))
    (setf (map-elt model :status) "Busy")
    (should (equal (nth 2 (my/agent-shell-header--fields model))
                   '(("busy" . font-lock-keyword-face))))
    (setf (map-elt model :status) nil
          (map-elt model :busy-indicator-frame) " ⠋")
    (should (equal (nth 2 (my/agent-shell-header--fields model))
                   '(("busy" . font-lock-keyword-face)
                     (" ⠋" . my/agent-shell-header-spinner))))))

(ert-deftest my/agent-shell-header-only-spinner-uses-fixed-pitch ()
  (let ((model (my/agent-shell-test--header-model))
        (agent-shell-header-style 'graphical)
        (my/agent-shell-header--render-cache nil)
        (fixed (face-attribute 'fixed-pitch :family nil 'default))
        (prose (face-attribute 'variable-pitch :family nil 'default))
        measured-spinner-family)
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
              ((symbol-function 'image-type-available-p) (lambda (_) t))
              ((symbol-function 'string-pixel-width)
               (lambda (text &optional _buffer)
                 (when (string-match-p "░" text)
                   (setq measured-spinner-family (plist-get (get-text-property 0 'face text) :family)))
                 ;; Simulate a fallback glyph wider than the fixed-pitch space.
                 (+ (string-width text) (* 3 (cl-count ?░ text)))))
              ((symbol-function 'agent-shell--svg-fill-color) (lambda (_) "#000000"))
              ((symbol-function 'svg-image) (lambda (svg &rest _) svg)))
      ;; Keep the native frame's trailing spaces and measure it in the drawn font.
      (setf (map-elt model :busy-indicator-frame) " ░   ")
      (let* ((first (my/agent-shell-header--display model))
             (nodes (dom-by-tag (get-text-property 0 'display first) 'text))
             (spinner (cl-find " &#9617;   " nodes :key #'dom-text :test #'equal))
             (other (remq spinner nodes)))
        (should spinner)
        (should (equal (dom-attr spinner 'font-family) fixed))
        (should (equal measured-spinner-family fixed))
        (should (cl-every (lambda (node) (equal (dom-attr node 'font-family) prose)) other))
        ;; Heartbeats change the picture without moving the activity label.
        (setf (map-elt model :busy-indicator-frame) " ░░░░")
        (let* ((next (my/agent-shell-header--display model))
               (next-nodes (dom-by-tag (get-text-property 0 'display next) 'text))
               (first-label (cl-find "busy" nodes :key #'dom-text :test #'equal))
               (next-label (cl-find "busy" next-nodes :key #'dom-text :test #'equal)))
          (should-not (eq first next))
          (should (equal (dom-attr first-label 'x) (dom-attr next-label 'x))))))))

(ert-deftest my/agent-shell-header-text-style-and-percent-escaping ()
  (let* ((model (my/agent-shell-test--header-model))
         (agent-shell-header-style 'text)
         (my/agent-shell-header--render-cache nil))
    (setf (map-elt model :my-session-title) "100%done")
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
              ((symbol-function 'image-type-available-p) (lambda (_) t))
              ((symbol-function 'my/agent-shell-header--svg) (lambda (&rest _) 'fixture))
              ((symbol-function 'svg-image)
               (lambda (&rest _) '(image :type svg :data "fixture"))))
      (let ((text (my/agent-shell-header--display model)))
        (should-not (get-text-property 0 'display text))
        (should (string-match-p "42%%)" text))
        (should (string-match-p "100%%done" text)))
      (setq agent-shell-header-style 'graphical)
      (should (get-text-property 0 'display (my/agent-shell-header--display model))))))

(ert-deftest my/agent-shell-header-formatted-percent-literals ()
  ;; Batch Emacs returns an empty format-mode-line result; exercise this
  ;; boundary in a disposable graphical Emacs, never the shared daemon.
  (skip-unless (display-graphic-p))
  (let* ((model (my/agent-shell-test--header-model))
         (agent-shell-header-style 'text)
         (my/agent-shell-header--render-cache nil))
    (setf (map-elt model :my-session-title) "100%done")
    (let ((text (format-mode-line `(:eval (my/agent-shell-header--display ',model)))))
      (should (string-match-p "42%)" text))
      (should (string-match-p "100%done" text)))))

(ert-deftest my/agent-shell-header-real-svg-per-window ()
  (skip-unless (and (display-graphic-p) (image-type-available-p 'svg)))
  (save-window-excursion
    (with-temp-buffer
      (delete-other-windows)
      (switch-to-buffer (current-buffer))
      (let* ((left (selected-window))
             (right (split-window-right))
             (agent-shell-header-style 'graphical)
             (model (my/agent-shell-test--header-model))
             (header `(:eval (my/agent-shell-header--display ',model))))
        (setf (map-elt model :my-session-title) "Session title")
        (set-window-buffer right (current-buffer))
        (window-resize right 5 t)
        (dolist (window (list left right))
          (let* ((text (format-mode-line header nil window))
                 (image (get-text-property 0 'display text))
                 (svg (plist-get (cdr image) :data)))
            (should (eq (car image) 'image))
            (with-temp-buffer
              (insert svg)
              (let ((dom (libxml-parse-xml-region (point-min) (point-max))))
                (should (= (string-to-number (dom-attr dom 'width))
                           (window-body-width window t)))
                (should (> (string-to-number (dom-attr dom 'height)) 40))))))))))

(ert-deftest my/agent-shell-header-refits-the-same-title-on-resize ()
  (let* ((model (my/agent-shell-test--header-model))
         (title (make-string 120 ?t))
         (agent-shell-header-style 'graphical)
         (my/agent-shell-header--render-cache nil)
         (width 200))
    (setf (map-elt model :my-session-title) title)
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
              ((symbol-function 'image-type-available-p) (lambda (_) t))
              ((symbol-function 'window-body-width) (lambda (&rest _) width))
              ((symbol-function 'string-pixel-width) #'string-width)
              ((symbol-function 'agent-shell--svg-fill-color) (lambda (_) "#000000"))
              ((symbol-function 'svg-image) (lambda (svg &rest _) svg)))
      ;; Narrow and widen the window without rebuilding the agent's header model.
      (let* ((wide (my/agent-shell-header--display model))
             (nodes (dom-by-tag (get-text-property 0 'display wide) 'text)))
        (should (member title (mapcar #'dom-text nodes)))
        (setq width 65)
        (let* ((narrow (my/agent-shell-header--display model))
               (nodes (dom-by-tag (get-text-property 0 'display narrow) 'text)))
          (should (cl-some (lambda (node)
                            (string-match-p "\\`t+&#8230;\\'" (dom-text node)))
                          nodes)))
        (setq width 200)
        (should (eq wide (my/agent-shell-header--display model)))))))

(ert-deftest my/agent-shell-header-shaped-runs-and-combining-marks ()
  (let* ((name "Café العربية")
         (fields (list (list (cons name 'default)) nil nil nil))
         (wide (my/agent-shell-header--layout fields 100 #'string-width))
         (narrow (my/agent-shell-header--layout fields 4 #'string-width)))
    (should (equal (caar wide) name))
    (should (equal (mapconcat #'car (cl-remove-if-not
                                    (lambda (run) (eq (nth 1 run) 'default)) narrow) "")
                   name))
    (dolist (run narrow)
      (should-not (string-prefix-p "́" (car run))))))

(ert-deftest my/agent-shell-header-cache-refreshes-usage-tooltip ()
  (let ((model (my/agent-shell-test--header-model))
        (agent-shell-header-style 'text)
        (my/agent-shell-header--render-cache nil))
    (dolist (usage '("10 tokens" "20 tokens"))
      (setf (map-elt model :context-indicator)
            (propertize "▁" 'face 'shadow 'help-echo usage))
      (should (string-prefix-p
               usage (get-text-property 0 'help-echo (my/agent-shell-header--display model)))))))

(ert-deftest my/agent-shell-header-svg-normalizes-x11-colours ()
  (skip-unless (display-graphic-p))
  (let ((foreground (face-attribute 'shadow :foreground)))
    (unwind-protect
        (progn
          (set-face-attribute 'shadow nil :foreground "grey50")
          (let ((svg (my/agent-shell-header--svg (my/agent-shell-test--header-model) 600)))
            (dolist (node (dom-by-tag svg 'text))
              (should (string-match-p "\\`#[[:xdigit:]]\\{6\\}\\'" (dom-attr node 'fill))))))
      (set-face-attribute 'shadow nil :foreground foreground))))

(ert-deftest my/agent-shell-header-preserves-distinct-operating-modes ()
  (let ((model (my/agent-shell-test--header-model)))
    (setf (map-elt model :mode-name) "Plan")
    (should (equal (car (last (car (my/agent-shell-header--fields model)))) '("Plan" . shadow)))
    (setf (map-elt model :mode-name) "Accept Edits")
    (should (equal (car (last (car (my/agent-shell-header--fields model))))
                   '("Accept Edits" . shadow)))))

(ert-deftest my/agent-shell-header-uses-current-prose-family ()
  (let ((model (my/agent-shell-test--header-model))
        (agent-shell-header-style 'graphical)
        (my/agent-shell-header--render-cache nil)
        (family (face-attribute 'variable-pitch :family))
        measured-faces)
    (unwind-protect
        (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
                  ((symbol-function 'image-type-available-p) (lambda (_) t))
                  ((symbol-function 'agent-shell--svg-fill-color) (lambda (_) "#000000"))
                  ((symbol-function 'svg-image) (lambda (svg &rest _) svg))
                  ((symbol-function 'string-pixel-width)
                   (lambda (text &optional _buffer)
                     (unless (string-empty-p text)
                       (push (get-text-property 0 'face text) measured-faces))
                     (string-width text))))
          ;; Change only the prose family; render the same model at the same width.
          (dolist (new-family '("Serif" "Sans Serif"))
            (set-face-attribute 'variable-pitch nil :family new-family)
            (setq measured-faces nil)
            (let* ((rendered (my/agent-shell-header--display model))
                   (nodes (dom-by-tag (get-text-property 0 'display rendered) 'text)))
              ;; A cache miss measures and draws with the new family and both weights.
              (should nodes)
              (should (cl-every (lambda (node) (equal (dom-attr node 'font-family) new-family)) nodes))
              (should (cl-every (lambda (face) (equal (plist-get face :family) new-family))
                                measured-faces))
              (should (memq 'normal (mapcar (lambda (face) (plist-get face :weight)) measured-faces)))
              (should (memq 'medium (mapcar (lambda (face) (plist-get face :weight)) measured-faces))))))
      (set-face-attribute 'variable-pitch nil :family family))))

(ert-deftest my/agent-shell-header-font-change-without-model-rebuild ()
  (skip-unless (display-graphic-p))
  (let ((model (my/agent-shell-test--header-model))
        (agent-shell-header-style 'graphical)
        (my/agent-shell-header--render-cache nil)
        (height (face-attribute 'default :height))
        (prose-height (face-attribute 'variable-pitch :height))
        sizes)
    (unwind-protect
        (cl-letf (((symbol-function 'svg-image)
                   (lambda (svg &rest _)
                     (push (dom-attr (car (dom-by-tag svg 'text)) 'font-size) sizes)
                     '(image :type svg :data "fixture"))))
          (my/agent-shell-header--display model)
          (set-face-attribute 'default nil :height (* 2 height))
          (my/agent-shell-header--display model)
          (set-face-attribute 'variable-pitch nil :height 2.0)
          (my/agent-shell-header--display model)
          (should (= (length sizes) 3))
          (should (> (nth 0 sizes) (nth 1 sizes) (nth 2 sizes))))
      (set-face-attribute 'default nil :height height)
      (set-face-attribute 'variable-pitch nil :height prose-height))))

(ert-deftest my/agent-shell-header-solid-separator-is-part-of-the-svg ()
  (let* ((model (my/agent-shell-test--header-model))
         (agent-shell-header-style 'graphical)
         (my/agent-shell-header--render-cache nil)
         (original (symbol-function 'face-attribute))
         (active t)
         (width 600))
    ;; Simulate two graphical window widths and their themed underline faces.
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
              ((symbol-function 'image-type-available-p) (lambda (_) t))
              ((symbol-function 'mode-line-window-selected-p) (lambda () active))
              ((symbol-function 'window-pixel-width) (lambda (&rest _) width))
              ((symbol-function 'window-right-divider-width) (lambda (&rest _) 2))
              ((symbol-function 'string-pixel-width) #'string-width)
              ((symbol-function 'agent-shell--svg-fill-color) (lambda (_) "#000000"))
              ((symbol-function 'color-name-to-rgb)
               (lambda (color &rest _)
                 (if (equal color "#ff0000") '(1 0 0) '(0 0 1))))
              ((symbol-function 'svg-image) (lambda (svg &rest _) svg))
              ((symbol-function 'face-attribute)
               (lambda (face attribute &rest args)
                 (if (and (memq face '(header-line header-line-inactive))
                          (eq attribute :underline))
                     (list :color (if (eq face 'header-line) "#ff0000" "#0000ff") :position t)
                   (apply original face attribute args)))))
      (dolist (variant '((t 600 "#ff0000") (nil 600 "#0000ff") (nil 700 "#0000ff")))
        (setq active (nth 0 variant) width (nth 1 variant))
        (let* ((text (my/agent-shell-header--display model))
               (svg (get-text-property 0 'display text))
               (rule (car (dom-by-tag svg 'rect))))
          (should (= (length text) 1))
          (should (equal (get-text-property 0 'face text) '(:underline nil)))
          (should (= (dom-attr svg 'width) (- width 2)))
          (should (= (dom-attr rule 'width) (- width 2)))
          (should (= (dom-attr rule 'y) (1- (dom-attr svg 'height))))
          (should (= (dom-attr rule 'height) 1))
          (should (equal (dom-attr rule 'fill) (nth 2 variant))))))))

(ert-deftest my/agent-shell-header-padding-preserves-native-separator ()
  (let* ((model (my/agent-shell-test--header-model))
         (agent-shell-header-style 'graphical)
         (my/agent-shell-header--render-cache nil)
         (original (symbol-function 'face-attribute))
         (native '(:color "#123456" :style dots :position t)))
    (cl-letf (((symbol-function 'display-graphic-p) (lambda (&rest _) t))
              ((symbol-function 'image-type-available-p) (lambda (_) t))
              ((symbol-function 'string-pixel-width) #'string-width)
              ((symbol-function 'agent-shell--svg-fill-color) (lambda (_) "#000000"))
              ((symbol-function 'svg-image) (lambda (svg &rest _) svg))
              ((symbol-function 'face-attribute)
               (lambda (face attribute &rest args)
                 (if (and (memq face '(header-line header-line-inactive))
                          (eq attribute :underline))
                     native
                   (apply original face attribute args)))))
      (let* ((text (my/agent-shell-header--display model))
             (underline (plist-get (get-text-property 0 'face text) :underline))
             (gap (plist-get underline :position))
             (base (my/agent-shell-header--svg model 600))
             (padded (my/agent-shell-header--svg model 600 gap)))
        (should (equal (plist-get underline :color) (plist-get native :color)))
        (should (equal (plist-get underline :style) (plist-get native :style)))
        (should (= (length text) 2))
        (should-not (dom-by-tag (get-text-property 0 'display text) 'rect))
        (should (numberp gap))
        (should (> gap 0))
        (should (= (- (dom-attr padded 'height) (dom-attr base 'height)) gap))
        (should (eq (plist-get native :position) t))))))

(ert-deftest my/agent-shell-header-activity-aligns-below-context-and-wraps ()
  (let ((model (my/agent-shell-test--header-model)))
    (setf (map-elt model :busy-indicator-frame) " ░░  ")
    (let* ((fields (my/agent-shell-header--fields model))
           (wide (my/agent-shell-header--layout fields 100 #'string-width))
           (narrow (my/agent-shell-header--layout fields 12 #'string-width))
           (context-run (assoc (car (nth 1 fields)) wide))
           (activity-run (assoc "busy" wide))
           (spinner-run (assoc " ░░  " wide)))
      (should (= (+ (nth 2 context-run) (string-width (car context-run))) 100))
      (should (= (nth 3 activity-run) (nth 3 spinner-run) (1+ (nth 3 context-run))))
      (should (= (nth 2 spinner-run) (+ (nth 2 activity-run) (string-width "busy"))))
      (should (= (+ (nth 2 spinner-run) (string-width (car spinner-run))) 100))
      (should (assoc "busy" narrow))
      (dolist (run narrow)
        (should (<= (+ (nth 2 run) (string-width (car run))) 12))))))

(ert-deftest my/agent-shell-header-native-heartbeat-animates-shell-and-viewport ()
  (my/agent-shell-test--isolated
    (let* ((agent-shell-header-style 'text)
           (agent-shell-busy-indicator-frames '("one" "two"))
           (shell (my/agent-shell-test--shell))
           (viewport (agent-shell-viewport--buffer :shell-buffer shell))
           (heartbeat (map-elt (buffer-local-value 'agent-shell--state shell) :heartbeat))
           (callback (map-elt heartbeat :on-heartbeat)))
      (save-window-excursion
        (delete-other-windows)
        (switch-to-buffer shell)
        (set-window-buffer (split-window-right) viewport)
        (dotimes (value 2)
          (setf (map-elt heartbeat :status) 'busy
                (map-elt heartbeat :value) value)
          (funcall callback value 'busy)
          (dolist (buffer (list shell viewport))
            (with-current-buffer buffer
              (let ((text (eval (cadr header-line-format) t)))
                (should (string-match-p (if (= value 0) "busy one" "busy two") text))))))
        (setf (map-elt heartbeat :status) 'ended
              (map-elt heartbeat :value) nil)
        (funcall callback nil 'ended)
        (dolist (buffer (list shell viewport))
          (with-current-buffer buffer
            (should-not (string-match-p "busy" (eval (cadr header-line-format) t)))))))))

(ert-deftest my/agent-shell-header-text-fallback-keeps-context-warning-faces ()
  (let ((agent-shell-header-style 'text)
        (my/agent-shell-header--render-cache nil)
        (model (my/agent-shell-test--header-model)))
    (dolist (percentage '(60 90))
      (let* ((indicator (agent-shell--context-usage-indicator-detailed nil percentage 100))
             (face (get-text-property 0 'face indicator)))
        (setf (map-elt model :context-indicator) indicator)
        (let* ((text (my/agent-shell-header--display model))
               (position (string-match (format "%d/100" percentage) text)))
          (should position)
          (should (eq (get-text-property position 'face text) face))
          (when (display-graphic-p)
            (let* ((formatted (format-mode-line `(:eval (my/agent-shell-header--display ',model))))
                   (position (string-match (format "%d/100" percentage) formatted)))
              (should position)
              (should (eq (get-text-property position 'face formatted) face)))))))))

(provide 'my-agent-shell-tests)
;;; my-agent-shell-tests.el ends here