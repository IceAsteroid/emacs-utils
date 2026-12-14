;;; ia-core-utility.el --- Core features  -*- lexical-binding: t; -*-

;; Author: IceAsteroid
;; URL: https://github.com/IceAsteroid/emacs-utils
;; SPDX-License-Identifier: GPL-3.0-or-later

;;; Commentary:
;; Core features used by this repository and by a user's configuration.
;; A file that uses `ia/feat-chunk' requires this library.

;;; Code:

(require 'package)
(require 'package-vc)

(defvar byte-compile-ignore-files)

(defgroup ia/core-utility nil
  "Customizations for core utilities."
  :group 'convenience)

(defcustom ia/load-dir-ignored-directories
  (append '("test" "tests" "build" "doc" "docs")
          vc-directory-exclusion-list)
  "Directory basenames pruned by `ia/load-dir-recursive' when recursing.
Each element is a directory name without a parent path.  Use this list
to skip directories whose Emacs Lisp files should not be added to
`load-path' or compiled (such as test suites) and version-control
directories.  Subdirectories without Lisp files are already omitted
from `load-path' automatically and do not need to be listed here.
Hidden directories starting with `.' and subdirectories containing a
`.nosearch' file are always pruned."
  :group 'ia/core-utility
  :type '(repeat string))

(defmacro ia/feat-chunk (name enable-p &rest body)
  "Evaluate BODY when ENABLE-P is non-nil.
NAME labels the group for a reader; it is not evaluated.  When ENABLE-P
is literally nil, BODY is omitted at macroexpansion time.  Otherwise
ENABLE-P is evaluated when the form runs, so a byte-compiled file tests
the Emacs that loads it, not the Emacs that compiled it."
  (declare (indent 2))
  (ignore name)
  (unless (null enable-p)
    `(when ,enable-p
       ,@body)))

(eval-and-compile ;; For the function below in use with macros like use-package.
  (defvar-local ia/local-packages-dir nil
    "Local root directory for custom Emacs packages.
This should be set per-file instead of global.  Used by
`ia/load-dir-recursive' and `ia/package-vc-install-local'.")
  (defun ia/load-dir--has-lisp-p (dir)
    "Return non-nil if DIR directly contains an Emacs Lisp file."
    (let ((files (directory-files dir t "\\`[^.].*\\.el\\(?:c\\|\\.gz\\)?\\'" t))
          (found nil))
      (while (and files (not found))
        (unless (file-directory-p (car files))
          (setq found t))
        (setq files (cdr files)))
      found))
  (defun ia/load-dir--subdirs (root-dir &optional follow-symlinks visited nested-p)
    "Return ROOT-DIR and its loadable subdirectories in top-down order.
Skip hidden directories, subdirectories containing a `.nosearch' file,
and directories whose basename is in `ia/load-dir-ignored-directories'.
Include a subdirectory only when it directly contains an Emacs Lisp
file, while still traversing intermediate directories.  ROOT-DIR itself
is always included unless NESTED-P is non-nil.  Symlinked
subdirectories are skipped unless FOLLOW-SYMLINKS is non-nil.  VISITED
is an optional hash table of canonical directory names already
traversed."
    (let* ((root (directory-file-name (expand-file-name root-dir)))
           (visited (or visited (make-hash-table :test #'equal)))
           (canon (file-truename root))
           (dirs nil))
      (unless (gethash canon visited)
        (puthash canon t visited)
        (when (or (not nested-p) (ia/load-dir--has-lisp-p root))
          (setq dirs (list root)))
        (dolist (entry (directory-files root t "\\`[^.]"))
          (let ((name (file-name-nondirectory entry)))
            (when (and (file-directory-p entry)
                       (or follow-symlinks
                           (not (file-symlink-p entry)))
                       (not (member name ia/load-dir-ignored-directories))
                       (not (file-exists-p (expand-file-name ".nosearch" entry))))
              (setq dirs
                    (nconc dirs
                           (ia/load-dir--subdirs entry follow-symlinks visited t)))))))
      dirs))
  (defun ia/load-dir--compile-dir (dir &optional arg force follow-symlinks)
    "Byte-recompile Emacs Lisp files directly inside DIR.
Subdirectories of DIR are not traversed.  ARG, FORCE and
FOLLOW-SYMLINKS follow `byte-recompile-directory': ARG nil recompiles
only files with an outdated `.elc' file; ARG 0 also compiles `.el'
files without a `.elc' file without prompting; any other non-nil ARG
prompts before compiling `.el' files without a `.elc' file.  FORCE
non-nil recompiles up-to-date `.elc' files.  FOLLOW-SYMLINKS non-nil
compiles symlinked `.el' files."
    (require 'bytecomp)
    (let ((default-directory (file-name-as-directory dir))
          (ignore-files-regexp
           (if byte-compile-ignore-files
               (mapconcat #'identity byte-compile-ignore-files "\\|")
             regexp-unmatchable))
          (norm-arg (and arg (prefix-numeric-value arg))))
      (dolist (source (directory-files dir t "\\`[^.]"))
        (let ((file (file-name-nondirectory source)))
          (when (and (not (file-directory-p source))
                     (string-match-p emacs-lisp-file-regexp source)
                     (file-readable-p source)
                     (or follow-symlinks
                         (not (file-symlink-p source)))
                     (not (auto-save-file-name-p source))
                     (not (equal file dir-locals-file))
                     (not (string-match-p ignore-files-regexp source)))
            (byte-recompile-file source force norm-arg))))))
  (defun ia/load-dir-recursive (dir &optional sub-dir-p arg force follow-symlinks)
    "Add DIR under `ia/local-packages-dir' to `load-path' and recompile it.
If DIR is relative, resolve it against `ia/local-packages-dir'.
SUB-DIR-P non-nil also adds and recompiles non-ignored subdirectories
of DIR that contain Emacs Lisp files; when SUB-DIR-P is nil,
subdirectories are neither added to `load-path' nor compiled.  ARG,
FORCE and FOLLOW-SYMLINKS are passed to `ia/load-dir--compile-dir'.
After updating `load-path' and recompiling, load `<name>-autoloads.el'
or `autoloads.el' from DIR if present, and return the expanded DIR."
    (let* ((root-dir
            (if (file-name-absolute-p dir)
                (directory-file-name (expand-file-name dir))
              (directory-file-name
               (expand-file-name
                dir
                (or ia/local-packages-dir
                    (user-error
                     "Cannot load local directory: `ia/local-packages-dir' is nil"))))))
           (pkg-name (file-name-nondirectory root-dir))
           (pkg-autoload (expand-file-name (format "%s-autoloads.el" pkg-name) root-dir))
           (generic-autoload (expand-file-name "autoloads.el" root-dir)))
      (unless (file-directory-p root-dir)
        (user-error "Cannot load local directory: %S does not exist" root-dir))
      (let ((dirs (if sub-dir-p
                      (ia/load-dir--subdirs root-dir follow-symlinks)
                    (list root-dir))))
        ;; Update `load-path' before compiling so files can `require'
        ;; sibling libraries in the same directory tree.
        (dolist (d (reverse dirs))
          (add-to-list 'load-path d))
        (dolist (d dirs)
          (ia/load-dir--compile-dir d arg force follow-symlinks)))
      ;; Load autoload files.
      (cond
       ((file-exists-p pkg-autoload) (load pkg-autoload nil t))
       ((file-exists-p generic-autoload) (load generic-autoload nil t)))
      ;; Return for the caller.
      root-dir)))

(defun ia/package-install (pkg)
  "Install PKG if not installed, and load the package immediately."
  (unless (package-installed-p pkg)
    ;; Refresh archives if empty for fresh install, to prevent package not found.
    (unless package-archive-contents
      (package-refresh-contents))
    (package-install pkg))
  (require pkg))

(defun ia/package-vc-install (package &optional rev backend name)
  "Install PACKAGE if not installed, and load it immediately.
REV, BACKEND and NAME have the same meaning as in
`package-vc-install'."
  (let* ((pkg-car package)
         ;; if package's a list and contains name, and the NAME arg is
         ;; also specified, choose the package's over NAME's.
         (name (or (and (symbolp pkg-car) pkg-car)
                   name)))
    (unless (package-installed-p name)
      ;; Refresh to ensure to find out dependencies.
      (unless package-archive-contents
        (package-refresh-contents))
      (package-vc-install package rev backend name))
    (require package)))

(defun ia/package-vc-install-local (package &optional dir)
  "Install local PACKAGE from checkout DIR, or from `ia/local-packages-dir'.
DIR defaults to the PACKAGE name under `ia/local-packages-dir'.  A
checkout with a Lisp directory gets a `:lisp-dir' recipe, as pdf-tools
does."
  (let* ((pkg-sym (if (stringp package) (intern package) package))
         (pkg-str (symbol-name pkg-sym))
         (checkout-dir
          (if dir
              (expand-file-name dir)
            (expand-file-name
             pkg-str
             ;; Explicitly bail out user-error if
             ;; `ia/local-packages-dir' is nil and DIR is not
             ;; specified.  to prevent implicitly to fallback to
             ;; `default-directory' when expanding the path with
             ;; `expand-file-name'.
             (or ia/local-packages-dir
                 (user-error "Cannot install local package: `ia/local-packages-dir' is nil")))))
         (lisp-dir (expand-file-name "lisp" checkout-dir)))
    ;; Guard to check the path validation of `checkout-dir', before
    ;; feeding to `package-vc-install-from-checkout' that creates
    ;; dangling symlink if invalid.
    (unless (file-directory-p checkout-dir)
      (user-error "Cannot install local package: checkout directory %S does not exist"
                  checkout-dir))
    (unless (package-installed-p pkg-sym)
      ;; 1. Refresh archives so it can find dependencies like tablist
      (unless package-archive-contents
        (package-refresh-contents))

      ;; 2. In Emacs 30, we can cleanly inject the lisp-dir spec into the global
      ;; list, and package-vc-install-from-checkout will actually respect it!
      (when (file-directory-p lisp-dir)
        (add-to-list 'package-vc-selected-packages
                     (list pkg-sym :lisp-dir "lisp")))
      ;; 3. Let the Emacs 30 native engine do the rest perfectly
      (package-vc-install-from-checkout checkout-dir pkg-str))
    (require pkg-sym)))

(defun ia/ensure-substring (string substring &optional separator prepend regexp-p)
  "Ensure literal SUBSTRING is in STRING and return the resulting string.

SEPARATOR is a character or a string to insert between SUBSTRING and
STRING in the returned string.  PREPEND non-nil puts SUBSTRING before
STRING; otherwise SUBSTRING follows it.  REGEXP-P non-nil treats
SUBSTRING as a regexp.

This does not prevent a partial match such as `mac' matching `emacs';
use `ia/ensure-substring-item' instead."
  (let ((pattern (if regexp-p
                     substring
                   ;; Treat SUBSTRING as a literal by default.
                   (regexp-quote substring))))
    (if (string-match-p pattern string)
        string
      (if prepend
          (concat substring separator string)
        (concat string separator substring)))))

(defun ia/ensure-substring-item (string item separator &optional prepend)
  "Ensure ITEM is in the separated STRING without partial matches.
SEPARATOR separates the items.  PREPEND non-nil puts ITEM before the
other items; otherwise ITEM follows them.  A partial match such as
`mac' matching `emacs' is not a match."
  (let ((items (split-string string separator)))
    (if (member item items)
        string ;; The exact item is already in the list
      ;; Otherwise, add it and rejoin the string
      (let ((new-items (if prepend
                           (cons item items)
                         (append items (list item)))))
        ;; mapconcat takes: (FUNCTION SEQUENCE SEPARATOR)
        (mapconcat #'identity new-items separator)))))

(provide 'ia-core-utility)

;;; ia-core-utility.el ends here
