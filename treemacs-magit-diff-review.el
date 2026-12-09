;;; treemacs-magit-diff-review.el --- Inline review display -*- lexical-binding: t -*-

;;; Commentary:
;; Optional diff-review renderer for treeview-magit.

;;; Code:
(require 'treemacs-magit-mode)
(require 'diff-review)
(require 'repeat)

(declare-function diff-review-open-file "diff-review"
                  (review-file path root base &optional head comparison))

(defcustom treemacs-magit-diff-review-auto-attach t
  "When non-nil, attach visited files to an active Treeview diff-review.
Applies when `treemacs-magit-file-display' is `diff-review' and a
Treeview diff-review session is visible in the destination frame."
  :type 'boolean
  :group 'treemacs)

(defvar treemacs-magit--opening-review-tree nil)
(defvar-local treemacs-magit--review-tree nil)
(defvar-local treemacs-magit--review-session nil)
(defvar-local treemacs-magit--review-followed nil)
(defvar-local treemacs-magit--review-enabled-line-numbers nil)
(defvar treemacs-magit--review-last-visit nil)
(defvar treemacs-magit--review-file-only-visit nil)
(defvar treemacs-magit--review-attaching nil)
(defvar treemacs-magit--repeat-reviews nil)
(defvar treemacs-magit--review-enabled-repeat nil)

(defun treemacs-magit--review-release-repeat ()
  "Give up ownership of Repeat mode after an explicit change."
  (setq treemacs-magit--review-enabled-repeat nil)
  (remove-hook 'repeat-mode-hook #'treemacs-magit--review-release-repeat))

(defun treemacs-magit--review-enable-repeat (review)
  "Enable Repeat mode for the lifetime of REVIEW."
  (cl-pushnew review treemacs-magit--repeat-reviews)
  (unless repeat-mode
    (repeat-mode 1)
    (setq treemacs-magit--review-enabled-repeat t)
    (add-hook 'repeat-mode-hook #'treemacs-magit--review-release-repeat)))

(defun treemacs-magit--review-end-repeat ()
  "Turn off Repeat mode when the last Treeview review that needed it ends."
  (setq treemacs-magit--repeat-reviews
        (delq (current-buffer) treemacs-magit--repeat-reviews))
  (when (and treemacs-magit--review-enabled-repeat
             (null treemacs-magit--repeat-reviews))
    (treemacs-magit--review-release-repeat)
    (repeat-mode -1)))

(advice-add 'diff-review--end :after #'treemacs-magit--review-end-repeat)

(defun treemacs-magit--review-reset-visit-state (&optional tree)
  "Invalidate cached visit state, optionally restricted to TREE."
  (when (or (null tree)
            (eq (nth 2 treemacs-magit--review-last-visit) tree))
    (setq treemacs-magit--review-last-visit nil))
  (when (or (null tree)
            (eq (nth 2 treemacs-magit--review-file-only-visit) tree))
    (setq treemacs-magit--review-file-only-visit nil))
  (if tree
      (when (buffer-live-p tree)
        (with-current-buffer tree
          (setq treemacs-magit--review-followed nil)))
    (dolist (buffer (buffer-list))
      (when (local-variable-p 'treemacs-magit--review-followed buffer)
        (with-current-buffer buffer
          (setq treemacs-magit--review-followed nil))))))

(defun treemacs-magit--review-close (&optional keep)
  "End reviews owned by the current tree, except the review file KEEP.
Use diff-review's lifecycle so real files and unsaved edits survive while
revision buffers, decorations, and review ownership are cleaned up."
  (let ((tree (current-buffer)))
    (dolist (review (buffer-list))
      (when (and (buffer-live-p review)
                 (eq (buffer-local-value 'treemacs-magit--review-tree review) tree)
                 (not (and keep (equal (buffer-local-value 'buffer-file-name review)
                                       keep))))
        (with-current-buffer review
          (unless (diff-review-quit)
            (user-error "Review could not be closed: %s" (buffer-name review))))
        (when (buffer-live-p tree)
          (with-current-buffer tree
            (when (eq treemacs-magit--review-session review)
              (setq treemacs-magit--review-session nil))))
        (treemacs-magit--review-reset-visit-state tree)))
    (when (buffer-live-p tree)
      (with-current-buffer tree
        (unless (buffer-live-p treemacs-magit--review-session)
          (setq treemacs-magit--review-session nil)
          (treemacs-magit--review-reset-visit-state tree))))))

(advice-add 'treemacs-magit--cleanup-buffer :before #'treemacs-magit--review-close)
(advice-add 'treemacs-magit--display-empty-unstaged :before
            #'treemacs-magit--review-close)

(defun treemacs-magit--review-before-tree-display (buffer)
  "End BUFFER's previous reviews before rebuilding the tree.
This also handles a new comparison with no changed files to open."
  (with-current-buffer buffer
    (treemacs-magit--review-close)))

(advice-add 'treemacs-magit--display-buffer :before
            #'treemacs-magit--review-before-tree-display)


(defun treemacs-magit--review-tree-buffer ()
  "Return the tree owning the current review, if any."
  (or treemacs-magit--opening-review-tree
      (and (buffer-live-p diff-review--review)
           (buffer-local-value 'treemacs-magit--review-tree diff-review--review))))

(defun treemacs-magit--review-line-numbers ()
  "Show line numbers for a Treeview review while preserving existing settings."
  (if (and diff-review-file-mode
           (buffer-live-p (treemacs-magit--review-tree-buffer)))
      (unless (or (bound-and-true-p display-line-numbers-mode) display-line-numbers)
        (display-line-numbers-mode 1)
        (setq treemacs-magit--review-enabled-line-numbers t))
    (when treemacs-magit--review-enabled-line-numbers
      (setq treemacs-magit--review-enabled-line-numbers nil)
      (display-line-numbers-mode -1))))

(add-hook 'diff-review-file-mode-hook #'treemacs-magit--review-line-numbers)

(defun treemacs-magit--review-header-button (label command)
  "Return a clickable header LABEL invoking COMMAND in its file window."
  (let ((map (make-sparse-keymap)))
    (define-key map [header-line down-mouse-1] #'ignore)
    (define-key map [header-line mouse-1]
      (lambda (event)
        (interactive "e")
        (select-window (posn-window (event-start event)))
        (call-interactively command)
        (set-buffer (window-buffer (selected-window)))))
    (propertize (format "[%s]" label) 'local-map map
                'face 'mode-line-emphasis 'mouse-face 'highlight
                'help-echo (symbol-name command))))

(defconst treemacs-magit--review-toolbar
  (mapconcat (lambda (button) (apply #'treemacs-magit--review-header-button button))
             '(("Previous" diff-review-previous-hunk)
               ("Next" diff-review-next-hunk)
               ("Difftastic" treemacs-magit-difftastic-file)) " ")
  "File navigation and Difftastic controls for Treeview reviews.")

(defconst treemacs-magit--review-removed-buttons
  (cons (treemacs-magit--review-header-button "Hide removed" #'diff-review-toggle-inline-removed)
        (treemacs-magit--review-header-button "Show removed" #'diff-review-toggle-inline-removed))
  "Buttons for toggling inline removed lines in a review.")

(defun treemacs-magit--review-file-header (original)
  "Render Treeview's controls alongside the native status from ORIGINAL."
  (if (buffer-live-p (treemacs-magit--review-tree-buffer))
      (let ((diff-review-file-header-keys nil))
        (concat " " treemacs-magit--review-toolbar " "
                (if (diff-review--in-review diff-review--inline-removed)
                    (car treemacs-magit--review-removed-buttons)
                  (cdr treemacs-magit--review-removed-buttons))
                "  " (funcall original)))
    (funcall original)))

(advice-add 'diff-review--file-header :around #'treemacs-magit--review-file-header)

(defconst treemacs-magit--lsp-breadcrumb
  '(t (:eval (window-parameter nil 'lsp-headerline--string)))
  "The header element installed by `lsp-headerline-breadcrumb-mode'.")

(defun treemacs-magit--review-set-header (original variable value)
  "Set VARIABLE to VALUE through ORIGINAL, composing Treeview review headers."
  (when (and (eq variable 'header-line-format)
             (buffer-live-p (treemacs-magit--review-tree-buffer)))
    ;; Older diff-review releases supply a bare evaluation form.
    (when (eq (car-safe value) :eval)
      (setq value (list value)))
    (when (bound-and-true-p lsp-headerline-breadcrumb-mode)
      (setq value (append value (list treemacs-magit--lsp-breadcrumb)))))
  (funcall original variable value))

(advice-add 'diff-review--set :around #'treemacs-magit--review-set-header)

(defun treemacs-magit--review-order-lsp-header (&rest _)
  "Keep the review header first when LSP prepends its breadcrumb."
  (when (and diff-review-file-mode
             (buffer-live-p (treemacs-magit--review-tree-buffer))
             (assq 'header-line-format diff-review--saved)
             (equal (car-safe header-line-format) treemacs-magit--lsp-breadcrumb))
    (setq header-line-format
          (append (cdr header-line-format) (list treemacs-magit--lsp-breadcrumb)))))

(with-eval-after-load 'lsp-headerline
  (advice-add 'lsp-headerline-breadcrumb-mode :after #'treemacs-magit--review-order-lsp-header))

(defun treemacs-magit--review-select-tree-node (tree path &optional frame)
  "Select PATH in TREE without moving keyboard focus.
When FRAME is non-nil, look up TREE's window on that frame."
  (when-let* ((window (get-buffer-window tree frame)))
    (with-selected-window window
      (treemacs-goto-extension-node path))))

(defun treemacs-magit--review-follow-key (window buffer file tree tree-window)
  "Return an identity key for TREE-WINDOW tracking FILE in BUFFER/WINDOW."
  (list window
        buffer
        file
        (buffer-local-value 'treemacs-magit--rendered-root tree)
        tree-window
        (window-point tree-window)))

(defun treemacs-magit--review-follow-key-equal-p (left right)
  "Return non-nil when follow keys LEFT and RIGHT match."
  (and left right
       (eq (nth 0 left) (nth 0 right))
       (eq (nth 1 left) (nth 1 right))
       (equal (nth 2 left) (nth 2 right))
       (eq (nth 3 left) (nth 3 right))
       (eq (nth 4 left) (nth 4 right))
       (eql (nth 5 left) (nth 5 right))))

(defun treemacs-magit--review-record-followed (tree window buffer file &optional frame)
  "Record that TREE tracks FILE for BUFFER displayed in WINDOW."
  (when-let* (((buffer-live-p tree))
              (tree-window (get-buffer-window tree frame)))
    (with-current-buffer tree
      (setq treemacs-magit--review-followed
            (treemacs-magit--review-follow-key
             window buffer file tree tree-window)))))

(defun treemacs-magit--review-follow ()
  "Follow review navigation without selecting the tree window."
  (when (and (bound-and-true-p diff-review-file-mode)
             diff-review--file-path)
    (let* ((tree (treemacs-magit--review-tree-buffer))
           (file diff-review--file-path)
           (tree-window (and (buffer-live-p tree) (get-buffer-window tree))))
      (when tree-window
        (let* ((window (selected-window))
               (buffer (current-buffer))
               (key (treemacs-magit--review-follow-key
                     window buffer file tree tree-window)))
          (unless (treemacs-magit--review-follow-key-equal-p
                   key (buffer-local-value 'treemacs-magit--review-followed tree))
            (with-current-buffer tree
              (let ((position (point-min)) found)
                (while (and (< position (point-max)) (not found))
                  (let ((node (get-text-property position :node)))
                    (when (and (treemacs-magit-node-p node)
                               (equal (treemacs-magit-node-path node)
                                      (expand-file-name file treemacs-magit--repository)))
                      (setq found (treemacs-button-get position :path))))
                  (setq position (next-single-property-change position :node nil (point-max))))
                (when found
                  (treemacs-magit--review-select-tree-node tree found))))
            (treemacs-magit--review-record-followed tree window buffer file)))))))

(defun treemacs-magit--review-tree-file-paths (node parent)
  "Return the extension paths of files below NODE in tree order.
PARENT is the extension path leading to NODE's parent."
  (let ((path (append parent (list (treemacs-magit-node-key node)))))
    (if-let* ((children (treemacs-magit-node-children node)))
        (cl-mapcan (lambda (child)
                     (treemacs-magit--review-tree-file-paths child path))
                   children)
      (when (and (treemacs-magit-node-status node)
                 (not (treemacs-magit-node-collapsed node)))
        (list path)))))

(defun treemacs-magit--review-step-file (tree forward)
  "Move to the adjacent review file in TREE, down if FORWARD is non-nil.
Return non-nil if the current file is listed in TREE."
  (let* ((file diff-review--file-path)
         (paths (with-current-buffer tree
                  (when treemacs-magit--rendered-root
                    (treemacs-magit--review-tree-file-paths
                     treemacs-magit--rendered-root '(treemacs-magit)))))
         (remaining (seq-drop-while
                     (lambda (path) (not (equal (car (last path)) file)))
                     (if forward paths (nreverse paths)))))
    (when remaining
      (let ((destination
             (diff-review--in-review
               (cl-loop for path in (cdr remaining)
                        for index = (diff-review--file-index (car (last path)))
                        when index return (cons index path)))))
        (if destination
            (let ((buffer (diff-review--in-review
                            (diff-review--open (car destination)))))
              (set-buffer buffer)
              (when (and (not forward) diff-review--hunks)
                (diff-review--goto-hunk (car (last diff-review--hunks))))
              (treemacs-magit--review-select-tree-node tree (cdr destination))
              (treemacs-magit--review-record-followed
               tree (selected-window) buffer (car (last (cdr destination)))))
          (message "%s hunk of the %s file in this comparison"
                   (if forward "Last" "First") (if forward "last" "first"))))
      t)))

(defun treemacs-magit--review-walk-hunks (original forward)
  "Run ORIGINAL within a file and use tree order when crossing files.
FORWARD is non-nil for next-hunk navigation."
  (let ((tree (treemacs-magit--review-tree-buffer))
        (line (line-number-at-pos))
        (first (car diff-review--hunks)))
    (unless (and (buffer-live-p tree)
                 (if forward
                     (not (seq-some (lambda (hunk) (> (diff-review--hunk-line hunk) line))
                                    diff-review--hunks))
                   (or (null first)
                       (< line (+ (diff-review--hunk-line first)
                                  (max 1 (plist-get first :count))))))
                 (treemacs-magit--review-step-file tree forward))
      (funcall original))))

(defun treemacs-magit--review-next-hunk (original)
  "Run ORIGINAL with Treeview's forward file order."
  (treemacs-magit--review-walk-hunks original t))

(defun treemacs-magit--review-previous-hunk (original)
  "Run ORIGINAL with Treeview's backward file order."
  (treemacs-magit--review-walk-hunks original nil))

(advice-add 'diff-review-next-hunk :around #'treemacs-magit--review-next-hunk)
(advice-add 'diff-review-previous-hunk :around #'treemacs-magit--review-previous-hunk)

(defconst treemacs-magit--added-mark
  (propertize " " 'display
              `((margin left-margin) ,(propertize "+" 'face 'diff-indicator-added))))

(defvar-local treemacs-magit--markdown-window-marks nil
  "Alist of Markdown review windows and their visible added-line overlays.")

(defvar-local treemacs-magit--markdown-window-states nil
  "Alist of Markdown review windows and their cached layout state plists.")

(defvar-local treemacs-magit--markdown-decorate-gen 0
  "Generation counter incremented each time Markdown review anchors are rebuilt.")

(defvar treemacs-magit--markdown-tracked-buffers nil
  "Live buffers that currently hold window-specific Markdown review markers.")

(defun treemacs-magit--markdown-overlay-visible-p (overlay window)
  "Return non-nil when OVERLAY applies to WINDOW."
  (let ((owner (overlay-get overlay 'window)))
    (or (null owner) (eq owner window))))

(defun treemacs-magit--markdown-string-extra-rows (string width)
  "Return extra screen rows added by newlines in STRING for display WIDTH."
  (if (not (and (stringp string) (string-search "\n" string)))
      0
    (let ((lines (split-string string "\n"))
          (rows 0))
      (while (cdr lines)
        (let ((line-width (string-width (car lines))))
          (setq rows (+ rows (if (and (> width 0) (> line-width width))
                                 (ceiling line-width width)
                               1))))
        (setq lines (cdr lines)))
      rows)))

(defun treemacs-magit--markdown-collect-multiline-overlays (window start end)
  "Collect multiline `before-string', `display', and `after-string' overlays.
Return a cons (BEFORE-LIST . INLINE-LIST) for overlays visible in WINDOW
overlapping [START, END]."
  (let ((before-list nil)
        (inline-list nil))
    (dolist (overlay (overlays-in start end))
      (when (treemacs-magit--markdown-overlay-visible-p overlay window)
        (let ((before (overlay-get overlay 'before-string)))
          (when (and (stringp before) (string-search "\n" before))
            (push (cons (overlay-start overlay) before) before-list)))
        (let ((display (overlay-get overlay 'display)))
          (when (and (stringp display) (string-search "\n" display))
            (push (list 'display (overlay-start overlay) display) inline-list)))
        (let ((after (overlay-get overlay 'after-string)))
          (when (and (stringp after) (string-search "\n" after))
            (push (list 'after (overlay-end overlay) after) inline-list)))))
    (cons before-list inline-list)))

(defun treemacs-magit--markdown-before-rows (before-list pos width)
  "Return screen rows consumed by multiline `before-string' overlays at POS."
  (if (null before-list)
      0
    (let ((rows 0))
      (dolist (item before-list)
        (when (= (car item) pos)
          (setq rows (+ rows (treemacs-magit--markdown-string-extra-rows
                              (cdr item) width)))))
      rows)))

(defun treemacs-magit--markdown-inline-extra-rows (inline-list start end width)
  "Return extra rows from multiline `display' or `after-string' in [START, END)."
  (if (null inline-list)
      0
    (let ((rows 0))
      (dolist (item inline-list)
        (let ((kind (nth 0 item))
              (pos (nth 1 item))
              (str (nth 2 item)))
          (when (if (eq kind 'display)
                    (and (>= pos start) (< pos end))
                  (and (> pos start) (<= pos end)))
            (setq rows (+ rows (treemacs-magit--markdown-string-extra-rows
                                str width))))))
      rows)))

(defun treemacs-magit--markdown-soft-break-before-p (pos)
  "Return non-nil when POS immediately follows a displayed soft-break newline."
  (and (> pos (point-min))
       (eq (char-before pos) ?\n)
       (let ((display (get-char-property (1- pos) 'display)))
         (and display (not (and (stringp display)
                                (string-suffix-p "\n" display)))))))

(defun treemacs-magit--markdown-walk-rows
    (window start max-rows pmin pmax avail-width initial-vscroll &optional stop-at)
  "Walk visual rows in WINDOW starting at START for up to MAX-ROWS screen rows.
When STOP-AT is non-nil, stop once buffer position reaches or passes STOP-AT.
Return (ROWS . USED-ROWS), with ROWS entries of (ROW-START ROW-END HEIGHT)."
  (if (or (<= max-rows 0) (> start pmax))
      (cons nil 0)
    (let* ((scan-end
            (min pmax
                 (if stop-at
                     stop-at
                   (save-excursion
                     (goto-char start)
                     (vertical-motion max-rows window 0)
                     (point)))))
           (ml (treemacs-magit--markdown-collect-multiline-overlays
                window start scan-end))
           (before-list (car ml))
           (inline-list (cdr ml))
           (row-count 0)
           (rows nil)
           (done nil))
      (save-excursion
        (goto-char start)
        (while (and (not done)
                    (< row-count max-rows)
                    (or (null stop-at) (< (point) stop-at)))
          (let* ((row-start (point))
                 (before-rows
                  (treemacs-magit--markdown-before-rows
                   before-list row-start avail-width)))
            (when (and (zerop row-count) (> initial-vscroll 0))
              (setq before-rows (max 0 (- before-rows initial-vscroll))))
            (if (>= (+ row-count before-rows) max-rows)
                (setq done t)
              (let* ((moved (vertical-motion 1 window 0))
                     (next-pos (point))
                     (extra-rows
                      (if (> next-pos row-start)
                          (treemacs-magit--markdown-inline-extra-rows
                           inline-list row-start next-pos avail-width)
                        0))
                     (used (+ before-rows (if (> moved 0) moved 1) extra-rows)))
                (cond
                 ((<= moved 0)
                  (push (list row-start (1+ pmax) used) rows)
                  (setq row-count (+ row-count used)
                        done t))
                 ((<= next-pos row-start)
                  (let ((step-end (min (1+ row-start) (1+ pmax))))
                    (push (list row-start step-end used) rows)
                    (setq row-count (+ row-count used))
                    (if (< row-start pmax)
                        (goto-char (1+ row-start))
                      (setq done t))))
                 (t
                  (push (list row-start next-pos used) rows)
                  (setq row-count (+ row-count used))
                  (when (>= next-pos pmax)
                    (when (and (< row-count max-rows)
                               (> pmax pmin)
                               (eq (char-before pmax) ?\n)
                               (or (null stop-at) (< pmax stop-at)))
                      (push (list pmax (1+ pmax) 1) rows)
                      (setq row-count (1+ row-count)))
                    (setq done t)))))))))
      (cons (nreverse rows) row-count))))

(defun treemacs-magit--markdown-take-rows (rows max-rows)
  "Return (TAKEN . USED-ROWS) taking leading entries of ROWS within MAX-ROWS."
  (let ((taken nil)
        (used 0))
    (while (and rows (<= (+ used (nth 2 (car rows))) max-rows))
      (setq used (+ used (nth 2 (car rows))))
      (push (car rows) taken)
      (setq rows (cdr rows)))
    (cons (nreverse taken) used)))

(defun treemacs-magit--markdown-fontified-p (start end)
  "Return non-nil when [START, END) has no unfontified characters."
  (or (>= start end)
      (not (text-property-any start end 'fontified nil))))

(defun treemacs-magit--markdown-rows-end (rows fallback)
  "Return the buffer end covered by ROWS, or FALLBACK when ROWS is nil."
  (if rows
      (nth 1 (car (last rows)))
    fallback))

(defun treemacs-magit--markdown-paragraph-bounds (beg end pmin pmax)
  "Return conservative paragraph bounds (PSTART . PEND) covering [BEG, END]."
  (save-excursion
    (let ((pstart (progn
                    (goto-char (max pmin (min beg pmax)))
                    (beginning-of-line)
                    (while (and (> (point) pmin)
                                (not (save-excursion
                                       (forward-line -1)
                                       (looking-at-p "^[ \t]*$"))))
                      (forward-line -1))
                    (point)))
          (pend (progn
                  (goto-char (max pmin (min end pmax)))
                  (end-of-line)
                  (while (and (< (point) pmax)
                              (not (save-excursion
                                     (forward-line 1)
                                     (looking-at-p "^[ \t]*$"))))
                    (forward-line 1)
                    (end-of-line))
                  (min pmax (1+ (point))))))
      (cons pstart pend))))

(defun treemacs-magit--markdown-compute-rows
    (window start height avail-width prev-rows reuse-mode &optional dirty-info)
  "Compute visual rows for WINDOW from START up to HEIGHT screen rows.
PREV-ROWS is the previously cached row list, if reusable.
REUSE-MODE is `scroll', `edit', or nil (full walk).
DIRTY-INFO for `edit' is (PARA-START PARA-END DELTA)."
  (let* ((pmin (point-min))
         (pmax (point-max))
         (vscroll (window-vscroll window)))
    (cond
     ;; Scroll reuse: splice unchanged overlap rows when fully fontified.
     ((and (eq reuse-mode 'scroll) prev-rows (zerop vscroll))
      (let* ((old-start (nth 0 (car prev-rows)))
             (old-end (min pmax (treemacs-magit--markdown-rows-end prev-rows old-start))))
        (cond
         ;; Scroll down within previous viewport.
         ((and (> start old-start) (< start old-end))
          (let ((tail prev-rows))
            (while (and tail (< (nth 0 (car tail)) start))
              (setq tail (cdr tail)))
            (if (and tail
                     (= (nth 0 (car tail)) start)
                     (treemacs-magit--markdown-fontified-p start old-end))
                (let* ((taken-pair (treemacs-magit--markdown-take-rows tail height))
                       (kept (car taken-pair))
                       (used (cdr taken-pair))
                       (tail-end (treemacs-magit--markdown-rows-end kept start)))
                  (if (and (< used height) (<= tail-end pmax))
                      (let ((extra (treemacs-magit--markdown-walk-rows
                                    window tail-end (- height used)
                                    pmin pmax avail-width 0)))
                        (nconc kept (car extra)))
                    kept))
              (car (treemacs-magit--markdown-walk-rows
                    window start height pmin pmax avail-width vscroll)))))
         ;; Scroll up above previous viewport.
         ((and (< start old-start)
               (treemacs-magit--markdown-fontified-p old-start old-end))
          (let* ((walk (treemacs-magit--markdown-walk-rows
                        window start height pmin pmax avail-width 0 old-start))
                 (head (car walk))
                 (used (cdr walk))
                 (head-end (treemacs-magit--markdown-rows-end head start)))
            (cond
             ((and (= head-end old-start) (< used height))
              (let* ((taken-pair (treemacs-magit--markdown-take-rows
                                  prev-rows (- height used)))
                     (tail (car taken-pair))
                     (tail-used (cdr taken-pair))
                     (combined (nconc head tail))
                     (total-used (+ used tail-used))
                     (end-pos (treemacs-magit--markdown-rows-end combined start)))
                (if (and (< total-used height) (<= end-pos pmax))
                    (nconc combined
                           (car (treemacs-magit--markdown-walk-rows
                                 window end-pos (- height total-used)
                                 pmin pmax avail-width 0)))
                  combined)))
             ((and (< used height) (<= head-end pmax))
              (nconc head
                     (car (treemacs-magit--markdown-walk-rows
                           window head-end (- height used)
                           pmin pmax avail-width 0))))
             (t head))))
         (t
          (car (treemacs-magit--markdown-walk-rows
                window start height pmin pmax avail-width vscroll))))))

     ;; Local edit reuse: keep fontified rows strictly before and after the edited paragraph.
     ((and (eq reuse-mode 'edit) prev-rows dirty-info (zerop vscroll))
      (let* ((para-start (nth 0 dirty-info))
             (para-end (nth 1 dirty-info))
             (delta (nth 2 dirty-info))
             (old-para-end (- para-end delta))
             (prefix nil)
             (prefix-used 0)
             (suffix nil)
             (scan prev-rows))
        (while (and scan (< (nth 1 (car scan)) para-start))
          (push (car scan) prefix)
          (setq prefix-used (+ prefix-used (nth 2 (car scan))))
          (setq scan (cdr scan)))
        (setq prefix (nreverse prefix))
        (while (and scan (<= (nth 0 (car scan)) old-para-end))
          (setq scan (cdr scan)))
        (when scan
          (setq suffix
                (mapcar (lambda (row)
                          (list (+ (nth 0 row) delta)
                                (min (1+ pmax) (+ (nth 1 row) delta))
                                (nth 2 row)))
                        scan)))
        (let* ((prefix-end (treemacs-magit--markdown-rows-end prefix start))
               (suffix-start (and suffix (nth 0 (car suffix))))
               (suffix-end (and suffix (min pmax (treemacs-magit--markdown-rows-end suffix suffix-start)))))
          ;; Verify prefix and suffix are still fontified and align with `start'.
          (when (and prefix (or (/= (nth 0 (car prefix)) start)
                                (not (treemacs-magit--markdown-fontified-p start (min pmax prefix-end)))))
            (setq prefix nil prefix-used 0 prefix-end start))
          (when (and suffix (or (< suffix-start prefix-end)
                                (> suffix-start pmax)
                                (not (treemacs-magit--markdown-fontified-p suffix-start suffix-end))))
            (setq suffix nil suffix-start nil))
          (let* ((mid-walk (treemacs-magit--markdown-walk-rows
                            window prefix-end (- height prefix-used)
                            pmin pmax avail-width 0 suffix-start))
                 (mid (car mid-walk))
                 (mid-used (cdr mid-walk))
                 (mid-end (treemacs-magit--markdown-rows-end mid prefix-end))
                 (combined (nconc prefix mid))
                 (total-used (+ prefix-used mid-used)))
            (cond
             ((and suffix (= mid-end suffix-start) (< total-used height))
              (let* ((taken-pair (treemacs-magit--markdown-take-rows
                                  suffix (- height total-used)))
                     (tail (car taken-pair))
                     (tail-used (cdr taken-pair))
                     (all (nconc combined tail))
                     (all-used (+ total-used tail-used))
                     (all-end (treemacs-magit--markdown-rows-end all start)))
                (if (and (< all-used height) (<= all-end pmax))
                    (nconc all
                           (car (treemacs-magit--markdown-walk-rows
                                 window all-end (- height all-used)
                                 pmin pmax avail-width 0)))
                  all)))
             ((and (< total-used height) (<= mid-end pmax))
              (nconc combined
                     (car (treemacs-magit--markdown-walk-rows
                           window mid-end (- height total-used)
                           pmin pmax avail-width 0))))
             (t combined))))))

     ;; Full walk.
     (t
      (car (treemacs-magit--markdown-walk-rows
            window start height pmin pmax avail-width vscroll))))))

(defun treemacs-magit--markdown-has-anchors-in-p (start end)
  "Return non-nil when any added-line anchor exists in [START, END]."
  (cl-some (lambda (overlay) (overlay-get overlay 'treemacs-magit--added-line))
           (overlays-in start end)))

(defun treemacs-magit--markdown-anchors-for-rows (start rows)
  "Return sorted added-line anchor positions for visible ROWS from START."
  (when rows
    (let* ((pmax (point-max))
           (end (min pmax (treemacs-magit--markdown-rows-end rows start)))
           (anchors (cl-loop for overlay in (overlays-in start end)
                             when (overlay-get overlay 'treemacs-magit--added-line)
                             collect overlay)))
      (when anchors
        (let ((sorted (cl-sort anchors #'< :key #'overlay-start))
              (positions nil))
          (while (and sorted rows)
            (let* ((row (car rows))
                   (rstart (nth 0 row))
                   (rend (nth 1 row))
                   (include-end
                    (and (< rend pmax)
                         word-wrap
                         (treemacs-magit--markdown-soft-break-before-p rend)))
                   (emitted nil))
              (while (and sorted
                          (< (min (+ (overlay-start (car sorted))
                                     (overlay-get (car sorted)
                                                  'treemacs-magit--added-line))
                                  pmax)
                             rstart))
                (setq sorted (cdr sorted)))
              (while (and sorted
                          (let* ((ov (car sorted))
                                 (pos (overlay-start ov))
                                 (off (overlay-get ov 'treemacs-magit--added-line))
                                 (measure (min (+ pos off) pmax)))
                            (and (>= measure rstart)
                                 (or (< measure rend)
                                     (and include-end
                                          (= pos rend)
                                          (zerop off))))))
                (unless emitted
                  (push (overlay-start (car sorted)) positions)
                  (setq emitted t))
                (setq sorted (cdr sorted)))
              (setq rows (cdr rows))))
          (nreverse positions))))))

(defun treemacs-magit--markdown-mark-positions-batch (window &optional start-pos)
  "Batch-mode fallback when `vertical-motion' ignores `display' overlays."
  (let* ((pmin (point-min))
         (pmax (point-max))
         (start (max pmin (min pmax (or start-pos (window-start window)))))
         (end (max start (min pmax (or (window-end window t) start))))
         (anchors (cl-loop for overlay in (overlays-in start end)
                           when (overlay-get overlay 'treemacs-magit--added-line)
                           collect overlay))
         positions previous-row)
    (dolist (anchor (cl-sort anchors #'< :key #'overlay-start))
      (let* ((pos (overlay-start anchor))
             (offset (overlay-get anchor 'treemacs-magit--added-line))
             (row (cadr (pos-visible-in-window-p (min (+ pos offset) pmax) window t))))
        (when (and row (not (equal row previous-row)))
          (push pos positions)
          (setq previous-row row))))
    (nreverse positions)))

(defun treemacs-magit--markdown-mark-positions (window &optional start-pos)
  "Return sorted added-line positions, one per marked row visible in WINDOW.
When START-POS is non-nil, traverse from START-POS instead of `window-start'."
  (if noninteractive
      (treemacs-magit--markdown-mark-positions-batch window start-pos)
    (let* ((pmin (point-min))
           (pmax (point-max))
           (start (max pmin (min pmax (or start-pos (window-start window)))))
           (height (window-text-height window)))
      (when (> height 0)
        (let* ((avail-width
                (max 1 (- (window-body-width window)
                          (if (bound-and-true-p display-line-numbers)
                              (ceiling (line-number-display-width))
                            0))))
               (rows (treemacs-magit--markdown-compute-rows
                      window start height avail-width nil nil)))
          (treemacs-magit--markdown-anchors-for-rows start rows))))))

(defun treemacs-magit--markdown-thread-signature ()
  "Return a lightweight signature of open diff-review comment threads."
  (let ((sig nil))
    (dolist (ov (and (fboundp 'diff-review--thread-overlays)
                     (diff-review--thread-overlays)))
      (when (overlay-get ov 'diff-review-open)
        (push (overlay-start ov) sig)))
    sig))

(defun treemacs-magit--markdown-soft-breaks-signature ()
  "Return a lightweight signature of Markdown Modern's unfolded soft-breaks."
  (when-let* ((breaks (bound-and-true-p markdown-modern-render--active-soft-breaks)))
    (let (min-pos max-pos (count 0))
      (dolist (ov breaks)
        (when (overlay-buffer ov)
          (let ((s (overlay-start ov))
                (e (overlay-end ov)))
            (setq min-pos (if min-pos (min min-pos s) s)
                  max-pos (if max-pos (max max-pos e) e)
                  count (1+ count)))))
      (when (> count 0)
        (list count min-pos max-pos)))))

(defun treemacs-magit--markdown-static-key (window)
  "Return the layout identity key for WINDOW excluding `window-start' and tick."
  (list (window-text-height window)
        (window-body-width window)
        (if (bound-and-true-p display-line-numbers)
            (line-number-display-width)
          0)
        (point-min)
        (point-max)
        truncate-lines
        truncate-partial-width-windows
        word-wrap
        (window-hscroll window)
        (window-vscroll window)
        treemacs-magit--markdown-decorate-gen
        (when-let* ((rev (bound-and-true-p markdown-modern--revealed-region)))
          (cons (car rev) (cdr rev)))
        (treemacs-magit--markdown-soft-breaks-signature)
        (treemacs-magit--markdown-thread-signature)))

(defun treemacs-magit--markdown-register-buffer (buffer)
  "Track BUFFER so closed windows release its window-specific markers."
  (unless (memq buffer treemacs-magit--markdown-tracked-buffers)
    (push buffer treemacs-magit--markdown-tracked-buffers)
    (add-hook 'window-state-change-functions
              #'treemacs-magit--markdown-prune-tracked-buffers)))

(defun treemacs-magit--markdown-unregister-buffer (buffer)
  "Stop tracking BUFFER when it holds no window-specific markers."
  (setq treemacs-magit--markdown-tracked-buffers
        (delq buffer treemacs-magit--markdown-tracked-buffers))
  (unless treemacs-magit--markdown-tracked-buffers
    (remove-hook 'window-state-change-functions
                 #'treemacs-magit--markdown-prune-tracked-buffers)))

(defun treemacs-magit--markdown-prune-buffer-windows (&optional _arg)
  "Release marker overlays and state for windows no longer showing this buffer."
  (let ((buffer (current-buffer)))
    (dolist (entry (copy-sequence treemacs-magit--markdown-window-marks))
      (unless (and (window-live-p (car entry))
                   (eq (window-buffer (car entry)) buffer))
        (mapc #'delete-overlay (cdr entry))
        (setq treemacs-magit--markdown-window-marks
              (delq entry treemacs-magit--markdown-window-marks))))
    (dolist (entry (copy-sequence treemacs-magit--markdown-window-states))
      (unless (and (window-live-p (car entry))
                   (eq (window-buffer (car entry)) buffer))
        (setq treemacs-magit--markdown-window-states
              (delq entry treemacs-magit--markdown-window-states))))
    (unless (or treemacs-magit--markdown-window-marks
                treemacs-magit--markdown-window-states)
      (treemacs-magit--markdown-unregister-buffer buffer))))

(defun treemacs-magit--markdown-prune-tracked-buffers (&optional _arg)
  "Prune closed or switched windows across tracked Markdown review buffers."
  (dolist (buffer (copy-sequence treemacs-magit--markdown-tracked-buffers))
    (if (buffer-live-p buffer)
        (with-current-buffer buffer
          (treemacs-magit--markdown-prune-buffer-windows))
      (treemacs-magit--markdown-unregister-buffer buffer))))

(defun treemacs-magit--markdown-after-change (beg end old-len)
  "Record a local edit range for cached Markdown window layouts."
  (when treemacs-magit--markdown-window-states
    (let ((delta (- (- end beg) old-len)))
      (dolist (entry treemacs-magit--markdown-window-states)
        (let* ((state (cdr entry))
               (existing (plist-get state :dirty-edit)))
          (cond
           ((null (plist-get state :rows)) nil)
           ((eq existing 'full) nil)
           ((null existing)
            (plist-put state :dirty-edit (list beg end delta)))
           (t
            ;; Multiple edits before redisplay: fall back to a full row walk.
            (plist-put state :dirty-edit 'full))))))))

(defun treemacs-magit--markdown-sync-marks (window positions)
  "Synchronize WINDOW's added-line marker overlays to sorted POSITIONS.
Reuse overlays whose anchor position stays visible, move surplus overlays to
newly visible positions, and create or delete only the difference.  Return
non-nil when any overlay was moved, created, or deleted."
  (let* ((existing (alist-get window treemacs-magit--markdown-window-marks))
         (old (cl-sort (cl-loop for ov in existing
                                when (overlay-buffer ov)
                                collect ov)
                       #'< :key #'overlay-start))
         (kept nil)
         (surplus nil)
         (needed nil)
         (changed nil))
    (dolist (pos positions)
      (while (and old (< (overlay-start (car old)) pos))
        (push (car old) surplus)
        (setq old (cdr old)))
      (if (and old (= (overlay-start (car old)) pos))
          (progn
            (push (car old) kept)
            (setq old (cdr old)))
        (push pos needed)))
    (while old
      (push (car old) surplus)
      (setq old (cdr old)))
    (when needed
      (setq changed t)
      (dolist (pos (nreverse needed))
        (if surplus
            (let ((mark (pop surplus)))
              (move-overlay mark pos pos)
              (push mark kept))
          (let ((mark (make-overlay pos pos)))
            (overlay-put mark 'window window)
            ;; The source anchor already reserves this cell
            ;; alongside Treeview's comment marker.
            (overlay-put mark 'treemacs-magit--reserved-marker-width 0)
            (overlay-put mark 'before-string treemacs-magit--added-mark)
            (push mark kept)))))
    (when surplus
      (setq changed t)
      (mapc #'delete-overlay surplus))
    (setq kept (if changed
                   (cl-sort kept #'< :key #'overlay-start)
                 (nreverse kept)))
    (setf (alist-get window treemacs-magit--markdown-window-marks) kept)
    changed))

(defun treemacs-magit--markdown-marks (window &optional scroll-start)
  "Update added-line markers for WINDOW's current Markdown layout.
When SCROLL-START is non-nil, treat it as the invalidated window start."
  (when (and (window-live-p window)
             (eq (window-buffer window) (current-buffer)))
    (treemacs-magit--markdown-prune-buffer-windows)
    (let* ((pmin (point-min))
           (pmax (point-max))
           (start (max pmin (min pmax (or scroll-start (window-start window)))))
           (tick (buffer-chars-modified-tick))
           (static-key (treemacs-magit--markdown-static-key window))
           (state (alist-get window treemacs-magit--markdown-window-states))
           (same-static (and state (equal static-key (plist-get state :static-key))))
           (same-start (and state (eql start (plist-get state :start))))
           (same-tick (and state (eql tick (plist-get state :tick))))
           (same-all (and same-static same-start same-tick)))
      (cond
       ;; Layout already matches and Emacs reports up-to-date display rows.
       ((and same-all
             (not scroll-start)
             (not (plist-get state :dirty))
             (window-line-height 0 window))
        (when (plist-get state :self-updated)
          (plist-put state :self-updated nil))
        nil)
       ;; Immediate follow-up pre-redisplay caused by our own scroll update.
       ((and same-all
             (not scroll-start)
             (not (plist-get state :dirty))
             (plist-get state :self-updated))
        (plist-put state :self-updated nil)
        nil)
       (t
        (let* ((height (window-text-height window))
               (avail-width
                (max 1 (- (window-body-width window)
                          (if (bound-and-true-p display-line-numbers)
                              (ceiling (line-number-display-width))
                            0))))
               (prev-rows (and same-static (plist-get state :rows)))
               (dirty-edit (and state (plist-get state :dirty-edit)))
               (pending-jit (and state (plist-get state :pending-jit)))
               (reuse-mode nil)
               (dirty-info nil)
               (next-pending-jit nil)
               (new-rows nil)
               (positions nil))
          (if noninteractive
              (setq positions (treemacs-magit--markdown-mark-positions-batch
                               window start))
            ;; Choose safe incremental reuse when only scroll or a local edit occurred.
            (cond
             ;; Pure scroll (start changed, text and all layout inputs unchanged).
             ((and prev-rows same-tick (not same-start) (null dirty-edit))
              (setq reuse-mode 'scroll))
             ;; Local edit tracked by `after-change-functions' (same layout geometry).
             ((and state
                   same-start
                   (consp dirty-edit)
                   (plist-get state :rows)
                   (let* ((old-sk (plist-get state :static-key))
                          (delta (nth 2 dirty-edit)))
                     (and (eql (nth 0 static-key) (nth 0 old-sk)) ; height
                          (eql (nth 1 static-key) (nth 1 old-sk)) ; body-width
                          (eql (nth 2 static-key) (nth 2 old-sk)) ; dln-width
                          (eql (nth 3 static-key) (nth 3 old-sk)) ; pmin
                          (eql (nth 4 static-key) (+ (nth 4 old-sk) delta)) ; pmax
                          (eql (nth 5 static-key) (nth 5 old-sk)) ; truncate-lines
                          (equal (nth 6 static-key) (nth 6 old-sk)) ; truncate-partial
                          (eql (nth 7 static-key) (nth 7 old-sk)) ; word-wrap
                          (eql (nth 8 static-key) (nth 8 old-sk)) ; hscroll
                          (eql (nth 9 static-key) (nth 9 old-sk)) ; vscroll
                          (eql (nth 10 static-key) (nth 10 old-sk)) ; decorate-gen
                          (equal (nth 13 static-key) (nth 13 old-sk))))) ; threads
              (let* ((bounds (treemacs-magit--markdown-paragraph-bounds
                              (nth 0 dirty-edit) (nth 1 dirty-edit) pmin pmax))
                     (pstart (car bounds))
                     (pend (cdr bounds))
                     (delta (nth 2 dirty-edit))
                     (old-sk (plist-get state :static-key))
                     (old-rev (nth 11 old-sk))
                     (new-rev (nth 11 static-key))
                     (old-sb (nth 12 old-sk))
                     (new-sb (nth 12 static-key))
                     (old-pend (- pend delta))
                     (rev-local (or (equal old-rev new-rev)
                                    (and (or (null old-rev)
                                             (and (>= (car old-rev) pstart)
                                                  (<= (cdr old-rev) old-pend)))
                                         (or (null new-rev)
                                             (and (>= (car new-rev) pstart)
                                                  (<= (cdr new-rev) pend))))))
                     (sb-local (or (equal old-sb new-sb)
                                   (and (or (null old-sb)
                                            (and (>= (nth 1 old-sb) pstart)
                                                 (<= (nth 2 old-sb) old-pend)))
                                        (or (null new-sb)
                                            (and (>= (nth 1 new-sb) pstart)
                                                 (<= (nth 2 new-sb) pend)))))))
                (when (and rev-local sb-local)
                  (setq prev-rows (plist-get state :rows)
                        reuse-mode 'edit
                        dirty-info (list pstart pend delta))
                  (unless (treemacs-magit--markdown-fontified-p pstart pend)
                    (setq next-pending-jit bounds)))))
             ;; Second pass after jit-lock finished fontifying the just-edited paragraph.
             ((and prev-rows
                   same-start
                   same-tick
                   (null dirty-edit)
                   pending-jit)
              (setq reuse-mode 'edit
                    dirty-info (list (car pending-jit) (cdr pending-jit) 0))))
            (when (> height 0)
              ;; Fast path for empty viewports (no added-line anchors in view):
              ;; avoid per-row stepping when a single jump proves no anchors are visible.
              (let ((skip-walk
                     (and (null prev-rows)
                          (let ((max-end
                                 (save-excursion
                                   (goto-char start)
                                   (vertical-motion height window 0)
                                   (point))))
                            (not (treemacs-magit--markdown-has-anchors-in-p
                                  start (min pmax max-end)))))))
                (unless skip-walk
                  (setq new-rows (treemacs-magit--markdown-compute-rows
                                  window start height avail-width
                                  prev-rows reuse-mode dirty-info))
                  (setq positions (treemacs-magit--markdown-anchors-for-rows
                                   start new-rows))))))
          (let ((changed (treemacs-magit--markdown-sync-marks window positions)))
            (setf (alist-get window treemacs-magit--markdown-window-states)
                  (list :start start
                        :tick tick
                        :static-key static-key
                        :rows new-rows
                        :dirty nil
                        :dirty-edit nil
                        :pending-jit next-pending-jit
                        :self-updated (and scroll-start changed t)))
            (treemacs-magit--markdown-register-buffer (current-buffer))
            t)))))))

(defun treemacs-magit--markdown-on-scroll (window new-start)
  "Invalidate WINDOW on scroll and update once if NEW-START was not yet handled."
  (when (and (window-live-p window)
             (eq (window-buffer window) (current-buffer)))
    (let* ((effective-start (max (point-min) (min (point-max) new-start)))
           (state (alist-get window treemacs-magit--markdown-window-states)))
      (unless (and state
                   (not (plist-get state :dirty))
                   (eql (plist-get state :start) effective-start))
        (when state
          (plist-put state :dirty t))
        (treemacs-magit--markdown-marks window effective-start)))))

(defun treemacs-magit--clear-markdown-marks ()
  "Release window-specific markers when diff-review clears the source anchors."
  (when (or treemacs-magit--markdown-window-marks
            treemacs-magit--markdown-window-states
            (memq #'treemacs-magit--markdown-marks pre-redisplay-functions)
            (memq #'treemacs-magit--markdown-on-scroll window-scroll-functions)
            (memq (current-buffer) treemacs-magit--markdown-tracked-buffers))
    (dolist (entry treemacs-magit--markdown-window-marks)
      (mapc #'delete-overlay (cdr entry)))
    (kill-local-variable 'treemacs-magit--markdown-window-marks)
    (kill-local-variable 'treemacs-magit--markdown-window-states)
    (treemacs-magit--markdown-unregister-buffer (current-buffer))
    (remove-hook 'pre-redisplay-functions #'treemacs-magit--markdown-marks t)
    (remove-hook 'window-scroll-functions #'treemacs-magit--markdown-on-scroll t)
    (remove-hook 'after-change-functions #'treemacs-magit--markdown-after-change t)
    (remove-hook 'window-buffer-change-functions
                 #'treemacs-magit--markdown-prune-buffer-windows t)
    (remove-hook 'window-configuration-change-hook
                 #'treemacs-magit--markdown-prune-buffer-windows t)
    (remove-hook 'change-major-mode-hook #'treemacs-magit--clear-markdown-marks t)
    (remove-hook 'kill-buffer-hook #'treemacs-magit--clear-markdown-marks t)))

(advice-add 'diff-review--undecorate :before #'treemacs-magit--clear-markdown-marks)

(defun treemacs-magit--review-decorate (original &rest arguments)
  "Render tree-owned reviews with independent margin markers."
  (if (not (buffer-live-p (treemacs-magit--review-tree-buffer)))
      (apply original arguments)
    (when (buffer-live-p diff-review--review)
      (with-current-buffer diff-review--review
        (setq treemacs-magit--review-tree
              (or treemacs-magit--opening-review-tree treemacs-magit--review-tree))))
    (let ((diff-review-tint-added nil))
      (cl-letf (((symbol-function 'diff-review--fringe-mark)
                 (lambda (face)
                   ;; Keep added markers off the overlay spanning the hunk:
                   ;; margin before-strings there can repeat during redisplay.
                   (if (eq face 'diff-indicator-added)
                       ""
                     (propertize " " 'display
                                 `((margin left-margin)
                                   ,(propertize "−" 'face face)))))))
        (apply original arguments)))
    (save-excursion
      (save-restriction
        (widen)
        (dolist (hunk diff-review--hunks)
          (goto-char (diff-review--line-pos (plist-get hunk :line)))
          (dotimes (index (plist-get hunk :count))
            (let ((overlay (make-overlay (point) (point))))
              (if (derived-mode-p 'markdown-modern-mode)
                  (let ((before (get-char-property (point) 'before-string)))
                    (overlay-put overlay 'treemacs-magit--reserved-marker-width 1)
                    ;; A multiline before-string starts on the removed text's
                    ;; row.  Measure just inside the added line in that case.
                    (overlay-put overlay 'treemacs-magit--added-line
                                 (if (and (zerop index) (plist-get hunk :removed)
                                          (not (eolp)) before (string-search "\n" before))
                                     1 0)))
                (overlay-put overlay 'before-string treemacs-magit--added-mark))
              (push overlay diff-review--overlays))
            (forward-line 1)))))
    (when (derived-mode-p 'markdown-modern-mode)
      (setq treemacs-magit--markdown-decorate-gen
            (1+ treemacs-magit--markdown-decorate-gen))
      (add-hook 'pre-redisplay-functions #'treemacs-magit--markdown-marks nil t)
      (add-hook 'window-scroll-functions #'treemacs-magit--markdown-on-scroll nil t)
      (add-hook 'after-change-functions #'treemacs-magit--markdown-after-change nil t)
      (add-hook 'window-buffer-change-functions
                #'treemacs-magit--markdown-prune-buffer-windows nil t)
      (add-hook 'window-configuration-change-hook
                #'treemacs-magit--markdown-prune-buffer-windows nil t)
      (add-hook 'change-major-mode-hook #'treemacs-magit--clear-markdown-marks nil t)
      (add-hook 'kill-buffer-hook #'treemacs-magit--clear-markdown-marks nil t))
    (setq-local left-margin-width (max 1 (or left-margin-width 0)))
    (dolist (window (get-buffer-window-list (current-buffer) nil t))
      (set-window-margins window (max 1 (or (car (window-margins window)) 0))
                          (cdr (window-margins window))))))

(advice-add 'diff-review--decorate :around #'treemacs-magit--review-decorate)
(add-hook 'post-command-hook #'treemacs-magit--review-follow)

(defun treemacs-magit--diff-review-git (&rest args)
  "Return Git output for ARGS, preserving trailing newlines."
  (with-temp-buffer
    (let ((code (apply #'process-file "git" nil t nil args)))
      (unless (zerop code)
        (error "Git failed: %s" (buffer-string)))
      (buffer-string))))

(defun treemacs-magit--review-tip-matches-file-p (root tip rel path &optional buffer)
  "Return non-nil when PATH and optional BUFFER match TIP:REL in ROOT.
Check the whole buffer, including narrowed-away text, without visiting,
reverting, or modifying buffers."
  (when (and (stringp root) (stringp tip) (stringp rel) (stringp path)
             (file-regular-p path) (not (file-symlink-p path)))
    (let* ((default-directory root)
           (contents (treemacs-magit--diff-review-git
                      "show" (concat tip ":" rel))))
      (and contents
           (equal contents (with-temp-buffer
                             (insert-file-contents path)
                             (buffer-string)))
           (or (null buffer)
               (with-current-buffer buffer
                 (save-restriction
                   (widen)
                   (equal contents (buffer-substring-no-properties
                                    (point-min) (point-max))))))))))

(defun treemacs-magit--review-worktree-matches-file-p (root rel path hash buffer)
  "Return non-nil when PATH and BUFFER match scanned worktree blob HASH in ROOT."
  (when (and (stringp root) (stringp rel) (stringp path) (stringp hash)
             (file-regular-p path) (not (file-symlink-p path))
             (not (buffer-modified-p buffer))
             (verify-visited-file-modtime buffer))
    (let ((disk-text (with-temp-buffer
                       (insert-file-contents path)
                       (buffer-string)))
          (buf-text (with-current-buffer buffer
                      (save-restriction
                        (widen)
                        (buffer-substring-no-properties
                         (point-min) (point-max))))))
      (when (equal disk-text buf-text)
        (let ((default-directory root))
          (equal hash
                 (string-trim
                  (treemacs-magit--diff-review-git "hash-object" "--" rel))))))))

(defun treemacs-magit--review-head-buffer (original file)
  "Prefer FILE on disk when it exactly matches the reviewed version.
Transfer an existing file buffer from an older review rather than forcing a
snapshot merely because that review is still open.  ORIGINAL handles files
whose disk or unsaved contents differ, and reviews outside this adapter."
  (if (not (buffer-live-p (or treemacs-magit--opening-review-tree
                             treemacs-magit--review-tree)))
      (funcall original file)
    (let* ((rel (plist-get file :path))
           (path (expand-file-name rel diff-review--root))
           (existing (find-buffer-visiting path)))
      (if (not (treemacs-magit--review-tip-matches-file-p
                diff-review--root diff-review--tip rel path existing))
          (funcall original file)
        (let ((review (current-buffer))
              (buffer (diff-review--visit path)))
          (with-current-buffer buffer
            (when (and diff-review-file-mode
                       (not (eq diff-review--review review)))
              (diff-review-file-mode -1)))
          buffer)))))

(advice-add 'diff-review--head-buffer :around #'treemacs-magit--review-head-buffer)

(defun treemacs-magit--review-visible-session (window)
  "Return (TREE . REVIEW) for the active Treeview review visible in WINDOW's frame."
  (when (window-live-p window)
    (let ((frame (window-frame window))
          candidate)
      (dolist (win (window-list frame 'no-minibuffer))
        (unless candidate
          (let* ((tree (window-buffer win))
                 (review (and (buffer-live-p tree)
                              (buffer-local-value 'treemacs-magit--review-session tree))))
            (when review
              (if (and (buffer-live-p review)
                       (provided-mode-derived-p
                        (buffer-local-value 'major-mode review) 'diff-review-mode)
                       (eq (buffer-local-value 'treemacs-magit--review-tree review) tree))
                  (when (and (buffer-local-value 'treemacs-magit--rendered-root tree)
                             (stringp (buffer-local-value 'diff-review--root review))
                             (buffer-local-value 'diff-review--files review))
                    (setq candidate (cons tree review)))
                (with-current-buffer tree
                  (setq treemacs-magit--review-session nil))
                (treemacs-magit--review-reset-visit-state tree))))))
      candidate)))

(defun treemacs-magit--review-visit-key (window buffer session)
  "Return an identity key for visiting BUFFER in WINDOW under SESSION."
  (let ((tree (car session))
        (review (cdr session)))
    (list window
          buffer
          tree
          review
          (buffer-local-value 'treemacs-magit--rendered-root tree)
          (buffer-local-value 'diff-review--files review))))

(defun treemacs-magit--review-visit-key-equal-p (left right)
  "Return non-nil when visit keys LEFT and RIGHT have identical components."
  (and left right
       (eq (nth 0 left) (nth 0 right))
       (eq (nth 1 left) (nth 1 right))
       (eq (nth 2 left) (nth 2 right))
       (eq (nth 3 left) (nth 3 right))
       (eq (nth 4 left) (nth 4 right))
       (eq (nth 5 left) (nth 5 right))))

(defun treemacs-magit--review-tree-extension-path (tree rel)
  "Return the Treemacs extension path for file leaf REL in TREE, or nil."
  (with-current-buffer tree
    (when treemacs-magit--rendered-root
      (seq-find (lambda (path) (equal (car (last path)) rel))
                (treemacs-magit--review-tree-file-paths
                 treemacs-magit--rendered-root '(treemacs-magit))))))

(defun treemacs-magit--review-worktree-toplevel (directory)
  "Return canonical Git worktree toplevel for DIRECTORY, or nil."
  (let ((default-directory directory))
    (let ((top (string-trim
                (treemacs-magit--diff-review-git "rev-parse" "--show-toplevel"))))
      (unless (string-empty-p top)
        (file-name-as-directory (file-truename top))))))

(defun treemacs-magit--review-eligible-visit (window buffer session)
  "Return attachment target plist for BUFFER in WINDOW under SESSION, or nil.
Performs no buffer, mode, index, or display mutations."
  (ignore window)
  (let* ((tree (car session))
         (review (cdr session))
         (file-name (and (buffer-live-p buffer)
                         (not (buffer-base-buffer buffer))
                         (not (minibufferp buffer))
                         (not (eq buffer tree))
                         (not (eq buffer review))
                         (buffer-file-name buffer))))
    (when (and (stringp file-name)
               (not (string-empty-p file-name))
               (not (file-remote-p file-name))
               (not (buffer-local-value 'diff-review-buffer-mode buffer)))
      (let* ((in-review (buffer-local-value 'diff-review-file-mode buffer))
             (owner (and in-review (buffer-local-value 'diff-review--review buffer)))
             (review-root (buffer-local-value 'diff-review--root review)))
        (when (and (not (and in-review (buffer-live-p owner) (not (eq owner review))))
                   (stringp review-root)
                   (not (file-remote-p review-root))
                   (not (file-symlink-p file-name))
                   (file-regular-p file-name))
          (let* ((canonical-root (file-name-as-directory (file-truename review-root)))
                 (canonical-file (file-truename file-name)))
            (when (and (string-prefix-p canonical-root canonical-file)
                       (not (equal canonical-file canonical-root)))
              (let* ((provisional-rel (file-relative-name canonical-file canonical-root))
                     (ext-path (treemacs-magit--review-tree-extension-path
                                tree provisional-rel))
                     (review-entry
                      (and ext-path
                           (with-current-buffer review
                             (when-let* ((index (diff-review--file-index provisional-rel))
                                         (entry (diff-review--file index)))
                               (unless (member (plist-get entry :status) '("D" " "))
                                 (cons index entry)))))))
                (when review-entry
                  (let ((index (car review-entry)))
                    (if (and in-review
                             (eq owner review)
                             (equal (buffer-local-value 'diff-review--file-path buffer)
                                    provisional-rel))
                        (list :tree tree
                              :review review
                              :path provisional-rel
                              :index index
                              :extension-path ext-path
                              :already-owned t)
                      (let ((duplicate
                             (with-current-buffer review
                               (seq-some
                                (lambda (other)
                                  (and (not (eq other buffer))
                                       (equal (buffer-local-value 'diff-review--file-path other)
                                              provisional-rel)))
                                (diff-review--file-buffers)))))
                        (unless duplicate
                          (let ((toplevel (treemacs-magit--review-worktree-toplevel
                                           (file-name-directory canonical-file))))
                            (when (and toplevel (equal toplevel canonical-root))
                              (let* ((rel (file-relative-name canonical-file toplevel))
                                     (verified-ext-path
                                      (if (equal rel provisional-rel)
                                          ext-path
                                        (treemacs-magit--review-tree-extension-path tree rel)))
                                     (verified-entry
                                      (if (equal rel provisional-rel)
                                          review-entry
                                        (and verified-ext-path
                                             (with-current-buffer review
                                               (when-let* ((idx (diff-review--file-index rel))
                                                           (ent (diff-review--file idx)))
                                                 (unless (member (plist-get ent :status) '("D" " "))
                                                   (cons idx ent))))))))
                                (when verified-entry
                                  (let ((matches
                                         (with-current-buffer review
                                           (let ((comparison (gethash "comparison" diff-review--data))
                                                 (tip diff-review--tip))
                                             (cond
                                              ((or (member comparison '("staged" "range")) tip)
                                               (and tip
                                                    (not (buffer-modified-p buffer))
                                                    (verify-visited-file-modtime buffer)
                                                    (treemacs-magit--review-tip-matches-file-p
                                                     diff-review--root tip rel canonical-file buffer)))
                                              ((member comparison '("worktree" "unstaged" nil))
                                               (treemacs-magit--review-worktree-matches-file-p
                                                diff-review--root rel canonical-file
                                                (plist-get (cdr verified-entry) :hash) buffer))
                                              (t nil))))))
                                    (when matches
                                      (list :tree tree
                                            :review review
                                            :path rel
                                            :index (car verified-entry)
                                            :extension-path verified-ext-path
                                            :already-owned nil))))))))))))))))))))

(defun treemacs-magit--review-rollback-attach
    (buffer review already-owned prev-index prev-review prev-file-path
            prev-margin-local prev-margin-width win-states)
  "Undo partial attachment of BUFFER to REVIEW and restore prior state."
  (when (and (not already-owned) (buffer-live-p buffer))
    (with-current-buffer buffer
      (condition-case nil
          (if diff-review-file-mode
              (diff-review-file-mode -1)
            (diff-review--undecorate)
            (when diff-review--saved
              (pcase-dolist (`(,var ,local . ,value) diff-review--saved)
                (if local (set var value) (kill-local-variable var)))
              (kill-local-variable 'diff-review--saved))
            (treemacs-magit--review-line-numbers))
        (error nil))
      (setq diff-review--review prev-review
            diff-review--file-path prev-file-path
            diff-review--hunks nil
            diff-review--texts nil)
      (if prev-margin-local
          (setq-local left-margin-width prev-margin-width)
        (kill-local-variable 'left-margin-width)))
    (pcase-dolist (`(,win ,_pt ,_start ,margins) win-states)
      (when (and (window-live-p win) (eq (window-buffer win) buffer))
        (set-window-margins win (car margins) (cdr margins)))))
  (when (buffer-live-p review)
    (with-current-buffer review
      (setq diff-review--index prev-index)
      (condition-case nil
          (diff-review--render-all)
        (error nil)))))

(defun treemacs-magit--review-attach-buffer (window buffer target)
  "Attach BUFFER in WINDOW to TARGET's active Treeview diff-review session.
TARGET is a plist returned by `treemacs-magit--review-eligible-visit'.
Isolate private diff-review entry calls, preserve point, mark, narrowing,
window positions, and keyboard focus, and roll back cleanly on error or quit."
  (let* ((tree (plist-get target :tree))
         (review (plist-get target :review))
         (rel (plist-get target :path))
         (index (plist-get target :index))
         (ext-path (plist-get target :extension-path))
         (already-owned (plist-get target :already-owned))
         (orig-window (selected-window))
         (win-states (mapcar (lambda (win)
                               (list win
                                     (window-point win)
                                     (window-start win)
                                     (window-margins win)))
                             (get-buffer-window-list buffer nil t)))
         (orig-point (with-current-buffer buffer (point)))
         (orig-mark (with-current-buffer buffer (mark t)))
         (orig-mark-active (with-current-buffer buffer mark-active))
         (prev-index (buffer-local-value 'diff-review--index review))
         (prev-review (buffer-local-value 'diff-review--review buffer))
         (prev-file-path (buffer-local-value 'diff-review--file-path buffer))
         (prev-margin-local (with-current-buffer buffer
                              (local-variable-p 'left-margin-width)))
         (prev-margin-width (buffer-local-value 'left-margin-width buffer))
         (index-changed (not (eql prev-index index)))
         (completed nil))
    (unwind-protect
        (condition-case err
            (progn
              (with-current-buffer review
                (setq diff-review--index index))
              (unless already-owned
                (with-current-buffer buffer
                  (save-excursion
                    (save-restriction
                      (widen)
                      (with-current-buffer review
                        (diff-review--enter buffer rel))))))
              (when (or index-changed (not already-owned))
                (with-current-buffer review
                  (diff-review--render-all)))
              (treemacs-magit--review-select-tree-node
               tree ext-path (window-frame window))
              (treemacs-magit--review-record-followed
               tree window buffer rel (window-frame window))
              (setq completed t))
          (error
           (let ((inhibit-quit t))
             (treemacs-magit--review-rollback-attach
              buffer review already-owned prev-index prev-review prev-file-path
              prev-margin-local prev-margin-width win-states))
           (setq completed 'rolled-back)
           (message "Treemacs Magit diff-review attach failed: %s"
                    (error-message-string err))
           nil))
      (unless completed
        (let ((inhibit-quit t))
          (treemacs-magit--review-rollback-attach
           buffer review already-owned prev-index prev-review prev-file-path
           prev-margin-local prev-margin-width win-states)))
      (when (buffer-live-p buffer)
        (with-current-buffer buffer
          (when (and (<= (point-min) orig-point) (<= orig-point (point-max)))
            (goto-char orig-point))
          (when orig-mark
            (set-marker (mark-marker) orig-mark buffer))
          (setq mark-active orig-mark-active)))
      (pcase-dolist (`(,win ,pt ,start ,_margins) win-states)
        (when (and (window-live-p win) (eq (window-buffer win) buffer))
          (set-window-start win start t)
          (set-window-point win pt)))
      (when (and (window-live-p orig-window)
                 (not (eq (selected-window) orig-window)))
        (select-window orig-window t)))))

(defun treemacs-magit--review-maybe-attach (window buffer &optional source)
  "Attach BUFFER in WINDOW to an active Treeview diff-review when eligible.
SOURCE is `xref' when invoked from `xref-after-jump-hook' or `post-command'
from `post-command-hook'."
  (unless treemacs-magit--review-attaching
    (when (and treemacs-magit-diff-review-auto-attach
               (eq treemacs-magit-file-display 'diff-review)
               (window-live-p window)
               (buffer-live-p buffer)
               (not (minibufferp buffer))
               (not (minibuffer-window-active-p window)))
      (let ((treemacs-magit--review-attaching t))
        (condition-case err
            (progn
              (when treemacs-magit--review-file-only-visit
                (let ((fw (nth 0 treemacs-magit--review-file-only-visit))
                      (fb (nth 1 treemacs-magit--review-file-only-visit)))
                  (unless (and (window-live-p fw) (eq (window-buffer fw) fb))
                    (setq treemacs-magit--review-file-only-visit nil))))
              (let ((session (treemacs-magit--review-visible-session window)))
                (if (not session)
                    (setq treemacs-magit--review-last-visit nil)
                  (let* ((key (treemacs-magit--review-visit-key window buffer session))
                         (last treemacs-magit--review-last-visit)
                         (same-visit (treemacs-magit--review-visit-key-equal-p key last))
                         (last-status (and same-visit (nth 6 last)))
                         (review (cdr session))
                         (still-attached
                          (and (eq last-status 'attached)
                               (buffer-local-value 'diff-review-file-mode buffer)
                               (eq (buffer-local-value 'diff-review--review buffer) review))))
                    (cond
                     ((and same-visit (not (eq source 'xref)))
                      nil)
                     ((and same-visit
                           (eq source 'xref)
                           (or still-attached (eq last-status 'xref-skipped)))
                      nil)
                     ((and (not (eq source 'xref))
                           (treemacs-magit--review-visit-key-equal-p
                            key treemacs-magit--review-file-only-visit))
                      (setq treemacs-magit--review-file-only-visit nil
                            treemacs-magit--review-last-visit
                            (append key (list 'file-only)))
                      nil)
                     (t
                      (when (and (eq source 'xref)
                                 (treemacs-magit--review-visit-key-equal-p
                                  key treemacs-magit--review-file-only-visit))
                        (setq treemacs-magit--review-file-only-visit nil))
                      (setq treemacs-magit--review-last-visit
                            (append key (list (if (eq source 'xref)
                                                  'xref-skipped
                                                'post-skipped))))
                      (when-let* ((target (treemacs-magit--review-eligible-visit
                                           window buffer session)))
                        (when (treemacs-magit--review-attach-buffer
                               window buffer target)
                          (setq treemacs-magit--review-last-visit
                                (append key (list 'attached)))))))))))
          (error
           (message "Treemacs Magit diff-review attach failed: %s"
                    (error-message-string err))
           nil))))))

(defun treemacs-magit--review-post-command ()
  "Attach the selected window's buffer to an active Treeview diff-review."
  (let* ((window (selected-window))
         (buffer (and (window-live-p window) (window-buffer window))))
    (when buffer
      (treemacs-magit--review-maybe-attach window buffer 'post-command))))

(defun treemacs-magit--review-after-xref ()
  "Attach the xref jump destination to an active Treeview diff-review."
  (let ((window (selected-window))
        (buffer (current-buffer)))
    (when (and (window-live-p window)
               (eq (window-buffer window) buffer))
      (treemacs-magit--review-maybe-attach window buffer 'xref))))

(defun treemacs-magit--review-after-find-file (&rest _)
  "Invalidate cached visit state after an explicit `find-file' visit."
  (unless treemacs-magit--review-attaching
    (setq treemacs-magit--review-last-visit nil
          treemacs-magit--review-file-only-visit nil)))

(add-hook 'post-command-hook #'treemacs-magit--review-post-command)
(add-hook 'xref-after-jump-hook #'treemacs-magit--review-after-xref)
(dolist (fn '(find-file find-file-other-window find-file-other-frame))
  (advice-add fn :after #'treemacs-magit--review-after-find-file))

(defun treemacs-magit--review-visit-file-node (original data root file status)
  "Record explicit file-node visits so auto-attach preserves them."
  (let* ((tree (current-buffer))
         (has-session (and (buffer-live-p tree)
                           (buffer-live-p
                            (buffer-local-value 'treemacs-magit--review-session tree))))
         (target (and has-session (treemacs-magit--file-target-window)))
         (treemacs-magit--review-attaching t)
         (result (funcall original data root file status)))
    (when (and has-session (window-live-p target))
      (let ((buffer (window-buffer target)))
        (when (and (buffer-live-p buffer)
                   (not (and (buffer-local-value 'diff-review-file-mode buffer)
                             (eq (buffer-local-value 'diff-review--review buffer)
                                 (buffer-local-value 'treemacs-magit--review-session tree)))))
          (when-let* ((session (treemacs-magit--review-visible-session target)))
            (setq treemacs-magit--review-file-only-visit
                  (treemacs-magit--review-visit-key target buffer session))))))
    result))

(advice-add 'treemacs-magit--visit-file-node :around
            #'treemacs-magit--review-visit-file-node)

;;;###autoload
(defun treemacs-magit-diff-review (data root file status)
  "Open DATA from ROOT at FILE with STATUS in a native review session."
  (unless (fboundp 'diff-review-open-file)
    (user-error "Install diff-review with the diff-review-open-file API"))
  (let* ((default-directory (treemacs-magit-node-repository data))
         (head (and (eq status 'committed) (treemacs-magit-node-revision root)))
         (range (and head (treemacs-magit-node-range root)))
         (base (if head
                   (if range
                       (if (string-match "\\`\\(.*?\\)\\(\\.\\.\\.?\\)\\(.*\\)\\'" range)
                           (let ((left (match-string 1 range))
                                 (dots (match-string 2 range)))
                             (if (equal dots "...")
                                 (magit-git-string "merge-base" left head)
                               left))
                         (user-error "Unsupported revision range: %s" range))
                     (magit-rev-verify (concat head "^")))
                 (and (magit-rev-verify "HEAD") "HEAD")))
         (comparison (pcase status
                       ('committed "range")
                       ('staged "staged")
                       ((or 'unstaged
                            (and 'untracked (guard (treemacs-magit--unstaged-only-p))))
                        "unstaged")
                       (_ "worktree")))
         (branch (or (magit-get-current-branch) (magit-rev-verify "HEAD") "unborn")))
    (unless base
      (setq base (string-trim
                  (with-temp-buffer
                    (unless (zerop (call-process-region (point-min) (point-max) "git" nil t nil
                                                       "hash-object" "-w" "-t" "tree" "--stdin"))
                      (error "Cannot create empty tree"))
                    (buffer-string)))))
    (let* ((tree (current-buffer))
           (identity (secure-hash 'sha256 (prin1-to-string
                                         (list default-directory branch comparison base head))))
           (review-file (expand-file-name
                         (concat "treeview-reviews/" identity ".json")
                         (expand-file-name (magit-git-string "rev-parse" "--git-common-dir")
                                           default-directory))))
      (treemacs-magit--review-close review-file)
      (let* ((treemacs-magit--opening-review-tree tree)
             (treemacs-magit--review-attaching t)
             (buffer (treemacs-magit--run-in-target
                      #'diff-review-open-file review-file file default-directory base head comparison))
             (review (and (buffer-live-p buffer)
                          (buffer-local-value 'diff-review--review buffer))))
        (when (and (buffer-live-p tree)
                   (buffer-live-p review)
                   (eq (buffer-local-value 'treemacs-magit--review-tree review) tree))
          (with-current-buffer tree
            (setq treemacs-magit--review-session review))
          (treemacs-magit--review-enable-repeat review)
          (treemacs-magit--review-reset-visit-state tree))
        buffer))))

(defvar magit-difftastic-mode)
(defvar magit-difftastic-diff-buffers)
(defvar magit-difftastic-default-rendering)
(declare-function magit-difftastic-mode "magit-difftastic" (&optional arg))

(defun treemacs-magit--difftastic-file-setup ()
  "Select Difftastic rendering for this file's Magit diff buffer."
  (setq-local magit-difftastic-diff-buffers t
              magit-difftastic-default-rendering 'difftastic))

;;;###autoload
(defun treemacs-magit-difftastic-file ()
  "Show the current file's diff in a read-only Magit Difftastic buffer.
In a diff-review file buffer, use that review's exact base and head, even
for a branch, PR or historical snapshot.  Staged and unstaged reviews
use the current index comparison.  Otherwise
compare the file on disk against HEAD.  Unsaved edits are not saved.
The separate Magit buffer is locked to this comparison and file; `q'
returns using Magit's normal window handling.  Enable
`magit-difftastic-mode' if necessary."
  (interactive)
  (let* ((review (and (bound-and-true-p diff-review-file-mode)
                      (buffer-live-p diff-review--review) diff-review--review))
         (root (if review (buffer-local-value 'diff-review--root review)
                 (and buffer-file-name (magit-toplevel))))
         (file (if review diff-review--file-path
                 (and root (file-relative-name buffer-file-name root))))
         (comparison (and review
                          (gethash "comparison"
                                   (buffer-local-value 'diff-review--data review))))
         (range (cond
                 ((equal comparison "unstaged") nil)
                 ((equal comparison "staged")
                  (buffer-local-value 'diff-review--base review))
                 (review
                  (with-current-buffer review
                    (if diff-review--tip
                        (concat diff-review--base ".." diff-review--tip)
                      diff-review--base)))
                 (t "HEAD")))
         (typearg (and (equal comparison "staged") "--cached")))
    (unless (and root file)
      (user-error "Visit a Git file or a diff-review file first"))
    (unless (require 'magit-difftastic nil t)
      (user-error "Install magit-difftastic to use this command"))
    (unless (executable-find "difft")
      (user-error "Difftastic executable `difft' is not available"))
    (unless magit-difftastic-mode (magit-difftastic-mode 1))
    (let* ((default-directory root)
           (magit-diff-mode-hook (cons #'treemacs-magit--difftastic-file-setup
                                       magit-diff-mode-hook)))
      (let ((buffer (magit-diff-setup-buffer
                     range typearg nil (list file)
                     (cond (typearg 'staged)
                           ((null range) 'unstaged)
                           (t 'committed))
                     t)))
        (with-current-buffer buffer
          (dolist (section (oref magit-root-section children))
            (when (eq (oref section type) 'file)
              (magit-section-show section))))
        buffer))))

(provide 'treemacs-magit-diff-review)
;;; treemacs-magit-diff-review.el ends here
