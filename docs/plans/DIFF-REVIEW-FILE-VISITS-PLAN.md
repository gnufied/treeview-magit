# Keep Diff Review active across file visits

While reviewing file A, follow an LSP definition into file B. If B is a
changed file in the same Treeview and its contents match the active comparison,
attach B's existing buffer to that review. The cursor stays on the definition,
even when the first hunk is elsewhere. The review header, added-line markers,
hunk navigation and comment commands become available immediately. An ordinary
`C-x C-f` visit should work the same way, including when B was already open.

## Why this is feasible

The tree's file action calls `treemacs-magit-diff-review`, which supplies the
repository, comparison and persistent review file to `diff-review-open-file`.
The latter rescans the comparison and calls `diff-review--open`, which selects
a display buffer and goes to its first hunk. Replaying a tree click after a
jump would lose the location the user came to inspect.

The installed LSP UI's `lsp-ui-peek--goto-xref` reuses `get-file-buffer` or
calls `find-file-noselect`, switches to the destination window, moves to a
marker, then runs `xref-after-jump-hook`. A hook that runs only when a file
is first read misses the already-open case. It can also run for a file read
in the background that the user never visits.

Diff Review already splits attaching a buffer from displaying it.
In a disposable two-file Git repository, a batch Emacs probe opened A in a
native unstaged review, visited B with `find-file`, and placed point at line 3,
column 4. From the existing review buffer it set the file index, called
`diff-review--enter` on B, and rendered the review lists. B retained the
selected window and exact position, acquired the same review owner, and had
a hunk on line 1 and a working native comment key binding. This checks the
attachment primitive. The automatic trigger and a live LSP jump still need
the tests below.

## 1. Identify the session and file

- Implement the integration in `treemacs-magit-diff-review.el`. The proposed
  boolean option `treemacs-magit-diff-review-auto-attach` defaults to enabled
  when the user has selected the `diff-review` renderer. Users can disable it
  to keep explicit tree visits. The default Magit renderer continues to load
  independently. The branch-local comment system in `treemacs-magit-review.el`
  has its own visit hooks and persistence.
- After a successful tree review open, record the returned file buffer's
  `diff-review--review` on the owning tree. Validate this reference against
  the review's existing `treemacs-magit--review-tree` backlink. Resolve it
  through the tree visible in the destination window's frame. A hidden tree,
  dead review, standalone Diff Review session, or tree with no open comparison
  gives no candidate. In particular, opening a file cannot start a review.
- Decide eligibility from the **destination buffer's visiting file**. For
  example, with a review open for `~/src/api/`, visiting
  `~/src/api-tools/src/main.el` exits the check even if both projects have
  an identical `src/main.el`. First reject remote or missing file names,
  then check directory containment using the canonical local file and
  review root. This makes sibling visits cheap and handles symlinked parent
  directories. For a candidate inside the root, verify its own Git worktree
  toplevel matches the review root before attaching. A nested repository
  or submodule belongs to its own worktree. An unrelated visit leaves the
  destination in its existing mode and the review on its last selected file.
  Returning from another project to a qualifying file can resume the review.
- Derive the relative path from the verified worktree. Require an exact file leaf in
  `treemacs-magit--rendered-root` and an index from
  `diff-review--file-index` in that review. Reuse
  `treemacs-magit--review-tree-file-paths` for the extension path. An ordinary
  folded directory still contains its leaves. A deliberately collapsed PR
  directory such as `vendor` has no eligible children. Another checkout
  with the same relative path is a different worktree.
- Use the active comparison even in a mixed status tree. For example, during
  an unstaged review a staged-only file can appear in the tree and still be
  ineligible. Conversely, Diff Review can retain a file solely for its
  comments after it disappears from the diff. Require both membership checks.
  For a rename, match the reviewed destination path. A deleted file has no
  eligible destination buffer.

## 2. Verify that review lines describe the visited text

Perform these checks before changing any owner, index or minor mode. Only
consider ordinary local file buffers. Skip indirect buffers, symlinks,
standalone patch decoration and files already owned by a different live review.
Also skip a path already represented by a *different* buffer in this session.
Native explicit opens reconcile duplicate representations and may replace a
snapshot or transfer ownership. A passive visit should leave that choice to
the user.

- **Worktree and unstaged.** The new-side text comes from the working file.
  Require a regular file, no unsaved edits, and a buffer that is current with
  the file on disk. Check the whole buffer, including any narrowed-away text.
  If the worktree changed since the native scan, check the entry's scanned
  blob against the current file before using its hunk or viewed state. A
  mismatch can be reconsidered after the normal review refresh.
- **Staged.** Compare the file and buffer with the staged review's captured
  tree (`diff-review--tip`, set by the native scan). This handles a file with
  additional unstaged edits and an index that changed since the review began.
- **Commit, branch and PR range.** Compare with the blob at the session's
  resolved tip and exact path. A clean working copy on a different branch
  can still qualify if the text matches. Factor the existing equality logic
  from `treemacs-magit--review-head-buffer` into a side-effect-free predicate
  where practical. Keep encoding and line endings consistent with native
  review text. If equality cannot be established, keep the ordinary visit.

Do not call `diff-review--file-buffer` as a probe. Depending on the comparison,
it may visit or revert a file, allocate a historical buffer, or create a
throwaway worktree. An ineligible visit should finish at exactly the file and
position the user requested. Clicking the tree still offers the native
snapshot when the worktree differs.

## 3. Attach after navigation has landed

1. Add one adapter helper that receives the destination window and buffer.
   Invoke it at the end of an xref jump and from a lightweight
   `post-command-hook` check for a change of selected window or buffer. The
   first path covers LSP's jump marker, including a result delivered after
   the initiating command. The second covers ordinary visits and switches
   to existing buffers. Neither requires advising an LSP command. Ignore
   minibuffers, background `find-file-noselect` calls and temporary displays.
2. Coalesce both notifications for the same visit. On ordinary typing the
   check should compare identities and return before walking the tree or
   calling Git. Key any saved decision by the session and rendered tree as
   well as the window and buffer. Reconsider on a fresh visit or review
   refresh. Add a reentrancy guard around attachment and tree synchronization.
   Preserve an explicit file-only tree action by recording its destination for
   that visit. The dynamic `treemacs-magit--file-only` binding has already
   ended by post-command time. Cover the separate source-pane action too.
3. For an eligible path, work from the **existing review buffer**. Save the
   previous index, set the new index and call `diff-review--enter` with the
   actual destination buffer and path. This installs the owner and file
   path before enabling `diff-review-file-mode`, so native hunk parsing,
   comments and the Treeview decoration hooks see the correct session.
   When B already belongs to this review, synchronize the index if needed
   and reuse its existing overlays. Isolate the private API calls in this
   helper and cover them with the adapter suite.
4. Preserve point, mark, narrowing, window point, window start and keyboard
   focus. Widen only inside a saved restriction when decorating the full
   file. Render the overview and any existing sidebar when the index changes.
   Use `treemacs-magit--review-select-tree-node` with the resolved extension
   path so the tree follows B without taking focus. Keep the destination
   window chosen by `find-file-other-window` or LSP. A second window showing
   the same buffer keeps its own position.
5. Treat eligibility misses as ordinary navigation. On a Git or decoration
   error, undo partial entry through native file-mode cleanup, restore the
   previous index and surface the cause once for that visit. An unexpected
   error in the hook must leave the user at the requested definition.

## 4. Tie the behavior to the review lifecycle

Use the existing close, replacement and tree-kill paths to invalidate the
tree's session reference and visit state. Revalidate buffer liveness on use
so quitting through Diff Review itself also takes effect immediately. Invalidate
membership decisions when the rendered root or the native file vector is
replaced. A failed close should still reflect the owner that survived.
Automatically attached files use native teardown just like explicitly opened
files. Quitting the tree removes their decorations while preserving edits,
ordinary buffers and saved comments.

## 5. Verify through normal entry points

Extend `test/treemacs-magit-diff-review-test.el` with a disposable repository
containing two changed files and one unchanged file. Place the definition in
B on an unchanged line, well below its first hunk, at a nonzero column. Start
the review through the tree. Exercise the actual navigation hooks in addition
to testing the eligibility helper.

- Visit B with `find-file` as a new buffer and again as an existing buffer.
  Repeat an LSP-style marker jump in the same and another window. Assert
  buffer identity, point, column, window start and focus, same review owner,
  current index and selected tree node. Use native next/previous hunk and
  create a comment on B, then verify its path in the same review file.
- Verify header and LSP breadcrumb order, margin markers and line numbers.
  Going A → B → A must update the index without duplicating overlays.
  Ordinary typing and a background file read should perform zero automatic
  Git probes. Exercise duplicate notifications and a narrowed buffer.
- Cover all four native comparison kinds, staged-only and unstaged-only
  paths in one tree, a renamed destination, an untracked leaf, an excluded
  PR directory and an ordinary folded directory. Include a differing staged
  blob, a historical mismatch, an externally changed file and unsaved edits.
  Assert that a skipped visit neither creates a snapshot nor writes source.
- With the tree visible, visit an unrelated sibling project with a common
  directory-name prefix, identical relative filename and identical contents.
  Exercise both `find-file` and an xref-style jump. Assert the destination
  retains its point and modes, the review index and tree selection stay put,
  and the adapter performs zero Git calls for the sibling visit. Return to a
  changed file in the reviewed project and assert attachment resumes. Repeat
  the exclusion check for a non-Git file and a nested Git worktree.
- Exercise a second checkout with identical relative names, another frame
  without the tree, a standalone review and a buffer owned by another review.
  Verify the explicit file-only action, option disabled, refresh, comparison
  replacement, tree quit and native review quit. Inject an attachment error
  and verify ownership, overlays, index and destination after cleanup.
- Run `make test-diff-review` against the configured Diff Review checkout and
  `make test` for the existing tree behaviors. In a disposable interactive
  Emacs with a real LSP workspace, jump from A to B using Peek's definition
  or implementation result, create a comment, then jump back with xref.
  Repeat with B already open and with a result outside the diff. Acceptance
  is reaching the exact symbol with working review commands on the first
  jump and correct return navigation, without a second tree click.

## Implementation checklist

## Review checklist

### P2 · Visit detection and interrupted attachment

- [x] **Recheck a fresh visit to the same buffer.** Reverting an attached
  file disables `diff-review-file-mode`. A subsequent `find-file` in the same
  window hits the old visit cache and leaves the file detached. Verify that
  reopening the reverted file attaches it. Also verify that an explicit
  file-only visit stays plain until a subsequent xref jump within that
  buffer, and that the jump attaches it only once.
  - **Fix:** Added `:after` advice (`treemacs-magit--review-after-find-file`)
    on `find-file`, `find-file-other-window`, and `find-file-other-frame` to
    invalidate cached visit state when not inside `treemacs-magit--review-attaching`,
    and tagged cached visits in `treemacs-magit--review-last-visit` with their
    outcome (`attached`, `file-only`, `post-skipped`, `xref-skipped`) so a
    subsequent `xref-after-jump-hook` within a `file-only` or detached buffer
    bypasses the stale cache and attaches once while coalescing follow-up
    `post-command-hook` and duplicate `xref-after-jump-hook` runs. Covered in
    `treemacs-magit-auto-attach-review-fixes`.
- [x] **Roll back attachment on `C-g`.** Interrupting native hunk parsing
  leaves the destination in review mode with a partially initialized owner
  relationship and the review index pointing to it. Inject `quit` during
  parsing and verify that the destination regains its prior mode and owner,
  the review index returns to the previous file, and the quit propagates.
  - **Fix:** Extracted `treemacs-magit--review-rollback-attach` and tracked
    completion in `treemacs-magit--review-attach-buffer`'s `unwind-protect`
    (under `inhibit-quit t`), rolling back partial file mode, owner, hunks,
    margins, and review index on non-local exits such as `quit` before letting
    `quit` propagate. Covered in `treemacs-magit-auto-attach-review-fixes`.

### P3 · Display cleanup and typing performance

- [x] **Restore margins after a late attachment error.** If tree-node selection
  fails after decoration, the destination leaves review mode with an extra
  left-margin column. Inject the failure after markers are installed and
  verify that the buffer and each displaying window regain their original
  margins, including a window with a pre-existing margin.
  - **Fix:** Saved the buffer's `left-margin-width` locality/value and each
    displaying window's `(window-margins win)` before entering review mode,
    and restored both in `treemacs-magit--review-rollback-attach` on error or
    `quit`. Covered in `treemacs-magit-auto-attach-review-fixes`.
- [x] **Skip tree traversal on ordinary commands.** Five consecutive
  `post-command-hook` runs in the same attached buffer selected the same tree
  node five times through `treemacs-magit--review-follow`. Verify that typing
  in place causes zero tree scans, node selections, or Git calls, and that
  visiting another reviewed file still selects its node.
  - **Fix:** Added per-tree follow cache `treemacs-magit--review-followed`
    keyed by `(window buffer file rendered-root tree-window tree-window-point)`,
    recorded on `treemacs-magit--review-follow`, `treemacs-magit--review-attach-buffer`,
    and `treemacs-magit--review-step-file`, and cleared on visit-state reset,
    so repeated `post-command-hook` runs in place perform zero tree scans,
    node selections, or Git calls. Covered in
    `treemacs-magit-auto-attach-review-fixes`.
