# Staged changes in Treeview and Diff Review

Add `M-x treemacs-magit-staged` to review what Git would commit from the
index. A partially staged file appears in the tree, and its diff and inline
hunks show the staged changes. When the working copy has diverged, offer an
opt-in checkout of the staged project so `lsp-mode` can resolve symbols in
the same version the review displays.

# Implementation details

## 1. Command and comparison

- Open a Treeview labeled `(staged)` for the invoking repository. Use the
  worktree's index even when invoked from a Magit commit or log buffer. If
  invoked from a review-owned checkout, resolve back to the source worktree.
  Reuse the existing layout, initial file selection and file-only actions.
  Expose the command through `M-x`. Store the comparison in the existing tree
  context plist and continue accepting its `:unstaged-only` state across reloads.
- Capture the resolved `HEAD` and the index tree from `git write-tree` when
  opening or refreshing the tree. Use the repository's empty tree as the base
  on an unborn branch. Check that `HEAD` stayed stable during capture and retry
  once if it moved. Keep the captured pair until the next refresh. Git's
  cached comparison is `HEAD` against the index, with all staged entries
  shown as additions on an unborn branch. [Git diff](https://git-scm.com/docs/git-diff)
- Enumerate the pair with the same rename detection as Diff Review, using
  NUL-delimited name/status output and retaining both paths for renames. A
  staged deletion remains visible even if the path was recreated locally.
  Include staged additions and partially staged files. Exclude unstaged-only
  changes, untracked files and intent-to-add entries. Treat an empty successful
  result as “No staged changes” and retire the previous review display.
- Root RET shows the whole comparison in Magit. File RET, mouse diff and the
  initial preview respect `treemacs-magit-file-display`. With Magit selected,
  show a path-limited diff of the captured pair. The Difftastic action uses
  those same objects and the rename's two paths. An explicit file-only action
  opens the actual working file for editing, with a clear message if it is
  absent. It remains available as the way back from a staged review to editing.
- An index with unmerged entries has no single tree. In that case, list and
  render the live cached diff through Magit, including Git's conflict entries,
  and explain that inline review and the staged checkout require a merged
  index. Surface other Git failures with their diagnostics. [Git write-tree](https://git-scm.com/docs/git-write-tree)

## 2. Native Diff Review and refresh

- Reuse the `"staged"` comparison and native hunk navigation, comments,
  viewed state and added-line markers. Extend `diff-review-open-file` in
  `diff-review` with optional staged snapshot inputs for the exact base and
  index tree and a way to resolve a staged file buffer. Preserve the current
  behavior for existing callers. Keep the original worktree as the review
  root and use repository-relative paths for comments, rename metadata and
  Treeview selection. Keep the existing staged review JSON identity, which
  is scoped to the source worktree and branch or detached HEAD. Snapshot IDs
  and checkout paths are session state. For older Diff Review versions,
  show the staged comparison in Magit with an upgrade hint when inline review
  was requested.
- Check the whole visiting buffer and the decoded file on disk against the
  staged blob before attaching or reusing that buffer. Widen for the check,
  preserve point and restriction, and leave modified or stale visiting
  buffers alone. With the default settings, a matching file uses its ordinary
  major mode and existing LSP workspace. A mismatch uses the native staged
  blob view, with a header identifying the index version. Deletions use the
  base blob and its deleted-file indicator. Use Magit when native review
  cannot represent a type change, binary file or gitlink accurately.
- Route native refresh and re-running the staged command through the same tree
  refresh. A file visit, hunk navigation or xref-driven attachment uses the
  captured pair. A review JSON revert during the session also uses that pair.
  On refresh, prepare a consistent replacement, preserve selection by path
  when present and update or detach affected review buffers. Fall back to the
  first remaining diff or the empty state. Retire the old checkout only after
  replacing its views. The existing Treeview staging toggle unstages a whole
  file from this view, or both paths of a detected rename, via Magit in the
  original worktree. Check that the base and index still match before applying
  that action. Refresh and ask the user to retry if they moved. Paired-tree
  Magit buffers use read-only comparison semantics.

## 3. LSP for the staged project

The existing staged branch in `diff-review--file-buffer` can open a matching
working file. Its fallback calls `diff-review--blob-for`, which sets the
major mode using a temporary filename binding. The resulting buffer has no
visiting filename. `lsp-mode` derives the usual document URI from the visiting
filename and sends that URI with the buffer text. Giving the staged buffer the
working file's URI would identify two different texts as the same open
document. Giving a single temporary file its own URI would leave its imports
and project files in the working tree. A separate checkout gives the staged
project its own real paths. [LSP document synchronization](https://raw.githubusercontent.com/microsoft/language-server-protocol/gh-pages/_specifications/lsp/3.17/textDocument/didOpen.md)

- Add an opt-in option, proposed as `treemacs-magit-staged-review-worktree`,
  for the Diff Review renderer. When enabled, use a single checkout for all
  regular staged review files in the session, including files that happen to
  match the working copy. A matching file's imports, manifest or definitions
  can still differ between the index and the working tree.
- Materialize the checkout on the first eligible file preview. Create a
  temporary commit object from the captured index tree with `git commit-tree`
  and add a detached worktree at a unique, package-owned path outside the
  original project. Use command-local identity and signing settings and
  suppress Git checkout hooks for this operation. Only the detached checkout
  points to the temporary commit. Run checkout commands in the
  correct worktree without inherited index or worktree overrides. Keep the
  staged tree ID as the diff tip. Reuse Diff Review's worktree lifecycle where
  it fits, with ownership scoped to the review and checkout path.
  [Git commit-tree](https://git-scm.com/docs/git-commit-tree) · [Git worktree](https://git-scm.com/docs/git-worktree)
- Visit the resulting regular files normally so major-mode hooks such as
  `lsp-deferred` can start the configured client. Check their resolved paths
  stay in the checkout and their decoded text matches the indexed blob before
  attaching inline hunks. Support read-side LSP features such as hover,
  diagnostics and xref. Fall back to the exact blob if checkout filters, path types,
  or later edits prevent alignment. If an attached buffer drifts, remove
  review decorations until an exact staged buffer can replace it. Apply that
  drift rule to reused working buffers as well.
- Recognize the owned checkout in Treeview's attachment and follower code.
  Map its relative paths to the original tree, and attach only changed files
  with exact staged text. Preserve the location of an LSP jump. An unchanged
  dependency can have a normal LSP buffer in the snapshot project. The LSP
  client may reuse a multi-root server process. Verify that the staged and
  original document URIs and project roots are distinct and that a definition
  in a staged dependency opens the snapshot path.
- The snapshot contains the indexed project files. Ignored dependencies,
  generated files, external build inputs, remote worktrees and uninitialized
  submodules can limit language-server features. Use the native staged blob
  when a local checkout cannot be made, and report the reason. Leave dependency
  setup and language-server configuration to the user's existing workflow.

## 4. Prevent accidental edits to staged versions

- Put `Staged snapshot · read-only` in the header of every snapshot file
  buffer, including unchanged dependencies reached through xref or `find-file`,
  and in staged blob buffers. Apply the protection by checkout ownership on
  every visit, independently of hunk attachment. Reapply it after revert or
  major-mode changes. A reused buffer visiting the actual working file
  remains editable under its existing settings.
- Give snapshot buffers an **Open working file** action that uses the source
  worktree and the file's repository-relative path. Direct an attempted edit,
  `read-only-mode` toggle, or save to that action with a clear message. Guard
  ordinary writes and changes to the visiting filename as well as typing.
  Opening the working file is explicit and leaves the original command or
  edit for the user to perform there. If the path is absent, report that
  instead of creating a file.
- Guard `lsp-mode` text edits and workspace edits at their apply entry points.
  Reject formatting, rename and code-action execution from a snapshot buffer,
  including actions that send `workspace/executeCommand`. For a workspace
  edit from any buffer or from the server, inspect every target URI before any
  operation. Reject the entire edit if a target is in an owned snapshot,
  including a file with no visiting buffer, either endpoint of a rename, or a
  resource operation that would include the checkout. Apply the same rule to
  aliases that resolve into it. Return failure for a rejected server request.
  `lsp-mode` can create, delete and rename files directly in workspace edits,
  so these checks need to run independently of `buffer-read-only`. Keep the
  guard scoped to owned snapshot paths and snapshot-originated actions so a
  shared server can still handle edits in the real project.
  [LSP workspace edits](https://raw.githubusercontent.com/microsoft/language-server-protocol/gh-pages/_specifications/lsp/3.17/workspace/applyEdit.md)
### Agent tools and shell writes

Agent Shell's ACP file-write handler can bind `inhibit-read-only` while
replacing a buffer's contents. Agent Shell can also use the current project
to choose the agent's working directory. An agent's shell and file tools can write
to disk directly. The snapshot's header and buffer settings handle ordinary
editor actions. Agent writes need checks at the tool boundary.
[Agent Shell project selection](https://github.com/xenodium/agent-shell/blob/main/agent-shell-project.el) · [Agent Shell ACP handler](https://github.com/xenodium/agent-shell/blob/main/agent-shell.el)

- For Agent Shell, check the resolved workspace before starting or selecting
  an editing session from a staged snapshot. If it resolves to the snapshot,
  show the real worktree path and direct the user to **Open working file** to
  start editing there. Require that explicit step before handing off staged
  review context. Include the captured diff as review context so the agent
  can distinguish it from the current working file. Check ACP file-write
  targets from any session against the owned snapshot paths, including
  unopened files, new files and aliases. Reject a matching request before
  visiting the target, creating directories or modifying a buffer.
- For agent review of a snapshot, pass the captured patch or provide a
  read-only view with enforced filesystem permissions. A tool sandbox or
  read-only mount must cover direct shell and file operations as well as
  client-mediated writes. For a review-only session, exclude writes to the
  source worktree and shared Git metadata as well. A prompt describing the
  snapshot can explain what the agent is looking at. Enforcement comes from
  the tool or process permissions. Agents running outside these controls
  retain their normal filesystem access.
- Recheck for tracked drift before reusing a checkout and when Emacs detects
  external changes to a visiting file. If a direct write changes indexed
  content in the checkout, retire it from staged analysis. A dependency edit
  can invalidate LSP results even while the selected file matches the index.
  Reopen against a clean snapshot or fall back to the exact staged blob.
  Preserve the changed checkout and report its location for recovery.

## 5. Close the staged review with `q`

- Use Treeview's existing `q` binding and its `treemacs-magit--review-close`
  path. Close every buffer owned by the staged review in one operation.
  Include the review and its sidebar, staged blob buffers, dedicated Magit or
  Difftastic previews, and all buffers visiting files in the owned checkout.
  Find checkout buffers by their visiting paths across all frames so this
  includes unchanged dependencies opened through xref, buffers opened with
  `find-file`, and buffers that have lost their review decorations. Track
  review-owned blob and preview buffers explicitly. Skip buffers already
  released by Diff Review's native teardown.
- Detach review decorations from any normal working-file buffers and leave
  those buffers open, including files opened with **Open working file** and
  real buffers reused for a matching staged file. Close snapshot LSP
  documents before removing the checkout and release only the LSP workspace
  folder introduced for it. Apply the same ownership rules on Diff Review
  quit, comparison replacement and an empty refresh.
- Close unmodified snapshot buffers even when the checkout has changes on
  disk. Keep the changed checkout and show its path for recovery. If a buffer
  contains unsaved edits, keep that specific buffer and report its name and
  checkout path. Close the other review buffers. A clean checkout can be
  removed once its visiting buffers have closed.
- On failed or interrupted setup, roll back only the new resources owned by
  that attempt. Use unique paths so reviews in two Emacs processes or two
  linked worktrees can coexist. Count modified, untracked and ignored content
  added by tools or the user when deciding if the checkout can be removed.
  Clean up using Git's worktree removal for the owned path.
  Avoid repository-wide pruning and force-removal of dirty checkouts.

## 6. Validation

A disposable Git and batch Emacs probe checked the prerequisites. Two files
had different staged and unstaged text. The cached name/status diff matched
the captured-tree diff, including omission of an intent-to-add entry. The
detached checkout contained both staged files, with the original `HEAD` and
index unchanged by checkout creation. Native Diff Review opened a divergent
file as a read-only `emacs-lisp-mode` blob buffer without `buffer-file-name`,
then visited the normal file buffer after the working copy matched the index.
Language-server verification is part of the implementation checks below.

- Use disposable repositories to compare Treeview paths, Magit output and
  native hunks with `git diff --cached`. Exercise partial staging, unborn
  `HEAD`, an empty diff, a rename, a staged deletion with an untracked
  replacement, intent-to-add, unusual filenames, conflicts and linked
  worktrees. Check that re-staging between file visits takes effect together
  across both renderers on refresh. Exercise the existing unstaged prefix.
- Exercise normal and narrowed buffers, stale disk visits, unsaved edits,
  filtered or differently encoded files, injected checkout failure and quit,
  and both clean and dirty cleanup. Verify the source worktree text and staged
  entries, review comments, and original LSP session survive review teardown.
- Put a staged blob, a dedicated preview, a changed snapshot file and an
  unchanged xref target in the buffer list. Open a real working file and keep
  another review open. Press `q` in staged Treeview and verify that every
  staged-only buffer closes, including hidden buffers and buffers in another
  frame. Repeat with changes already on disk and then with an unsaved snapshot
  edit. Check that the changed checkout is recoverable and that only the buffer
  with unsaved work stays open from the staged review.
- Try typing, removing read-only state, saving, and saving under another name
  in a staged blob and in both changed and unchanged checkout buffers. Repeat
  after following xref and after reverting. Exercise formatting, rename and
  code actions, plus a server workspace edit that mixes an unopened snapshot
  path with a working-file path. Include text edits and create, rename and
  delete operations. Verify that rejected edits touch no files or buffers.
  Use **Open working file**, then verify that ordinary editing and LSP edits
  succeed in the real project.
- Verify with an Agent Shell session stub that editing from a snapshot cannot
  select it as the workspace and that an ACP write to the snapshot fails even
  from a session rooted in the working tree. Test the explicit handoff to the
  real project. For any supported read-only agent launcher, exercise a direct
  shell write as well as ACP. Separately modify a snapshot dependency with an
  unrestricted process in a disposable fixture and verify that staged analysis
  switches away from the contaminated checkout and keeps it for recovery.
- In a disposable project with a real `lsp-mode` client and server, keep the
  original and staged projects open together. Add unstaged lines to the
  reviewed file and change the implementation in a dependency. Check hover,
  a diagnostic, and a definition jump against the staged project. Verify the
  exact destination and point, the Treeview selection for a changed target,
  and native hunk navigation and comment creation. Repeat after refreshing to
  a new index and quitting. Run batch load, `make test` and
  `make test-diff-review`, plus a terminal check of root, file-only, and
  split-window actions.

## Implementation checklist

### Staged tree and Magit (§1)

- [ ] Add the command, staged tree context, snapshot capture and conflict fallback.
- [ ] Wire root, file diff and file-only actions, and document the command.
- [ ] Verify the staged file list and rendered comparisons against Git.

### Native Diff Review (§2)

- [ ] Add the optional staged snapshot API in Diff Review and integrate it in Treeview.
- [ ] Guard worktree buffer reuse, preserve native review behavior, and align Difftastic with the captured comparison.
- [ ] Coordinate refresh, empty state, unstage and cleanup across both packages.

### Staged project and LSP (§§3–6)

- [x] Verify existing staged buffer selection and detached checkout with a disposable Git and batch Emacs probe.
- [ ] Add the opt-in checkout option, exact-text attachment and fallback.
- [ ] Protect staged buffers and checkout paths against editor and LSP edits, and expose **Open working file**.
- [ ] Verify editor and LSP edit rejection, including unopened workspace-edit targets and xref destinations.
- [ ] Guard Agent Shell workspace selection and ACP writes, and verify the explicit handoff and external-write recovery.
- [ ] Map xref destinations to Treeview and implement checkout and LSP cleanup.
- [ ] Verify staged Treeview `q` closes every staged-only buffer and preserves real file buffers and recoverable edits.
- [ ] Verify failure recovery, refresh and dirty checkout preservation.
- [ ] Run the batch and terminal tests and confirm navigation and diagnostics with a real language server.

## Review checklist

- [ ] Confirm that the file list, patch, inline hunk positions and comments all refer to the same captured index tree.
- [ ] Verify that simultaneous staged and original buffers have separate document URIs and that staged xrefs read staged dependencies.
- [ ] Verify that editing a staged version requires an explicit working-file visit, and that a rejected workspace edit applies none of its changes.
- [ ] Verify agent file-write rejection and that direct writes outside the integration cannot silently supply stale LSP results on the next checkout reuse.
- [ ] Verify that refresh and quit preserve source files, unsaved buffers, staged entries, and review comments while releasing clean temporary checkouts.
