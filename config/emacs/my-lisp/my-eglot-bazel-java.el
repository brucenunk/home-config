;;; my-eglot-bazel-java.el --- Prepare a Bazel Java project for Eglot -*- lexical-binding: t; -*-

;;; Commentary:

;; The bazel2eclipse CLI builds dependencies and generates Eclipse metadata.
;; This adapter runs it on the checkout host and starts Eglot for the prepared project.
;; Visiting a file never starts a build; only explicitly prepared projects can
;; reconnect automatically in the current Emacs session.
;;
;; Public commands:
;;   - my/java-setup-bazel-project: prepare the project containing the current Java file.
;; Public settings:
;;   - my/java-bazel-program: optionally select a Bazel wrapper.

;;; Code:

(require 'cl-lib)
(require 'compile)
(require 'eglot)
(require 'my-languages)
(require 'seq)
(require 'subr-x)

(defcustom my/java-bazel-program nil
  "Bazel executable name or path on the checkout host, or nil for Bazel on PATH.
An executable path such as \"tools/bazel\" is relative to the checkout root."
  :type '(choice (const :tag "Bazel on PATH" nil) string)
  :group 'eglot)

(defvar my/eglot-bazel-java--process nil
  "Current background CLI process, if any.")
(defvar my/eglot-bazel-java--roots nil
  "Canonical project roots explicitly prepared in this Emacs session.")
(defvar my/eglot-bazel-java--connecting (make-hash-table :test #'equal)
  "Bazel JDT servers that have started but are not yet registered by Eglot.")

(defclass my/eglot-bazel-java--server (eglot-lsp-server) ()
  (:documentation "JDT server that imports an Eclipse project generated from Bazel."))

(defconst my/eglot-bazel-java--settings
  '(:import (:maven (:enabled :json-false) :gradle (:enabled :json-false)))
  "Import the generated Eclipse project, not its Maven or Gradle models.")

(defun my/eglot-bazel-java--root (directory)
  "Return the most specific prepared root containing DIRECTORY."
  (when my/eglot-bazel-java--roots
    (let ((directory (file-name-as-directory (file-truename directory))))
      (car (sort (seq-filter (lambda (root) (string-prefix-p root directory))
                             my/eglot-bazel-java--roots)
                 (lambda (a b) (> (length a) (length b))))))))

(defun my/eglot-bazel-java--project (directory)
  "Return DIRECTORY's prepared project for Eglot in Java buffers only.
Ordinary `project-current' calls keep using their usual project finder."
  (when (and (bound-and-true-p eglot-lsp-context)
             (derived-mode-p 'java-mode 'java-ts-mode))
    (when-let* ((root (my/eglot-bazel-java--root directory)))
      (cons 'transient root))))

(defun my/eglot-bazel-java--workspace-configuration (original server &rest args)
  "Keep SERVER on the Eclipse importer without changing other Eglot servers.
Pass ARGS to ORIGINAL, and modify a copy of its settings for Bazel JDT only."
  (let ((config (apply original server args)))
    (if (object-of-class-p server 'my/eglot-bazel-java--server)
        (let* ((config (copy-tree config))
               (java (plist-put (plist-get config :java) :import
                                (plist-get my/eglot-bazel-java--settings :import))))
          (plist-put config :java java))
      config)))

(defun my/eglot-bazel-java--contact (root)
  "Return a JDT contact with a separate cache for each prepared ROOT.
Advertise JAR navigation only if Eglot can resolve JDT's class-file URIs."
  (let* ((default-directory root)
         (name (file-name-nondirectory (directory-file-name root)))
         (hash (substring (secure-hash 'sha256 (file-local-name root)) 0 12))
         (cache (expand-file-name (concat "jdtls/bazel/" name "-" hash) (my/jdtls-cache-home))))
    (list 'my/eglot-bazel-java--server "jdtls" "-data" cache
          :initializationOptions
          (append (when (and (fboundp 'my/jdtls-uri-to-path)
                             (advice-member-p #'my/jdtls-uri-to-path 'eglot-uri-to-path))
                    '(:extendedClientCapabilities (:classFileContentsSupport t)))
                  (list :settings (list :java my/eglot-bazel-java--settings))))))

(defun my/eglot-bazel-java-contact (project)
  "Return the Bazel JDT contact if PROJECT was explicitly prepared."
  (let ((root (project-root project)))
    (when (member root my/eglot-bazel-java--roots)
      (my/eglot-bazel-java--contact root))))

(defun my/eglot-bazel-java--connect (root &optional changed)
  "Connect to prepared ROOT, restarting its server if the classpath CHANGED."
  (let ((server (or (eglot-current-server) (gethash root my/eglot-bazel-java--connecting))))
    (when (and server (jsonrpc-running-p server))
      (unless (equal (project-root (eglot--project server)) root)
        (user-error "Another Eglot project manages this buffer; shut it down before switching"))
      (when (or changed (not (object-of-class-p server 'my/eglot-bazel-java--server)))
        (eglot-shutdown server)
        (setq server nil)))
    (unless (and server (jsonrpc-running-p server))
      (apply #'eglot (eglot--guess-contact)))))

(defun my/eglot-bazel-java--starting (server)
  "Remember SERVER until Eglot finishes its asynchronous handshake.
Another Java buffer can then reuse that pending connection."
  (when (object-of-class-p server 'my/eglot-bazel-java--server)
    (puthash (project-root (eglot--project server)) server my/eglot-bazel-java--connecting)))

(defun my/eglot-bazel-java--connected (server)
  "Remove SERVER from the pending table now that Eglot can find it."
  (when (object-of-class-p server 'my/eglot-bazel-java--server)
    (remhash (project-root (eglot--project server)) my/eglot-bazel-java--connecting)))

(defun my/eglot-bazel-java--maybe-connect ()
  "Connect when visiting a Java file in an explicitly prepared project."
  (when (and my/eglot-bazel-java--roots buffer-file-name
             (derived-mode-p 'java-mode 'java-ts-mode))
    (when-let* ((root (my/eglot-bazel-java--root default-directory)))
      (unless (eglot-current-server)
        (my/eglot-bazel-java--connect root)))))

(defun my/eglot-bazel-java--ready (log)
  "Read the CLI's final ready record from LOG as (CHANGED . ROOT)."
  (when (buffer-live-p log)
    (with-current-buffer log
      (save-excursion
        (goto-char (point-max))
        (when (re-search-backward "^ready\t\\(changed\\|unchanged\\)\t\\(/[^\n]+\\)$" nil t)
          (cons (equal (match-string-no-properties 1) "changed")
                (match-string-no-properties 2)))))))

(defun my/eglot-bazel-java--summary (log root changed)
  "Summarize preparation of ROOT from LOG and whether its metadata CHANGED."
  (with-current-buffer log
    (save-excursion
      (let ((name (file-name-nondirectory (directory-file-name root))))
        (goto-char (point-max))
        (let ((jars (when (re-search-backward (concat "^\\([0-9]+ jars\\) for " (regexp-quote name) "$") nil t)
                      (match-string-no-properties 1)))
              (source-failure (re-search-backward "^Warning: Bazel source fetch failed:" nil t)))
          (format "Bazel Java: %s ready (%sproject metadata %s).%s"
                  name (if jars (concat jars "; ") "") (if changed "updated" "unchanged")
                  (if source-failure " Source fetch incomplete; see *Bazel Java preparation*." "")))))))

(defun my/eglot-bazel-java--finished (origin source process _event)
  "Read PROCESS's result and opt SOURCE's project in after successful preparation.
Start JDT immediately only if ORIGIN still visits SOURCE."
  (when (memq (process-status process) '(exit signal failed))
    (let ((log (process-buffer process)))
      (if-let* (((eq (process-status process) 'exit))
                ((zerop (process-exit-status process)))
                (ready (my/eglot-bazel-java--ready log))
                (root (file-name-as-directory (concat (file-remote-p source) (cdr ready)))))
          (condition-case err
              (progn
                (unless (file-in-directory-p source root)
                  (user-error "Bazel returned a project root outside the current source tree"))
                (cl-pushnew root my/eglot-bazel-java--roots :test #'equal)
                (message "%s" (my/eglot-bazel-java--summary log root (car ready)))
                (when (and (buffer-live-p origin)
                           (equal (buffer-local-value 'buffer-file-name origin) source))
                  (with-current-buffer origin
                    (my/eglot-bazel-java--connect root (car ready)))))
            (error (message "Bazel JDT: %s" (error-message-string err))))
        (message "Bazel Java preparation failed; see %s" (or (buffer-name log) "the preparation log"))))))

(defun my/eglot-bazel-java--command (program source &optional fetch-sources)
  "Build the argument list for PROGRAM to prepare SOURCE, optionally FETCH-SOURCES."
  (append (list (file-local-name program) (file-local-name source))
          (when my/java-bazel-program
            (list "--bazel" my/java-bazel-program))
          (when fetch-sources (list "--fetch-sources"))))

;;;###autoload
(defun my/java-setup-bazel-project (&optional fetch-sources)
  "Prepare and open a JDT project for the current Bazel Java source.
With a prefix argument FETCH-SOURCES, ask Bazel for missing external source JARs.
Run Bazel in the background and keep its output in `*Bazel Java preparation*'.
Start or refresh Eglot for this project only after the CLI succeeds."
  (interactive "P")
  (unless (and buffer-file-name (derived-mode-p 'java-mode 'java-ts-mode))
    (user-error "Run this from a Java file buffer"))
  (when (process-live-p my/eglot-bazel-java--process)
    (user-error "Bazel Java preparation is already running; see *Bazel Java preparation*"))
  (let* ((source buffer-file-name)
         (origin (current-buffer))
         (default-directory (file-name-directory source))
         (program (or (executable-find "bazel2eclipse" t)
                      (user-error "bazel2eclipse is not installed on the checkout host")))
         (command (my/eglot-bazel-java--command program (expand-file-name source) fetch-sources))
         (log (get-buffer-create "*Bazel Java preparation*")))
    (with-current-buffer log
      (let ((inhibit-read-only t)) (erase-buffer))
      (compilation-mode)
      (setq default-directory (file-name-directory source)))
    (setq my/eglot-bazel-java--process
          (with-current-buffer log
            (make-process :name "bazel2eclipse" :buffer log :file-handler t :noquery t
                          :connection-type 'pipe :coding 'utf-8-unix
                          :command command
                          :sentinel (lambda (process event)
                                      (my/eglot-bazel-java--finished origin source process event)))))
    (message "Preparing Bazel Java project…")))

;; Let Eglot, but not ordinary project commands, use the prepared project root.
(add-hook 'project-find-functions #'my/eglot-bazel-java--project -10)
;; A later visit can connect to a prepared project without rerunning the CLI.
(add-hook 'find-file-hook #'my/eglot-bazel-java--maybe-connect)
;; Remember pending servers until Eglot can find them itself.
(add-hook 'eglot-server-initialized-hook #'my/eglot-bazel-java--starting)
(add-hook 'eglot-connect-hook #'my/eglot-bazel-java--connected)
;; Keep the Maven and Gradle importers off on settings refresh, not just at startup.
(advice-add 'eglot--workspace-configuration-plist :around #'my/eglot-bazel-java--workspace-configuration)

(provide 'my-eglot-bazel-java)
;;; my-eglot-bazel-java.el ends here