;;; ia-core-test.el --- Tests for the core utilities  -*- lexical-binding: t; -*-

;;; Commentary:
;; Tests for the substring helpers, the feature chunk macro and the
;; directory loader in `ia-core-utility'.

;;; Code:

(require 'buttercup)
(require 'cl-lib)
(require 'ia-core-utility)

(describe "ia/ensure-substring"
  (it "adds a missing substring after the string"
    (expect (ia/ensure-substring "foo" "bar" " ") :to-equal "foo bar"))
  (it "leaves a string that already contains the substring"
    (expect (ia/ensure-substring "foo bar" "bar" " ") :to-equal "foo bar"))
  (it "adds a missing substring before the string when PREPEND is non-nil"
    (expect (ia/ensure-substring "foo" "bar" " " t) :to-equal "bar foo"))
  (it "treats SUBSTRING as a literal by default"
    (expect (ia/ensure-substring "foo" "o+" " ") :to-equal "foo o+"))
  (it "treats SUBSTRING as a regexp when REGEXP-P is non-nil"
    (expect (ia/ensure-substring "foo" "o+" " " nil t) :to-equal "foo")))

(describe "ia/ensure-substring-item"
  (it "adds a missing item after the list"
    (expect (ia/ensure-substring-item "foo bar" "baz" " ")
            :to-equal "foo bar baz"))
  (it "does not match a partial item"
    (expect (ia/ensure-substring-item "foo bar" "fo" " ")
            :to-equal "foo bar fo"))
  (it "leaves an item that is already present"
    (expect (ia/ensure-substring-item "foo bar" "bar" " ")
            :to-equal "foo bar"))
  (it "adds an item before the list when PREPEND is non-nil"
    (expect (ia/ensure-substring-item "foo bar" "baz" " " t)
            :to-equal "baz foo bar")))

(defvar ia/test-feat-flag nil)
(defvar ia/test-feat-value nil)

(describe "ia/feat-chunk"
  (before-each
    (setq ia/test-feat-flag nil
          ia/test-feat-value nil))
  (it "does not evaluate the body when the predicate is nil"
    (eval '(ia/feat-chunk test ia/test-feat-flag
             (setq ia/test-feat-value t)))
    (expect ia/test-feat-value :to-be nil))
  (it "evaluates the body when the predicate is non-nil"
    (setq ia/test-feat-flag t)
    (eval '(ia/feat-chunk test ia/test-feat-flag
             (setq ia/test-feat-value t)))
    (expect ia/test-feat-value :to-be t))
  (it "omits the body at macroexpansion time when ENABLE-P is literally nil"
    (let ((expanded nil))
      (cl-letf (((symbol-function 'ia/test-feat-inner-macro)
                 (cons 'macro (lambda () (setq expanded t) nil))))
        (expect (macroexpand-all
                 '(ia/feat-chunk test nil
                    (ia/test-feat-inner-macro)))
                :to-be nil)
        (expect expanded :to-be nil)))))

(defvar ia/test-autoload-loaded nil)

(describe "ia/load-dir-recursive"
  (it "adds DIR to `load-path' before compiling so sibling `require' succeeds"
    (let* ((root (make-temp-file "ia-core-test-" t))
           (pkg (expand-file-name "pkg" root))
           (lib-a (expand-file-name "ia-test-lib-a.el" pkg))
           (lib-b (expand-file-name "ia-test-lib-b.el" pkg))
           (load-path load-path))
      (unwind-protect
          (progn
            (make-directory pkg)
            (with-temp-file lib-a
              (insert ";;; -*- lexical-binding: t; -*-\n"
                      "(provide 'ia-test-lib-a)\n"))
            (with-temp-file lib-b
              (insert ";;; -*- lexical-binding: t; -*-\n"
                      "(require 'ia-test-lib-a)\n"
                      "(provide 'ia-test-lib-b)\n"))
            (let ((ia/local-packages-dir root))
              (expect (ia/load-dir-recursive "pkg" nil 0) :to-equal pkg))
            (expect (member pkg load-path) :to-be-truthy)
            (expect (file-exists-p (concat lib-a "c")) :to-be-truthy)
            (expect (file-exists-p (concat lib-b "c")) :to-be-truthy))
        (setq features (delq 'ia-test-lib-a features))
        (delete-directory root t))))

  (it "does not add or compile subdirectories when SUB-DIR-P is nil"
    (let* ((root (make-temp-file "ia-core-test-" t))
           (pkg (expand-file-name "pkg" root))
           (sub (expand-file-name "sub" pkg))
           (test-dir (expand-file-name "test" pkg))
           (main-el (expand-file-name "main.el" pkg))
           (sub-el (expand-file-name "sub.el" sub))
           (test-el (expand-file-name "main-test.el" test-dir))
           (load-path load-path))
      (unwind-protect
          (progn
            (make-directory sub t)
            (make-directory test-dir t)
            (with-temp-file main-el
              (insert ";;; -*- lexical-binding: t; -*-\n(defun ia-test-m () 1)\n"))
            (with-temp-file sub-el
              (insert ";;; -*- lexical-binding: t; -*-\n(defun ia-test-s () 2)\n"))
            (with-temp-file test-el
              (insert ";;; -*- lexical-binding: t; -*-\n(require 'missing-dep)\n"))
            (let ((ia/local-packages-dir root))
              (ia/load-dir-recursive "pkg" nil 0))
            (expect (member pkg load-path) :to-be-truthy)
            (expect (member sub load-path) :to-be nil)
            (expect (member test-dir load-path) :to-be nil)
            (expect (file-exists-p (concat main-el "c")) :to-be-truthy)
            (expect (file-exists-p (concat sub-el "c")) :to-be nil)
            (expect (file-exists-p (concat test-el "c")) :to-be nil))
        (delete-directory root t))))

  (it "adds and compiles valid subdirectories while skipping ignored and `.nosearch' dirs"
    (let* ((root (make-temp-file "ia-core-test-" t))
           (pkg (expand-file-name "pkg" root))
           (good-sub (expand-file-name "extra" pkg))
           (ignored-sub (expand-file-name "test" pkg))
           (nosearch-sub (expand-file-name "vendor" pkg))
           (hidden-sub (expand-file-name ".hidden" pkg))
           (good-el (expand-file-name "extra.el" good-sub))
           (ignored-el (expand-file-name "pkg-test.el" ignored-sub))
           (nosearch-el (expand-file-name "vend.el" nosearch-sub))
           (hidden-el (expand-file-name "hid.el" hidden-sub))
           (load-path load-path))
      (unwind-protect
          (progn
            (dolist (d (list good-sub ignored-sub nosearch-sub hidden-sub))
              (make-directory d t))
            (with-temp-file (expand-file-name ".nosearch" nosearch-sub)
              (insert ""))
            (dolist (f (list good-el ignored-el nosearch-el hidden-el))
              (with-temp-file f
                (insert ";;; -*- lexical-binding: t; -*-\n(defvar ia-test-v 1)\n")))
            (let ((ia/local-packages-dir root))
              (ia/load-dir-recursive "pkg" t 0))
            (expect (car load-path) :to-equal pkg)
            (expect (member good-sub load-path) :to-be-truthy)
            (expect (member ignored-sub load-path) :to-be nil)
            (expect (member nosearch-sub load-path) :to-be nil)
            (expect (member hidden-sub load-path) :to-be nil)
            (expect (file-exists-p (concat good-el "c")) :to-be-truthy)
            (expect (file-exists-p (concat ignored-el "c")) :to-be nil)
            (expect (file-exists-p (concat nosearch-el "c")) :to-be nil)
            (expect (file-exists-p (concat hidden-el "c")) :to-be nil))
        (delete-directory root t))))

  (it "omits non-Lisp subdirectories from `load-path' while traversing nested Lisp dirs"
    (let* ((root (make-temp-file "ia-core-test-" t))
           (pkg (expand-file-name "pkg" root))
           (assets (expand-file-name "assets" pkg))
           (contrib (expand-file-name "contrib" pkg))
           (nested (expand-file-name "nested" contrib))
           (nested-el (expand-file-name "nested.el" nested))
           (load-path load-path))
      (unwind-protect
          (progn
            (make-directory assets t)
            (make-directory nested t)
            (with-temp-file (expand-file-name "logo.png" assets)
              (insert "png"))
            (with-temp-file nested-el
              (insert ";;; -*- lexical-binding: t; -*-\n(defvar ia-test-n 1)\n"))
            (let ((ia/local-packages-dir root))
              (ia/load-dir-recursive "pkg" t 0))
            (expect (member pkg load-path) :to-be-truthy)
            (expect (member assets load-path) :to-be nil)
            (expect (member contrib load-path) :to-be nil)
            (expect (member nested load-path) :to-be-truthy)
            (expect (file-exists-p (concat nested-el "c")) :to-be-truthy))
        (delete-directory root t))))

  (it "respects FOLLOW-SYMLINKS for symlinked files and directories and avoids cycles"
    (let* ((root (make-temp-file "ia-core-test-" t))
           (ext (make-temp-file "ia-core-ext-" t))
           (pkg (expand-file-name "pkg" root))
           (ext-file (expand-file-name "ext.el" ext))
           (ext-sub (expand-file-name "ext-sub" ext))
           (ext-sub-file (expand-file-name "sub.el" ext-sub))
           (link-file (expand-file-name "linked.el" pkg))
           (link-dir (expand-file-name "linked-dir" pkg))
           (cycle-link (expand-file-name "loop" ext-sub))
           (load-path load-path))
      (unwind-protect
          (progn
            (make-directory pkg t)
            (make-directory ext-sub t)
            (with-temp-file ext-file
              (insert ";;; -*- lexical-binding: t; -*-\n(defvar ia-test-e 1)\n"))
            (with-temp-file ext-sub-file
              (insert ";;; -*- lexical-binding: t; -*-\n(defvar ia-test-es 1)\n"))
            (make-symbolic-link ext-file link-file)
            (make-symbolic-link ext-sub link-dir)
            (make-symbolic-link pkg cycle-link)
            (let ((ia/local-packages-dir root))
              ;; With FOLLOW-SYMLINKS nil, symlinks are skipped.
              (ia/load-dir-recursive "pkg" t 0 nil nil)
              (expect (member link-dir load-path) :to-be nil)
              (expect (file-exists-p (concat link-file "c")) :to-be nil)
              (expect (file-exists-p (concat link-dir "/sub.elc")) :to-be nil)
              ;; With FOLLOW-SYMLINKS non-nil, symlinks are followed without looping.
              (ia/load-dir-recursive "pkg" t 0 nil t)
              (expect (member link-dir load-path) :to-be-truthy)
              (expect (file-exists-p (concat link-file "c")) :to-be-truthy)
              (expect (file-exists-p (concat link-dir "/sub.elc")) :to-be-truthy)))
        (delete-directory root t)
        (delete-directory ext t))))

  (it "recompiles only outdated `.elc' files when ARG is nil and honors `no-byte-compile'"
    (let* ((root (make-temp-file "ia-core-test-" t))
           (pkg (expand-file-name "pkg" root))
           (stale-el (expand-file-name "stale.el" pkg))
           (stale-elc (concat stale-el "c"))
           (plain-el (expand-file-name "plain.el" pkg))
           (nobc-el (expand-file-name "nobc.el" pkg))
           (load-path load-path))
      (unwind-protect
          (progn
            (make-directory pkg)
            (with-temp-file stale-el
              (insert ";;; -*- lexical-binding: t; -*-\n(defvar ia-test-st 1)\n"))
            (with-temp-file plain-el
              (insert ";;; -*- lexical-binding: t; -*-\n(defvar ia-test-pl 1)\n"))
            (with-temp-file nobc-el
              (insert ";;; -*- lexical-binding: t; no-byte-compile: t; -*-\n"
                      "(defvar ia-test-nb 1)\n"))
            ;; Create an outdated .elc for stale.el only.
            (with-temp-file stale-elc (insert "old"))
            (set-file-times stale-elc (time-subtract nil 60))
            (let ((ia/local-packages-dir root))
              (ia/load-dir-recursive "pkg" nil nil)
              (expect (file-newer-than-file-p stale-el stale-elc) :to-be nil)
              (expect (with-temp-buffer
                        (insert-file-contents stale-elc)
                        (buffer-string))
                      :not :to-equal "old")
              (expect (file-exists-p (concat plain-el "c")) :to-be nil)
              (ia/load-dir-recursive "pkg" nil 0)
              (expect (file-exists-p (concat plain-el "c")) :to-be-truthy)
              (expect (file-exists-p (concat nobc-el "c")) :to-be nil)))
        (delete-directory root t))))

  (it "supports absolute paths and loads `<name>-autoloads.el'"
    (let* ((root (make-temp-file "ia-core-test-" t))
           (pkg (expand-file-name "mypkg" root))
           (autoload-file (expand-file-name "mypkg-autoloads.el" pkg))
           (load-path load-path)
           (ia/test-autoload-loaded nil))
      (unwind-protect
          (progn
            (make-directory pkg)
            (with-temp-file autoload-file
              (insert ";;; -*- lexical-binding: t; no-byte-compile: t; -*-\n"
                      "(setq ia/test-autoload-loaded t)\n"))
            (let ((ia/local-packages-dir nil))
              (expect (ia/load-dir-recursive pkg) :to-equal pkg))
            (expect ia/test-autoload-loaded :to-be t))
        (delete-directory root t))))

  (it "signals a user-error when DIR is relative and `ia/local-packages-dir' is nil or missing"
    (let ((ia/local-packages-dir nil))
      (expect (ia/load-dir-recursive "missing-pkg") :to-throw 'user-error))
    (let ((ia/local-packages-dir (make-temp-file "ia-core-test-" t)))
      (unwind-protect
          (expect (ia/load-dir-recursive "nonexistent") :to-throw 'user-error)
        (delete-directory ia/local-packages-dir t)))))

;;; ia-core-test.el ends here
