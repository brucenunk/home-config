;;; my-eglot-bazel-java-tests.el --- Tests for the Bazel Java Eglot adapter -*- lexical-binding: t; -*-

(require 'ert)
(require 'my-eglot-bazel-java)

(ert-deftest my/eglot-bazel-java-remote-bazel-override ()
  "Forward an optional Bazel override verbatim to the checkout host."
  (let ((program "/ssh:host:/home/user/bin/bazel2eclipse")
        (source "/ssh:host:/work/repo/src/main/java/Example.java")
        (my/java-bazel-program nil))
    (should (equal (my/eglot-bazel-java--command program source)
                   '("/home/user/bin/bazel2eclipse" "/work/repo/src/main/java/Example.java")))
    (setq my/java-bazel-program "tools/bazel")
    (should (equal (my/eglot-bazel-java--command program source)
                   '("/home/user/bin/bazel2eclipse" "/work/repo/src/main/java/Example.java"
                     "--bazel" "tools/bazel")))
    (should (equal (my/eglot-bazel-java--command program source t)
                   '("/home/user/bin/bazel2eclipse" "/work/repo/src/main/java/Example.java"
                     "--bazel" "tools/bazel" "--fetch-sources")))))

(ert-deftest my/eglot-bazel-java-local-setup ()
  ;; A fake CLI emits the protocol record and echoes the override it received.
  (let* ((root (file-name-as-directory (file-truename (make-temp-file "bazel-java-" t))))
         (source (expand-file-name "Example.java" root))
         (program (expand-file-name "bazel2eclipse" root))
         (exec-path (cons root exec-path))
         (my/eglot-bazel-java--process nil)
         (my/eglot-bazel-java--roots nil)
         connected)
    (unwind-protect
        (progn
          (write-region "#!/bin/sh\nshift\nprintf '%s\\n' \"$@\"\nprintf 'ready\\tchanged\\t%s\\n' \"$PWD\"\n"
                        nil program nil 'silent)
          (set-file-modes program #o700)
          (with-temp-buffer
            (setq buffer-file-name source major-mode 'java-mode)
            (setq-local my/java-bazel-program "tools/bazel")
            (cl-letf (((symbol-function 'display-buffer)
                       (lambda (&rest _) (ert-fail "Setup should not display its log")))
                      ((symbol-function 'my/eglot-bazel-java--connect)
                       (lambda (dir changed) (setq connected (list dir changed)))))
              ;; The prefix reaches the CLI without changing asynchronous setup.
              (let ((current-prefix-arg '(4)))
                (call-interactively #'my/java-setup-bazel-project))
              (let ((deadline (+ (float-time) 5)))
                (while (and (not connected) (< (float-time) deadline))
                  (accept-process-output my/eglot-bazel-java--process 0.05)))
              (should (equal connected (list root t)))
              (should (equal my/eglot-bazel-java--roots (list root)))
              (with-current-buffer (process-buffer my/eglot-bazel-java--process)
                (should (string-prefix-p "--bazel\ntools/bazel\n--fetch-sources\n" (buffer-string)))))))
      (when (process-live-p my/eglot-bazel-java--process)
        (delete-process my/eglot-bazel-java--process))
      (when-let* ((log (get-buffer "*Bazel Java preparation*")))
        (kill-buffer log))
      (delete-directory root t))))

(ert-deftest my/eglot-bazel-java-contact-takes-precedence-over-maven ()
  ;; Only projects that have finished preparation use the Eclipse importer.
  (let* ((root (file-name-as-directory (make-temp-file "bazel-maven-" t)))
         (project (cons 'transient root)))
    (unwind-protect
        (progn
          (write-region "<project/>" nil (expand-file-name "pom.xml" root) nil 'silent)
          (let ((my/eglot-bazel-java--roots nil))
            (should (equal (car (my/java-eglot-command nil project)) "jdtls"))
            (push root my/eglot-bazel-java--roots)
            (should (eq (car (my/java-eglot-command nil project)) 'my/eglot-bazel-java--server))))
      (delete-directory root t))))

(ert-deftest my/eglot-bazel-java-ready-record ()
  "Use the most recent ready record, not ordinary compilation output."
  (with-temp-buffer
    ;; Compilation output without a final record must not opt an app in.
    (insert "Building dependency jars...\n")
    (should-not (my/eglot-bazel-java--ready (current-buffer)))
    (insert "ready\tchanged\t/work/checkout/app\n")
    (should (equal (my/eglot-bazel-java--ready (current-buffer))
                   '(t . "/work/checkout/app")))
    (insert "ready\tunchanged\t/work/checkout/app\n")
    (should (equal (my/eglot-bazel-java--ready (current-buffer))
                   '(nil . "/work/checkout/app")))))

(ert-deftest my/eglot-bazel-java-summary ()
  (with-temp-buffer
    ;; A valid ready record is sufficient even if the jar count is absent.
    (insert "ready\tunchanged\t/work/checkout/app\n")
    (should (equal (my/eglot-bazel-java--summary (current-buffer) "/work/checkout/app/" nil)
                   "Bazel Java: app ready (project metadata unchanged)."))
    ;; The CLI reports the count on stderr, which can arrive after stdout.
    (insert "200 jars for app\n")
    (should (equal (my/eglot-bazel-java--summary (current-buffer) "/work/checkout/app/" t)
                   "Bazel Java: app ready (200 jars; project metadata updated)."))))

(ert-deftest my/eglot-bazel-java-summary-reports-source-fetch-failure ()
  ;; A failed source batch still leaves the Java project ready.
  (with-temp-buffer
    (insert "Warning: Bazel source fetch failed: exit status 1\n2 jars for app\n")
    (should (equal (my/eglot-bazel-java--summary (current-buffer) "/work/checkout/app/" nil)
                   (concat "Bazel Java: app ready (2 jars; project metadata unchanged)."
                           " Source fetch incomplete; see *Bazel Java preparation*.")))))

(ert-deftest my/eglot-bazel-java-project-only-for-prepared-java ()
  "Keep Eglot in the nearest prepared app without changing other project lookups."
  (let ((my/eglot-bazel-java--roots '("/work/app/" "/work/app/nested/")))
    (with-temp-buffer
      (setq major-mode 'java-ts-mode)
      (should-not (my/eglot-bazel-java--project "/work/app/src/"))
      (let ((eglot-lsp-context t))
        (should (equal (my/eglot-bazel-java--project "/work/app/nested/src/")
                       '(transient . "/work/app/nested/")))
        (should-not (my/eglot-bazel-java--project "/work/app-other/src/"))
        (setq major-mode 'text-mode)
        (should-not (my/eglot-bazel-java--project "/work/app/src/"))))))

(ert-deftest my/eglot-bazel-java-does-not-start-twice-while-connecting ()
  "Reuse a pending connection even before Eglot registers its server."
  (let ((my/eglot-bazel-java--connecting (make-hash-table :test #'equal)))
    ;; Eglot does not return the server from new buffers until it connects.
    (puthash "/work/app/" 'starting my/eglot-bazel-java--connecting)
    (cl-letf (((symbol-function 'eglot-current-server) (lambda () nil))
              ((symbol-function 'jsonrpc-running-p) (lambda (server) (eq server 'starting)))
              ((symbol-function 'eglot--project) (lambda (_) '(transient . "/work/app/")))
              ((symbol-function 'object-of-class-p) (lambda (&rest _) t))
              ((symbol-function 'eglot--guess-contact)
               (lambda (_) (ert-fail "Unexpected duplicate connection"))))
      (my/eglot-bazel-java--connect "/work/app/"))))

;;; my-eglot-bazel-java-tests.el ends here