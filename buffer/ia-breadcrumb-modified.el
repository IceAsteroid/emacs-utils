;;; ia-breadcrumb-modified.el --- Modified breadcrumb-mode features  -*- lexical-binding: t; -*-

;;; Commentary:
;; Smooth truncation for `breadcrumb-mode' without immediately collapsing
;; each ancestor node to a single character.
;;
;; When the available width is smaller than the full breadcrumb path:
;; 1. Ancestor nodes shrink smoothly via water-filling (unused slack from
;;    shorter ancestors is redistributed to longer ones) down to
;;    `ia/breadcrumb-modified-ancestor-min-length' display columns.
;; 2. Once ancestors reach that minimum, the current (leaf) node shrinks
;;    down to the same minimum.
;; 3. If the window is still too narrow, outermost (leftmost) ancestors are
;;    dropped one by one so the current node remains visible on left-aligned
;;    header lines.
;;
;; Note: Unlike upstream `breadcrumb--summarize', this override measures
;; display columns (`string-width') instead of character counts so wide/CJK
;; characters do not overflow, and it intentionally ignores
;; `breadcrumb-dont-shorten' so narrow windows can still drop outermost
;; ancestors and trim the leaf.

;;; TODO:
;; 1. Add a variable `breadcrumb-ancestor-truncate-direction' to
;;    truncate from left or right.
;; 2. Inspect and evaluate whether parts of this can be proposed upstream.

;;; Code:

(require 'breadcrumb)

(defgroup ia/breadcrumb-modified nil
  "Customizations for modified `breadcrumb-mode' behavior."
  :group 'breadcrumb)

(defcustom ia/bc-md-ancestor-min-length 3
  "Minimum display width in columns for ancestor crumbs before dropping.
When the header or mode line is too narrow to show all crumbs in full,
ancestor crumbs shrink smoothly down to this width.  Once all kept
ancestors and the current crumb reach this minimum, outermost ancestors
are dropped from the left so the current crumb remains visible.

Values less than 1 are treated as 1."
  :type 'natnum
  :set (lambda (sym val)
         (set-default sym val)
         (force-mode-line-update t))
  :group 'ia/breadcrumb-modified)

(defun ia/bc-md--truncate (str width limit)
  "Truncate STR of display WIDTH to fit within LIMIT display columns.
Preserves text properties and trailing zero-width combining characters
that fit within LIMIT."
  (cond
   ((<= width limit) str)
   ((<= limit 0) "")
   (t
    (let ((len (length str))
          (idx 0)
          (col 0))
      (while (< idx len)
        (let ((next-col (+ col (char-width (aref str idx)))))
          (if (> next-col limit)
              (setq len idx)
            (setq col next-col
                  idx (1+ idx)))))
      (substring str 0 idx)))))

(defun ia/bc-md--water-fill (entries count budget)
  "Compute water-filling threshold for COUNT parent ENTRIES within BUDGET.
Each element of ENTRIES is a cons cell (CRUMB . WIDTH).

Return (SHARE . PLAIN-LONG), where parents with WIDTH <= SHARE remain
untruncated, the leftmost PLAIN-LONG parents with WIDTH > SHARE get
SHARE columns, and any remaining (rightmost) parents with WIDTH > SHARE
get (1+ SHARE) columns."
  (let ((rem-budget budget)
        (rem-count count)
        (settled-cap -1)
        (share 0)
        (done nil))
    (while (not done)
      (if (= rem-count 0)
          (setq done t)
        (setq share (/ rem-budget rem-count))
        (let ((next-budget rem-budget)
              (next-count rem-count)
              (changed nil))
          (dolist (entry entries)
            (let ((w (cdr entry)))
              (when (and (> w settled-cap) (<= w share))
                (setq next-budget (- next-budget w)
                      next-count (1- next-count)
                      changed t))))
          (if changed
              (setq settled-cap share
                    rem-budget next-budget
                    rem-count next-count)
            (setq done t)))))
    (let ((extra (if (> rem-count 0) (% rem-budget rem-count) 0)))
      (cons share (- rem-count extra)))))

(defun ia/bc-md--summarize-override (crumbs cutoff separator)
  "Summarize CRUMBS to fit within CUTOFF display columns, joined by SEPARATOR.
Intended as an `:override' advice for `breadcrumb--summarize'.

Smoothly shrinks ancestor crumbs down to
`ia/breadcrumb-modified-ancestor-min-length' columns using water-filling,
then shrinks the current crumb, and drops outermost ancestors from the
left once even minimum widths no longer fit."
  (let ((cutoff (if (numberp cutoff) (truncate cutoff) 0)))
    (cond
     ((or (null crumbs) (<= cutoff 0)) "")
     ((null (cdr crumbs))
      (let ((c (car crumbs)))
        (ia/bc-md--truncate c (string-width c) cutoff)))
     (t
      (let ((sep-w (string-width separator))
            (num-crumbs 0)
            (crumbs-w 0))
        (dolist (c crumbs)
          (setq num-crumbs (1+ num-crumbs)
                crumbs-w (+ crumbs-w (string-width c))))
        (if (<= (+ crumbs-w (* (1- num-crumbs) sep-w)) cutoff)
            (mapconcat #'identity crumbs separator)
          (let* ((rev-crumbs (reverse crumbs))
                 (current (car rev-crumbs))
                 (current-w (string-width current))
                 (min-len (max 1 (if (numberp ia/bc-md-ancestor-min-length)
                                     (truncate ia/bc-md-ancestor-min-length)
                                   1)))
                 (current-min (min current-w min-len))
                 (available (- cutoff current-min))
                 (kept-parents nil)
                 (kept-tail nil)
                 (kept-min-total 0)
                 (num-kept 0)
                 (rest (cdr rev-crumbs)))
            ;; Walk right-to-left (nearest to outermost) and stop as soon
            ;; as an ancestor's minimum width plus separator does not fit.
            (while rest
              (let* ((p (car rest))
                     (pw (string-width p))
                     (p-min (min pw min-len))
                     (cost (+ p-min sep-w)))
                (if (>= available cost)
                    (let ((cell (cons (cons p pw) kept-parents)))
                      (unless kept-tail (setq kept-tail cell))
                      (setq kept-parents cell
                            available (- available cost)
                            kept-min-total (+ kept-min-total p-min)
                            num-kept (1+ num-kept)
                            rest (cdr rest)))
                  (setq rest nil))))
            (let* ((new-sep-w (* num-kept sep-w))
                   (current-budget (max 0 (- cutoff new-sep-w kept-min-total)))
                   (current-target (min current-w current-budget))
                   (parent-budget (max 0 (- cutoff new-sep-w current-target)))
                   (current-str (ia/bc-md--truncate current current-w
                                                    current-target)))
              (if (null kept-parents)
                  current-str
                (let* ((wf (ia/bc-md--water-fill kept-parents num-kept
                                                 parent-budget))
                       (share (car wf))
                       (plain-long (cdr wf))
                       (cursor kept-parents))
                  ;; Reuse the freshly allocated `kept-parents' spine in-place.
                  (while cursor
                    (let* ((entry (car cursor))
                           (p (car entry))
                           (pw (cdr entry)))
                      (setcar cursor
                              (if (<= pw share)
                                  p
                                (ia/bc-md--truncate
                                 p pw (if (> plain-long 0)
                                          (progn
                                            (setq plain-long (1- plain-long))
                                            share)
                                        (1+ share)))))
                      (setq cursor (cdr cursor))))
                  (setcdr kept-tail (list current-str))
                  (mapconcat #'identity kept-parents separator)))))))))))

;;;###autoload
(define-minor-mode ia/breadcrumb-modified-mode
  "Global minor mode that modifies `breadcrumb-mode' truncation.

When enabled, `breadcrumb--summarize' is overridden with
`ia/breadcrumb-modified--summarize-override' so ancestor crumbs
smoothly shrink to `ia/breadcrumb-modified-ancestor-min-length'
columns before outermost ancestors are dropped."
  :group 'ia/breadcrumb-modified
  :global t
  (if ia/breadcrumb-modified-mode
      (advice-add #'breadcrumb--summarize :override
                  #'ia/bc-md--summarize-override)
    (advice-remove #'breadcrumb--summarize
                   #'ia/bc-md--summarize-override))
  (force-mode-line-update t))

(provide 'ia-breadcrumb-modified)

;;; ia-breadcrumb-modified.el ends here

;; Local Variables:
;; read-symbol-shorthands: (("ia/bc-md-" . "ia/breadcrumb-modified-"))
;; End:
