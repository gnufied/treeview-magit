;;; treemacs-magit-markdown-tty-test.el --- Real-mode Markdown PTY tests -*- lexical-binding: t; no-byte-compile: t; -*-

;;; Commentary:
;; Run via `make test-markdown-tty' or `make bench-markdown-tty'.
;; Exercises real `markdown-modern-mode' rendering, installed redisplay/scroll
;; hooks, work counts, visual placement, and paired latency in a 140x40 PTY.

;;; Code:

(require 'cl-lib)
(require 'mwheel)
(require 'markdown-modern)
(require 'treemacs-magit-diff-review)
(require 'treemacs-magit-review)

(defun tm-md-tty--git (dir &rest args)
  "Run git ARGS in DIR."
  (let ((default-directory dir))
    (apply #'treemacs-magit--diff-review-git args)))

(defvar tm-md-tty--in-oracle nil)

(defun tm-md-tty--oracle-positions (window)
  "Coordinate-based oracle returning sorted added-line anchor positions in WINDOW."
  (let ((tm-md-tty--in-oracle t))
    (with-current-buffer (window-buffer window)
      (let* ((pmin (point-min))
             (pmax (point-max))
             (start (max pmin (window-start window)))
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
        (nreverse positions)))))

(defun tm-md-tty--actual-positions (window)
  "Return sorted marker overlay start positions currently installed for WINDOW."
  (with-current-buffer (window-buffer window)
    (sort (mapcar #'overlay-start
                  (alist-get window treemacs-magit--markdown-window-marks))
          #'<)))

(defun tm-md-tty--assert (cond fmt &rest args)
  "Signal an error formatted with FMT and ARGS unless COND is non-nil."
  (unless cond
    (error "%s" (apply #'format fmt args))))

(defun tm-md-tty--assert-matches-oracle (label window)
  "Verify WINDOW's installed markers exactly match the coordinate oracle."
  (let ((actual (tm-md-tty--actual-positions window))
        (oracle (tm-md-tty--oracle-positions window)))
    (tm-md-tty--assert
     (equal actual oracle)
     "[%s] markers mismatch (ws=%d we=%d w=%d h=%d):\n  actual(%d)=%S\n  oracle(%d)=%S"
     label (window-start window) (window-end window t)
     (window-body-width window) (window-text-height window)
     (length actual) actual (length oracle) oracle)))

(defun tm-md-tty--margin-pluses-on-row (window y)
  "Count `+' characters displayed in WINDOW's left margin on row Y."
  (let ((margin-w (or (car (window-margins window)) 0))
        (count 0))
    (dotimes (x margin-w)
      (let* ((posn (posn-at-x-y x y window t))
             (str-info (posn-string posn)))
        (when (and (eq (posn-area posn) 'left-margin)
                   (consp str-info)
                   (stringp (car str-info))
                   (string-search "+" (car str-info)))
          (cl-incf count))))
    count))

(defun tm-md-tty--wheel-event (window forward-p)
  "Return a terminal mouse wheel event over WINDOW."
  (list (if forward-p 'wheel-down 'wheel-up)
        (posn-at-x-y 2 2 window)))

(defun tm-md-tty--cleanup-repo (repo &optional tree-name)
  "Close any review tree and buffers under REPO."
  (let ((kill-buffer-query-functions nil))
    (when-let* ((tree (get-buffer (or tree-name treemacs-magit--buffer-name))))
      (when (buffer-live-p tree) (kill-buffer tree)))
    (dolist (buf (buffer-list))
      (when (buffer-live-p buf)
        (let ((fname (buffer-file-name buf))
              (ddir (buffer-local-value 'default-directory buf))
              (rroot (and (local-variable-p 'diff-review--root buf)
                          (buffer-local-value 'diff-review--root buf))))
          (when (or (and fname (string-prefix-p repo fname))
                    (and ddir (string-prefix-p repo ddir))
                    (and rroot (string-prefix-p repo rroot)))
            (with-current-buffer buf
              (set-buffer-modified-p nil))
            (kill-buffer buf)))))))

(defun tm-md-tty--tree-goto (tree-win key)
  "Move point in TREE-WIN to the node with KEY."
  (with-selected-window tree-win
    (let ((pos (point-min))
          (found nil))
      (while (and (< pos (point-max)) (not found))
        (let ((node (get-text-property pos :node)))
          (when (and (treemacs-magit-node-p node)
                     (equal (treemacs-magit-node-key node) key))
            (setq found pos)))
        (setq pos (next-single-property-change pos :node nil (point-max))))
      (tm-md-tty--assert found "Node %S not found in tree" key)
      (goto-char found))))

(defun tm-md-tty--make-go-text (lines)
  "Return a LINES-line Go source file."
  (concat "package sample\n\nfunc Sample() int {\n\tx := 0\n"
          (mapconcat (lambda (i) (format "\tx += %d // line %d\n" i i))
                     (number-sequence 1 (max 1 (- lines 6))) "")
          "\treturn x\n}\n"))

(defun tm-md-tty--test-dense-and-controls (fixture-text)
  "Test dense review, auto-attach, plain control, Go control, scroll, edits, and work counts."
  (let* ((tmp (file-name-as-directory (make-temp-file "tm-md-dense-" t)))
         (repo (file-name-as-directory (expand-file-name "repo" tmp)))
         (outside (file-name-as-directory (expand-file-name "outside" tmp)))
         (md-file (expand-file-name "plan.md" repo))
         (go-file (expand-file-name "sample.go" repo))
         (outside-md (expand-file-name "plan.md" outside))
         (auto-mode-alist (cons '("\\.md\\'" . markdown-modern-mode) auto-mode-alist))
         (treemacs-magit-file-display 'diff-review)
         (treemacs-magit-diff-review-auto-attach t)
         (treemacs-magit-min-content-window-width 1000)
         (treemacs-magit--buffer-name " *Tree md-tty dense*"))
    (make-directory repo t)
    (make-directory outside t)
    (tm-md-tty--git repo "init" "-q" "-b" "main")
    (with-temp-file (expand-file-name "a-base.txt" repo) (insert "base\n"))
    (tm-md-tty--git repo "add" "a-base.txt")
    (tm-md-tty--git repo "-c" "user.name=Test" "-c" "user.email=test@example.com"
                    "-c" "core.hooksPath=/dev/null" "commit" "-qm" "Base")
    (with-temp-file (expand-file-name "a-base.txt" repo) (insert "base modified\n"))
    (with-temp-file md-file (insert fixture-text))
    (with-temp-file go-file (insert (tm-md-tty--make-go-text 249)))
    (with-temp-file outside-md (insert fixture-text))
    (unwind-protect
        (let ((marks-calls 0)
              (compute-calls 0)
              (pos-vis-calls 0)
              (win-end-forced 0)
              (ov-make-calls 0)
              (ov-del-calls 0)
              (orig-marks (symbol-function 'treemacs-magit--markdown-marks))
              (orig-on-scroll (symbol-function 'treemacs-magit--markdown-on-scroll))
              (orig-compute (symbol-function 'treemacs-magit--markdown-compute-rows))
              (orig-pos-vis (symbol-function 'pos-visible-in-window-p))
              (orig-win-end (symbol-function 'window-end))
              (orig-sync (symbol-function 'treemacs-magit--markdown-sync-marks))
              (orig-make-ov (symbol-function 'make-overlay))
              (orig-del-ov (symbol-function 'delete-overlay))
              (in-marks nil)
              (in-sync nil))
          (cl-letf (((symbol-function 'treemacs-magit--markdown-marks)
                     (lambda (&rest args)
                       (cl-incf marks-calls)
                       (let ((in-marks t))
                         (apply orig-marks args))))
                    ((symbol-function 'treemacs-magit--markdown-on-scroll)
                     (lambda (&rest args)
                       (let ((in-marks t))
                         (apply orig-on-scroll args))))
                    ((symbol-function 'treemacs-magit--markdown-compute-rows)
                     (lambda (&rest args)
                       (cl-incf compute-calls)
                       (apply orig-compute args)))
                    ((symbol-function 'pos-visible-in-window-p)
                     (lambda (&rest args)
                       (when in-marks
                         (cl-incf pos-vis-calls))
                       (apply orig-pos-vis args)))
                    ((symbol-function 'window-end)
                     (lambda (&optional win update)
                       (when (and update in-marks)
                         (cl-incf win-end-forced))
                       (funcall orig-win-end win update)))
                    ((symbol-function 'treemacs-magit--markdown-sync-marks)
                     (lambda (&rest args)
                       (let ((in-sync t))
                         (apply orig-sync args))))
                    ((symbol-function 'make-overlay)
                     (lambda (&rest args)
                       (when in-sync (cl-incf ov-make-calls))
                       (apply orig-make-ov args)))
                    ((symbol-function 'delete-overlay)
                     (lambda (&rest args)
                       (when in-sync (cl-incf ov-del-calls))
                       (apply orig-del-ov args))))
            (delete-other-windows)
            (treemacs-magit--review-reset-visit-state)
            (let ((default-directory repo))
              (treemacs-magit))
            (let* ((tree-win (selected-window))
                   (target-win (treemacs-magit--target-window)))
              ;; 1. Auto-attach visit to plan.md via find-file + xref-after-jump-hook.
              (select-window target-win)
              (setq marks-calls 0 compute-calls 0 pos-vis-calls 0 win-end-forced 0)
              (find-file md-file)
              (run-hooks 'xref-after-jump-hook)
              (run-hooks 'post-command-hook)
              (redisplay t)
              (tm-md-tty--assert (derived-mode-p 'markdown-modern-mode)
                                 "Expected markdown-modern-mode on %s" md-file)
              (tm-md-tty--assert diff-review-file-mode
                                 "Auto-attach did not activate diff-review-file-mode")
              (tm-md-tty--assert (= pos-vis-calls 0)
                                 "Production code called pos-visible-in-window-p %d times on attach"
                                 pos-vis-calls)
              (tm-md-tty--assert (= win-end-forced 0)
                                 "Production code forced window-end %d times on attach"
                                 win-end-forced)
              (tm-md-tty--assert-matches-oracle "auto-attach-initial" target-win)

              ;; Verify no row has duplicate '+' in rendered left margin!
              (let ((header-off (if header-line-format 1 0)))
                (dotimes (row (window-text-height target-win))
                  (let ((pluses (tm-md-tty--margin-pluses-on-row target-win (+ row header-off))))
                    (tm-md-tty--assert (<= pluses 1)
                                       "Row %d rendered %d '+' markers in margin!" row pluses))))

              ;; 2. Idle redisplay and point motion without scroll/reveal do ZERO work.
              (setq compute-calls 0 pos-vis-calls 0 ov-make-calls 0 ov-del-calls 0)
              (dotimes (_ 3) (redisplay t))
              (forward-char 1)
              (run-hooks 'post-command-hook)
              (redisplay t)
              (tm-md-tty--assert (= compute-calls 0)
                                 "Idle/point-move ran %d row computations (expected 0)"
                                 compute-calls)
              (tm-md-tty--assert (= ov-make-calls 0)
                                 "Idle/point-move created %d overlays" ov-make-calls)
              (tm-md-tty--assert (= ov-del-calls 0)
                                 "Idle/point-move deleted %d overlays" ov-del-calls)

              ;; 3. Keyboard scroll down & up: 1 compute per scroll, 0 pos-vis,
              ;;    real directional progress, and overlap overlay reuse!
              (let* ((before-ovs (copy-sequence
                                  (alist-get target-win treemacs-magit--markdown-window-marks)))
                     (ws0 (window-start target-win))
                     ws1)
                (setq compute-calls 0 pos-vis-calls 0 win-end-forced 0 ov-make-calls 0 ov-del-calls 0)
                (scroll-up-line 2)
                (run-hooks 'post-command-hook)
                (redisplay t)
                (setq ws1 (window-start target-win))
                (let ((after-ovs (alist-get target-win treemacs-magit--markdown-window-marks)))
                  (tm-md-tty--assert (> ws1 ws0)
                                     "Keyboard scroll-up-line did not advance (%d -> %d)" ws0 ws1)
                  (tm-md-tty--assert (= compute-calls 1)
                                     "Single keyboard scroll ran %d computes (expected 1)" compute-calls)
                  (tm-md-tty--assert (= pos-vis-calls 0)
                                     "Keyboard scroll called pos-visible-in-window-p %d times" pos-vis-calls)
                  (tm-md-tty--assert (= win-end-forced 0)
                                     "Keyboard scroll forced window-end %d times" win-end-forced)
                  ;; Overlap overlays must be reused (same eq objects!).
                  (let ((shared (cl-count-if (lambda (ov) (memq ov before-ovs)) after-ovs)))
                    (tm-md-tty--assert (>= shared (- (min (length before-ovs) (length after-ovs)) 4))
                                       "Scroll did not reuse overlap overlays (shared=%d of %d)"
                                       shared (length after-ovs)))
                  (tm-md-tty--assert-matches-oracle "kbd-scroll-down-1" target-win))
                ;; Scroll back up!
                (setq compute-calls 0 pos-vis-calls 0)
                (scroll-down-line 2)
                (run-hooks 'post-command-hook)
                (redisplay t)
                (tm-md-tty--assert (and (< (window-start target-win) ws1)
                                        (= (line-number-at-pos (window-start target-win)) 1))
                                   "Keyboard scroll-down-line did not return to line 1 (got ws=%d)"
                                   (window-start target-win))
                (tm-md-tty--assert (= compute-calls 1)
                                   "Keyboard scroll up ran %d computes (expected 1)" compute-calls)
                (tm-md-tty--assert (= pos-vis-calls 0)
                                   "Keyboard scroll up called pos-visible-in-window-p")
                (tm-md-tty--assert-matches-oracle "kbd-scroll-up-1" target-win))

              ;; 4. Wheel bursts in BOTH directions: progress, 1 compute/event, 0 pos-vis, oracle match!
              (let ((mouse-wheel-follow-mouse t)
                    (mouse-wheel-progressive-speed nil)
                    (mouse-wheel-scroll-amount '(3))
                    (mouse-wheel-inhibit-click-time nil)
                    (last-command nil))
                (setq compute-calls 0 pos-vis-calls 0 win-end-forced 0)
                (let ((prev-ws (window-start target-win)))
                  (dotimes (i 5)
                    (mwheel-scroll (tm-md-tty--wheel-event target-win t))
                    (setq last-command 'mwheel-scroll)
                    (run-hooks 'post-command-hook)
                    (redisplay t)
                    (let ((cur-ws (window-start target-win)))
                      (tm-md-tty--assert (> cur-ws prev-ws)
                                         "Wheel down %d stalled (%d -> %d)" i prev-ws cur-ws)
                      (setq prev-ws cur-ws))
                    (tm-md-tty--assert-matches-oracle (format "wheel-down-%d" i) target-win))
                  (tm-md-tty--assert (<= compute-calls 5)
                                     "5 wheel-down events ran %d computes (expected <= 5)" compute-calls)
                  (tm-md-tty--assert (= pos-vis-calls 0)
                                     "Wheel down called pos-visible-in-window-p %d times" pos-vis-calls)
                  (tm-md-tty--assert (= win-end-forced 0)
                                     "Wheel down forced window-end %d times" win-end-forced)
                  ;; Wheel up burst!
                  (setq compute-calls 0 pos-vis-calls 0 win-end-forced 0)
                  (dotimes (i 5)
                    (mwheel-scroll (tm-md-tty--wheel-event target-win nil))
                    (setq last-command 'mwheel-scroll)
                    (run-hooks 'post-command-hook)
                    (redisplay t)
                    (let ((cur-ws (window-start target-win)))
                      (tm-md-tty--assert (< cur-ws prev-ws)
                                         "Wheel up %d stalled (%d -> %d)" i prev-ws cur-ws)
                      (setq prev-ws cur-ws))
                    (tm-md-tty--assert-matches-oracle (format "wheel-up-%d" i) target-win))
                  (tm-md-tty--assert (<= compute-calls 5)
                                     "5 wheel-up events ran %d computes (expected <= 5)" compute-calls)
                  (tm-md-tty--assert (= pos-vis-calls 0)
                                     "Wheel up called pos-visible-in-window-p %d times" pos-vis-calls)))

              ;; 5. Point-driven scroll (goto-char off-screen) updates and settles on idle!
              (goto-char (point-min))
              (set-window-start target-win (point-min))
              (redisplay t)
              (setq pos-vis-calls 0 win-end-forced 0)
              (goto-char (point-min))
              (forward-line 90)
              (run-hooks 'post-command-hook)
              (redisplay t)
              (tm-md-tty--assert (> (window-start target-win) (point-min))
                                 "Point-driven scroll did not scroll window")
              (tm-md-tty--assert (= pos-vis-calls 0)
                                 "Point-driven scroll called pos-visible-in-window-p")
              (tm-md-tty--assert (= win-end-forced 0)
                                 "Point-driven scroll forced window-end")
              (tm-md-tty--assert-matches-oracle "point-driven-scroll" target-win)
              ;; Idle after point-driven scroll must settle with 0 computes!
              (setq compute-calls 0)
              (redisplay t)
              (tm-md-tty--assert (= compute-calls 0)
                                 "Idle after point-driven scroll ran %d computes" compute-calls)

              ;; 6. Paragraph reveal (unfold / refold) without buffer text changes!
              (goto-char (point-min))
              (set-window-start target-win (point-min))
              (forward-line 4)
              (redisplay t)
              (let ((folded-count (length (tm-md-tty--actual-positions target-win)))
                    (before-text (buffer-string)))
                (setq pos-vis-calls 0)
                (markdown-modern-render--unfold-paragraph (point))
                (redisplay t)
                (tm-md-tty--assert (equal (buffer-string) before-text)
                                   "Paragraph unfold modified buffer text")
                (tm-md-tty--assert (= pos-vis-calls 0)
                                   "Paragraph unfold called pos-visible-in-window-p")
                (tm-md-tty--assert-matches-oracle "paragraph-unfolded" target-win)
                (let ((unfolded-count (length (tm-md-tty--actual-positions target-win))))
                  (tm-md-tty--assert (> unfolded-count folded-count)
                                     "Unfolding joined paragraph did not increase markers (%d vs %d)"
                                     unfolded-count folded-count))
                ;; Refold back!
                (markdown-modern-render--unfold-paragraph nil)
                (redisplay t)
                (tm-md-tty--assert-matches-oracle "paragraph-refolded" target-win)
                (tm-md-tty--assert (= (length (tm-md-tty--actual-positions target-win))
                                      folded-count)
                                   "Refolding did not restore marker count"))

              ;; 7. Repeated edits: verify cursor, text, 0 pos-vis, and oracle match!
              (goto-char (point-min))
              (set-window-start target-win (point-min))
              (forward-line 4)
              (end-of-line)
              (redisplay t)
              (setq pos-vis-calls 0)
              (let ((start-pt (point)))
                (dotimes (i 6)
                  (insert (char-to-string (+ ?a i)))
                  (run-hooks 'post-command-hook)
                  (redisplay t)
                  (tm-md-tty--assert (= (point) (+ start-pt i 1))
                                     "Cursor drifted on edit %d" i)
                  (tm-md-tty--assert-matches-oracle (format "edit-insert-%d" i) target-win))
                (tm-md-tty--assert (equal (buffer-substring-no-properties start-pt (+ start-pt 6))
                                          "abcdef")
                                   "Inserted text corrupted")
                ;; Insert a newline and delete it back.
                (insert "\n")
                (run-hooks 'post-command-hook)
                (redisplay t)
                (tm-md-tty--assert-matches-oracle "edit-newline" target-win)
                (delete-char -7)
                (run-hooks 'post-command-hook)
                (redisplay t)
                (tm-md-tty--assert (= (point) start-pt) "Cursor mismatch after delete")
                (tm-md-tty--assert-matches-oracle "edit-after-delete" target-win)
                (tm-md-tty--assert (= pos-vis-calls 0)
                                   "Edits called pos-visible-in-window-p %d times" pos-vis-calls))
              (set-buffer-modified-p nil)

              ;; 8. Two windows on same buffer + resize + partial top row!
              (let ((narrow (split-window-right 55 target-win)))
                (set-window-buffer narrow (current-buffer))
                (set-window-start narrow (point-min))
                (redisplay t)
                (tm-md-tty--assert-matches-oracle "two-win-wide" target-win)
                (tm-md-tty--assert-matches-oracle "two-win-narrow" narrow)
                ;; Partial top row in narrow window.
                (let ((mid (save-excursion
                             (goto-char (point-min))
                             (forward-line 2)
                             (vertical-motion 1 narrow 0)
                             (point))))
                  (set-window-start narrow mid)
                  (redisplay t)
                  (tm-md-tty--assert-matches-oracle "two-win-narrow-partial-top" narrow))
                ;; Resize split.
                (window-resize narrow 15 t)
                (redisplay t)
                (tm-md-tty--assert-matches-oracle "two-win-wide-resized" target-win)
                (tm-md-tty--assert-matches-oracle "two-win-narrow-resized" narrow)
                ;; Closing narrow window frees its markers immediately!
                (let ((narrow-marks (copy-sequence
                                     (alist-get narrow treemacs-magit--markdown-window-marks))))
                  (tm-md-tty--assert (> (length narrow-marks) 0) "Narrow window had no marks")
                  (delete-window narrow)
                  (redisplay t)
                  (tm-md-tty--assert (not (seq-some #'overlay-buffer narrow-marks))
                                     "Closed window leaked marker overlays")
                  (tm-md-tty--assert (not (assq narrow treemacs-magit--markdown-window-marks))
                                     "Closed window stayed in window-marks")
                  (tm-md-tty--assert (not (assq narrow treemacs-magit--markdown-window-states))
                                     "Closed window stayed in window-states")))

              ;; 9. Switching target-win to plain outside Markdown control ->
              ;;    releases plan.md's markers AND does 0 marker callbacks on outside copy!
              (let* ((plan-buf (current-buffer))
                     (plan-marks (copy-sequence
                                  (alist-get target-win treemacs-magit--markdown-window-marks))))
                (setq marks-calls 0)
                (find-file outside-md)
                (run-hooks 'post-command-hook)
                (redisplay t)
                (tm-md-tty--assert (not diff-review-file-mode)
                                   "Outside copy unexpectedly attached to review")
                (tm-md-tty--assert (not (seq-some #'overlay-buffer plan-marks))
                                   "Switching window away from plan.md leaked markers")
                (tm-md-tty--assert (not (buffer-local-value
                                         'treemacs-magit--markdown-window-marks plan-buf))
                                   "plan.md retained window-marks after switch")
                (let ((mouse-wheel-follow-mouse t)
                      (mouse-wheel-progressive-speed nil)
                      (mouse-wheel-scroll-amount '(3))
                      (mouse-wheel-inhibit-click-time nil))
                  (dotimes (_ 3)
                    (mwheel-scroll (tm-md-tty--wheel-event target-win t))
                    (run-hooks 'post-command-hook)
                    (redisplay t)))
                (tm-md-tty--assert (= marks-calls 0)
                                   "Outside Markdown copy triggered %d marker callbacks" marks-calls))

              ;; 10. Reviewed 249-line Go control -> 0 Markdown marker callbacks!
              (setq marks-calls 0)
              (find-file go-file)
              (run-hooks 'xref-after-jump-hook)
              (run-hooks 'post-command-hook)
              (redisplay t)
              (tm-md-tty--assert diff-review-file-mode "Go control did not attach")
              (tm-md-tty--assert (not (memq #'treemacs-magit--markdown-marks
                                            pre-redisplay-functions))
                                 "Go control installed Markdown pre-redisplay hook")
              (dotimes (_ 3)
                (scroll-up-line 2)
                (run-hooks 'post-command-hook)
                (redisplay t))
              (tm-md-tty--assert (= marks-calls 0)
                                 "Reviewed Go file triggered %d Markdown callbacks" marks-calls)

              ;; 11. Explicit tree visit to plan.md & review exit teardown!
              (tm-md-tty--tree-goto tree-win "plan.md")
              (with-selected-window tree-win
                (treemacs-magit--visit-current))
              (redisplay t)
              (with-current-buffer (window-buffer target-win)
                (tm-md-tty--assert (equal (file-name-nondirectory buffer-file-name) "plan.md")
                                   "Tree visit did not open plan.md")
                (tm-md-tty--assert-matches-oracle "explicit-tree-visit" target-win)
                (let ((plan-buf (current-buffer))
                      (marks (copy-sequence
                              (alist-get target-win treemacs-magit--markdown-window-marks))))
                  (tm-md-tty--assert (> (length marks) 0) "Explicit visit had no marks")
                  ;; Quit review -> clears all markers, states, and hooks!
                  (with-selected-window tree-win
                    (treemacs-magit--review-close))
                  (with-current-buffer plan-buf
                    (tm-md-tty--assert (not diff-review-file-mode) "Review exit left mode active")
                    (tm-md-tty--assert (not (seq-some #'overlay-buffer marks))
                                       "Review exit leaked marker overlays")
                    (tm-md-tty--assert (not treemacs-magit--markdown-window-marks)
                                       "Review exit left window-marks")
                    (tm-md-tty--assert (not treemacs-magit--markdown-window-states)
                                       "Review exit left window-states")
                    (tm-md-tty--assert (not (memq #'treemacs-magit--markdown-marks
                                                  pre-redisplay-functions))
                                       "Review exit left pre-redisplay hook")
                    (tm-md-tty--assert (not (memq plan-buf treemacs-magit--markdown-tracked-buffers))
                                       "Review exit left buffer tracked")))))))
      (tm-md-tty--cleanup-repo repo treemacs-magit--buffer-name)
      (tm-md-tty--cleanup-repo outside)
      (treemacs-magit--review-reset-visit-state)
      (delete-directory tmp t))))

(defun tm-md-tty--test-visual-edge-cases ()
  "Test joined rows, narrow split, blank lines, inline removals, comment marker, and sparse diff."
  (let* ((tmp (file-name-as-directory (make-temp-file "tm-md-edge-" t)))
         (md-file (expand-file-name "edge.md" tmp))
         (auto-mode-alist (cons '("\\.md\\'" . markdown-modern-mode) auto-mode-alist))
         (treemacs-magit-file-display 'diff-review)
         (treemacs-magit-min-content-window-width 1000)
         (treemacs-magit--buffer-name " *Tree md-tty edge*")
         (unchanged (mapconcat (lambda (i) (format "Unchanged paragraph line %02d.\n\n" i))
                               (number-sequence 1 60) "")))
    (tm-md-tty--git tmp "init" "-q" "-b" "main")
    (with-temp-file md-file
      (insert (concat "old line one\nold line two\n\n"
                      unchanged
                      "old bottom line\n")))
    (tm-md-tty--git tmp "add" "edge.md")
    (tm-md-tty--git tmp "-c" "user.name=Test" "-c" "user.email=test@example.com"
                    "-c" "core.hooksPath=/dev/null" "commit" "-qm" "Base")
    ;; Modify top (joined 3-line paragraph + blank added lines + removed lines)
    ;; and bottom (sparse diff, leaving middle 60 paragraphs unchanged!).
    (with-temp-file md-file
      (insert (concat "first added line\nsecond added line\nthird added line\n\n\n"
                      unchanged
                      "new bottom line one\nnew bottom line two\n")))
    (unwind-protect
        (progn
          (delete-other-windows)
          (treemacs-magit--review-reset-visit-state)
          (let ((default-directory tmp))
            (treemacs-magit))
          (let* ((wide (treemacs-magit--target-window))
                 (buf (window-buffer wide)))
            (select-window wide)
            (redisplay t)
            (tm-md-tty--assert (derived-mode-p 'markdown-modern-mode)
                               "Edge fixture did not enter markdown-modern-mode")
            ;; 1. Joined 3-line paragraph with inline removals + blank added lines:
            ;;    first 3 source lines joined onto 1 visual row -> 1 marker at pos 1,
            ;;    plus markers for the blank added lines!
            (tm-md-tty--assert-matches-oracle "edge-joined-wide" wide)
            (let ((wide-pos (tm-md-tty--actual-positions wide)))
              (tm-md-tty--assert (memq 1 wide-pos)
                                 "Missing '+' on joined added paragraph (got %S)" wide-pos)
              (tm-md-tty--assert (not (memq 18 wide-pos))
                                 "Duplicate '+' on joined second line in wide window (%S)" wide-pos)
              (tm-md-tty--assert (not (memq 36 wide-pos))
                                 "Duplicate '+' on joined third line in wide window (%S)" wide-pos)
              ;; Blank added lines at 53 and 54!
              (tm-md-tty--assert (memq 53 wide-pos)
                                 "Missing '+' on blank added line (%S)" wide-pos))
            ;; 2. Narrow split where the same joined anchors wrap onto 2 rows -> 2 markers!
            (let ((narrow (split-window-right (- (window-width wide) 38) wide)))
              (set-window-buffer narrow buf)
              (set-window-start narrow (point-min))
              (redisplay t)
              (tm-md-tty--assert-matches-oracle "edge-joined-wide-with-split" wide)
              (tm-md-tty--assert-matches-oracle "edge-joined-narrow" narrow)
              (let ((narrow-para (cl-remove-if (lambda (p) (> p 50))
                                               (tm-md-tty--actual-positions narrow)))
                    (wide-para (cl-remove-if (lambda (p) (> p 50))
                                             (tm-md-tty--actual-positions wide))))
                (tm-md-tty--assert (= (length wide-para) 1)
                                   "Expected 1 marker on wide joined paragraph, got %S" wide-para)
                (tm-md-tty--assert (>= (length narrow-para) 2)
                                   "Expected >=2 markers on narrow wrapped paragraph, got %S" narrow-para))
              (delete-window narrow)
              (redisplay t))
            ;; 3. Comment marker width reservation alongside removed + added line!
            (tm-md-tty--assert (= (treemacs-magit--review-other-marker-width 1) 2)
                               "Expected width reservation 2 at pos 1 (removed + added), got %d"
                               (treemacs-magit--review-other-marker-width 1))
            ;; 4. Toggle inline removed lines off and back on!
            (diff-review-toggle-inline-removed)
            (redisplay t)
            (tm-md-tty--assert-matches-oracle "edge-removed-hidden" wide)
            (tm-md-tty--assert (= (treemacs-magit--review-other-marker-width 1) 1)
                               "Expected width reservation 1 with removed hidden, got %d"
                               (treemacs-magit--review-other-marker-width 1))
            (diff-review-toggle-inline-removed)
            (redisplay t)
            (tm-md-tty--assert-matches-oracle "edge-removed-shown" wide)
            ;; 5. Sparse diff: scroll into unchanged middle (viewport with NO additions)!
            (goto-char (point-min))
            (forward-line 45)
            (set-window-start wide (point))
            (redisplay t)
            (tm-md-tty--assert-matches-oracle "edge-empty-viewport" wide)
            (tm-md-tty--assert (null (tm-md-tty--actual-positions wide))
                               "Expected 0 markers in unchanged viewport")
            (tm-md-tty--assert (assq wide treemacs-magit--markdown-window-states)
                               "Empty viewport result was not cached")
            ;; Idle redisplay on empty viewport does 0 row computations!
            (let ((compute-calls 0)
                  (orig-compute (symbol-function 'treemacs-magit--markdown-compute-rows)))
              (cl-letf (((symbol-function 'treemacs-magit--markdown-compute-rows)
                         (lambda (&rest args)
                           (cl-incf compute-calls)
                           (apply orig-compute args))))
                (dotimes (_ 3) (redisplay t))
                (tm-md-tty--assert (= compute-calls 0)
                                   "Idle on empty viewport ran %d computes" compute-calls)))))
      (tm-md-tty--cleanup-repo tmp treemacs-magit--buffer-name)
      (treemacs-magit--review-reset-visit-state)
      (delete-directory tmp t))))

(defun treemacs-magit-markdown-tty-test-run ()
  "Run all real-mode Markdown PTY integration checks and exit Emacs."
  (let* ((repo-root (getenv "TREEVIEW_REPO_ROOT"))
         (fixture-src (expand-file-name
                       "docs/plans/DIFF-REVIEW-FILE-VISITS-PLAN.md" repo-root))
         (fixture-text (with-temp-buffer
                         (insert-file-contents fixture-src)
                         (buffer-string)))
         (result-file (getenv "TREEVIEW_MARKDOWN_TTY_RESULT"))
         (failures nil))
    (when (or noninteractive (display-graphic-p))
      (error "These checks require an interactive terminal frame"))
    (xterm-mouse-mode 1)
    (dolist (spec `(("dense-and-controls"
                     . ,(lambda () (tm-md-tty--test-dense-and-controls fixture-text)))
                    ("visual-edge-cases"
                     . ,(lambda () (tm-md-tty--test-visual-edge-cases)))))
      (condition-case err
          (funcall (cdr spec))
        (error (push (format "FAIL [%s]: %s" (car spec) (error-message-string err))
                     failures))))
    (with-temp-file result-file
      (if failures
          (dolist (f (nreverse failures)) (insert f "\n"))
        (insert "Markdown PTY integration tests: PASS (dense, controls, visual edge cases, work counts)\n")))
    (kill-emacs (if failures 1 0))))

;;;; Paired latency benchmark mode (kept outside ERT pass/fail assertions)

(defun tm-md-tty--median (samples)
  "Return median of numeric SAMPLES."
  (let* ((sorted (sort (copy-sequence samples) #'<))
         (n (length sorted)))
    (if (cl-oddp n)
        (nth (/ n 2) sorted)
      (/ (+ (nth (1- (/ n 2)) sorted)
            (nth (/ n 2) sorted))
         2.0))))

(defun tm-md-tty--p95 (samples)
  "Return 95th percentile of numeric SAMPLES."
  (let* ((sorted (sort (copy-sequence samples) #'<))
         (n (length sorted))
         (idx (min (1- n) (max 0 (floor (* 0.95 (1- n)))))))
    (nth idx sorted)))

(defun tm-md-tty--time-ms (fn)
  "Invoke FN and return elapsed milliseconds."
  (let ((t0 (float-time)))
    (funcall fn)
    (* 1000.0 (- (float-time) t0))))

(defun tm-md-tty--bench-one (setup-fn &optional cleanup-fn)
  "Measure first display, kbd scroll, wheel scroll, and edits for SETUP-FN."
  (let ((first-ms 0.0)
        kbd-samples wheel-samples edit-samples
        (marks-calls 0)
        (pos-vis-calls 0)
        (orig-marks (symbol-function 'treemacs-magit--markdown-marks))
        (orig-pos-vis (symbol-function 'pos-visible-in-window-p))
        wheel-marks wheel-posvis)
    (unwind-protect
        (cl-letf (((symbol-function 'treemacs-magit--markdown-marks)
                   (lambda (&rest args)
                     (cl-incf marks-calls)
                     (apply orig-marks args)))
                  ((symbol-function 'pos-visible-in-window-p)
                   (lambda (&rest args)
                     (cl-incf pos-vis-calls)
                     (apply orig-pos-vis args))))
          (let* ((t0 (float-time))
                 (win (funcall setup-fn)))
            (redisplay t)
            (setq first-ms (* 1000.0 (- (float-time) t0)))
            (select-window win)
            ;; Warm-up
            (dotimes (_ 3)
              (scroll-up-line 2)
              (run-hooks 'post-command-hook)
              (redisplay t))
            (goto-char (point-min))
            (set-window-start win (point-min))
            (redisplay t)
            ;; 10x keyboard scrolling (start down 20 lines so 5 down + 5 up stay in bounds)
            (goto-char (point-min))
            (forward-line 20)
            (set-window-start win (point))
            (redisplay t)
            (dotimes (i 10)
              (push (tm-md-tty--time-ms
                     (lambda ()
                       (if (< i 5) (scroll-up-line 2) (scroll-down-line 2))
                       (run-hooks 'post-command-hook)
                       (redisplay t)))
                    kbd-samples))
            ;; 10x wheel scrolling (start down 20 lines so 5 down + 5 up stay in bounds)
            (goto-char (point-min))
            (forward-line 20)
            (set-window-start win (point))
            (redisplay t)
            (let ((mc0 marks-calls)
                  (pv0 pos-vis-calls)
                  (mouse-wheel-follow-mouse t)
                  (mouse-wheel-progressive-speed nil)
                  (mouse-wheel-scroll-amount '(3))
                  (mouse-wheel-inhibit-click-time nil)
                  (last-command nil))
              (dotimes (i 10)
                (push (tm-md-tty--time-ms
                       (lambda ()
                         (mwheel-scroll (tm-md-tty--wheel-event win (< i 5)))
                         (setq last-command 'mwheel-scroll)
                         (run-hooks 'post-command-hook)
                         (redisplay t)))
                      wheel-samples))
              (setq wheel-marks (- marks-calls mc0)
                    wheel-posvis (- pos-vis-calls pv0)))
            ;; 10x single-character edits
            (goto-char (point-min))
            (forward-line 4)
            (end-of-line)
            (redisplay t)
            (dotimes (_ 10)
              (push (tm-md-tty--time-ms
                     (lambda ()
                       (insert "x")
                       (run-hooks 'post-command-hook)
                       (redisplay t)))
                    edit-samples))
            (set-buffer-modified-p nil)))
      (when cleanup-fn (funcall cleanup-fn)))
    (list :first first-ms
          :kbd kbd-samples
          :wheel wheel-samples
          :edit edit-samples
          :wheel-marks wheel-marks
          :wheel-posvis wheel-posvis)))

(defun treemacs-magit-markdown-tty-bench-run ()
  "Run paired latency benchmarks after warm-up and write summary report."
  (let ((result-file (getenv "TREEVIEW_MARKDOWN_TTY_RESULT")))
    (condition-case err
        (treemacs-magit-markdown-tty-bench--run-impl result-file)
      (error
       (with-temp-file result-file
         (insert (format "BENCH ERROR: %S\n" err)))
       (kill-emacs 1)))
    (kill-emacs 0)))

(defun treemacs-magit-markdown-tty-bench--run-impl (result-file)
  "Run paired latency benchmarks and write summary report to RESULT-FILE."
  (let* ((repo-root (getenv "TREEVIEW_REPO_ROOT"))
         (fixture-src (expand-file-name
                       "docs/plans/DIFF-REVIEW-FILE-VISITS-PLAN.md" repo-root))
         (fixture-text (with-temp-buffer
                         (insert-file-contents fixture-src)
                         (buffer-string)))
         (tmp (file-name-as-directory (make-temp-file "tm-md-bench-" t)))
         (repo (file-name-as-directory (expand-file-name "repo" tmp)))
         (outside (file-name-as-directory (expand-file-name "outside" tmp)))
         (md-file (expand-file-name "plan.md" repo))
         (sparse-file (expand-file-name "sparse.md" repo))
         (go-file (expand-file-name "sample.go" repo))
         (outside-md (expand-file-name "plan.md" outside))
         (auto-mode-alist (cons '("\\.md\\'" . markdown-modern-mode) auto-mode-alist))
         (treemacs-magit-file-display 'diff-review)
         (treemacs-magit-diff-review-auto-attach t)
         (treemacs-magit-min-content-window-width 1000)
         (treemacs-magit--buffer-name " *Tree md-tty bench*")
         (runs 3)
         (agg (make-hash-table :test 'equal))
         (order '("tree-open" "auto-attach" "tree-open-bypassed"
                  "plain-outside" "sparse-diff" "reviewed-go")))
    (xterm-mouse-mode 1)
    (make-directory repo t)
    (make-directory outside t)
    (tm-md-tty--git repo "init" "-q" "-b" "main")
    (with-temp-file (expand-file-name "a-base.txt" repo) (insert "base\n"))
    (let ((sparse-middle
           (mapconcat (lambda (i)
                        (format "Unchanged line %03d with realistic prose.%s\n"
                                i (if (zerop (mod i 5)) "\n" "")))
                      (number-sequence 1 200) "")))
      (with-temp-file sparse-file
        (insert (concat "top old\n\n" sparse-middle "\nbottom old\n")))
      (tm-md-tty--git repo "add" "a-base.txt" "sparse.md")
      (tm-md-tty--git repo "-c" "user.name=Test" "-c" "user.email=test@example.com"
                      "-c" "core.hooksPath=/dev/null" "commit" "-qm" "Base")
      (with-temp-file (expand-file-name "a-base.txt" repo) (insert "base changed\n"))
      (with-temp-file sparse-file
        (insert (concat "top new\n\n" sparse-middle "\nbottom new\n"))))
    (with-temp-file md-file (insert fixture-text))
    (with-temp-file go-file (insert (tm-md-tty--make-go-text 249)))
    (with-temp-file outside-md (insert fixture-text))
    (dolist (name order)
      (puthash name (list :first nil :kbd nil :wheel nil :edit nil
                          :wheel-marks 0 :wheel-posvis 0)
               agg))
    (cl-labels
        ((record (name res)
           (let ((slot (gethash name agg)))
             (plist-put slot :first (cons (plist-get res :first) (plist-get slot :first)))
             (plist-put slot :kbd (append (plist-get res :kbd) (plist-get slot :kbd)))
             (plist-put slot :wheel (append (plist-get res :wheel) (plist-get slot :wheel)))
             (plist-put slot :edit (append (plist-get res :edit) (plist-get slot :edit)))
             (plist-put slot :wheel-marks (+ (plist-get res :wheel-marks) (plist-get slot :wheel-marks)))
             (plist-put slot :wheel-posvis (+ (plist-get res :wheel-posvis) (plist-get slot :wheel-posvis)))))
         (reset ()
           (tm-md-tty--cleanup-repo repo treemacs-magit--buffer-name)
           (tm-md-tty--cleanup-repo outside)
           (treemacs-magit--review-reset-visit-state)
           (delete-other-windows)))
      (unwind-protect
          (dotimes (_ runs)
            ;; Paired run 1: tree-open
            (reset)
            (record "tree-open"
                    (tm-md-tty--bench-one
                     (lambda ()
                       (let ((default-directory repo)) (treemacs-magit))
                       (let ((tree-win (selected-window))
                             (target-win (treemacs-magit--target-window)))
                         (tm-md-tty--tree-goto tree-win "plan.md")
                         (with-selected-window tree-win
                           (treemacs-magit--visit-current))
                         target-win))
                     #'reset))
            ;; Paired run 2: auto-attach
            (reset)
            (record "auto-attach"
                    (tm-md-tty--bench-one
                     (lambda ()
                       (let ((default-directory repo)) (treemacs-magit))
                       (let ((target-win (treemacs-magit--target-window)))
                         (select-window target-win)
                         (find-file md-file)
                         (run-hooks 'xref-after-jump-hook)
                         (run-hooks 'post-command-hook)
                         target-win))
                     #'reset))
            ;; Paired run 3: tree-open-bypassed
            (reset)
            (cl-letf (((symbol-function 'treemacs-magit--markdown-marks) #'ignore)
                      ((symbol-function 'treemacs-magit--markdown-on-scroll) #'ignore))
              (record "tree-open-bypassed"
                      (tm-md-tty--bench-one
                       (lambda ()
                         (let ((default-directory repo)) (treemacs-magit))
                         (let ((tree-win (selected-window))
                               (target-win (treemacs-magit--target-window)))
                           (tm-md-tty--tree-goto tree-win "plan.md")
                           (with-selected-window tree-win
                             (treemacs-magit--visit-current))
                           target-win))
                       #'reset)))
            ;; Paired run 4: plain-outside (with tree still visible!)
            (reset)
            (record "plain-outside"
                    (tm-md-tty--bench-one
                     (lambda ()
                       (let ((default-directory repo)) (treemacs-magit))
                       (let ((target-win (treemacs-magit--target-window)))
                         (select-window target-win)
                         (find-file outside-md)
                         (run-hooks 'post-command-hook)
                         target-win))
                     #'reset))
            ;; Paired run 5: sparse-diff
            (reset)
            (record "sparse-diff"
                    (tm-md-tty--bench-one
                     (lambda ()
                       (let ((default-directory repo)) (treemacs-magit))
                       (let ((target-win (treemacs-magit--target-window)))
                         (select-window target-win)
                         (find-file sparse-file)
                         (run-hooks 'xref-after-jump-hook)
                         (run-hooks 'post-command-hook)
                         target-win))
                     #'reset))
            ;; Paired run 6: reviewed-go
            (reset)
            (record "reviewed-go"
                    (tm-md-tty--bench-one
                     (lambda ()
                       (let ((default-directory repo)) (treemacs-magit))
                       (let ((target-win (treemacs-magit--target-window)))
                         (select-window target-win)
                         (find-file go-file)
                         (run-hooks 'xref-after-jump-hook)
                         (run-hooks 'post-command-hook)
                         target-win))
                     #'reset)))
        (reset)
        (delete-directory tmp t)))
    (with-temp-file result-file
      (insert (format "Paired PTY latency benchmark (%d paired runs x 10 ops each, 140x40 TTY):\n" runs))
      (dolist (name order)
        (let ((s (gethash name agg)))
          (insert (format "%-20s first(med)=%5.1fms  kbd(med/p95)=%4.1f/%4.1fms  wheel(med/p95)=%4.1f/%4.1fms  edit(med/p95)=%4.1f/%4.1fms  wheel_marks=%d wheel_posvis=%d\n"
                          name
                          (tm-md-tty--median (plist-get s :first))
                          (tm-md-tty--median (plist-get s :kbd))
                          (tm-md-tty--p95 (plist-get s :kbd))
                          (tm-md-tty--median (plist-get s :wheel))
                          (tm-md-tty--p95 (plist-get s :wheel))
                          (tm-md-tty--median (plist-get s :edit))
                          (tm-md-tty--p95 (plist-get s :edit))
                          (plist-get s :wheel-marks)
                          (plist-get s :wheel-posvis)))))
      (let ((by (gethash "tree-open-bypassed" agg)))
        (dolist (target '("tree-open" "auto-attach"))
          (let ((s (gethash target agg)))
            (insert (format "Delta %-14s vs bypassed: kbd=%+4.1fms  wheel=%+4.1fms  edit=%+4.1fms\n"
                            target
                            (- (tm-md-tty--median (plist-get s :kbd))
                               (tm-md-tty--median (plist-get by :kbd)))
                            (- (tm-md-tty--median (plist-get s :wheel))
                               (tm-md-tty--median (plist-get by :wheel)))
                            (- (tm-md-tty--median (plist-get s :edit))
                               (tm-md-tty--median (plist-get by :edit)))))))))))

(provide 'treemacs-magit-markdown-tty-test)
;;; treemacs-magit-markdown-tty-test.el ends here
