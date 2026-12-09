# treemacs-magit

An Emacs package that displays Git changes as a [Treemacs](https://github.com/Alexander-Miller/treemacs) tree, built on top of [Magit](https://magit.vc/).

## What it does

`treemacs-magit-mode` opens a Treemacs side buffer showing the files that have changed in the current Git repository. It can also show the files changed by a specific commit, the current branch compared with another branch, or all files changed by a GitHub pull request.

Files are grouped into a collapsible directory tree. Changed files are annotated with Nerd Font status icons (configurable):

- `󰈔` — `untracked`: new files not yet tracked by Git
- `󰏫` — `unstaged`: modified files with unstaged changes
- `󰄬` — `staged`: changes added to the index
- `󰏫󰄬` — `both`: files with both staged and unstaged changes
- *(no icon)* — `committed`: files changed by the commit under review

Deep directory chains with a single child are automatically folded into a single `parent/child` node to keep the tree compact (see `treemacs-magit-fold-min-depth`).

## AI Slop ahead

Fair warning, this code was generated using LLMs. The plugin works and serves my needs but apart
from carefully revieweing the UI, I haven't deeply reviewed the code.

## Screenshots

![Treemacs Magit diff view](list1.png)

![Treemacs Magit status view](list2.png)

## Dependencies

- Emacs
- [magit](https://github.com/magit/magit)
- [treemacs](https://github.com/Alexander-Miller/treemacs)
- `treemacs-treelib` (bundled with Treemacs)
- [GitHub CLI](https://cli.github.com/) and the `sake prc` helper for pull request views

## Installation

### With `straight.el`

```elisp
(straight-use-package
  '(treemacs-magit-mode :type git :host github :repo "gnufied/treeview-magit"))
```

With `use-package` and `straight.el`:

```elisp
(use-package treemacs-magit-mode
  :straight (treemacs-magit-mode :type git :host github :repo "gnufied/treeview-magit")
  :commands (treemacs-magit treemacs-magit-branch treemacs-magit-pr))
```

### Manual

Clone this repository and add it to your `load-path`:

```elisp
(add-to-list 'load-path "/path/to/treeview-magit")
(require 'treemacs-magit-mode)
```

### With `use-package` (manual load-path)

```elisp
(use-package treemacs-magit-mode
  :load-path "/path/to/treeview-magit"
  :commands (treemacs-magit treemacs-magit-branch treemacs-magit-pr))
```

## Usage

Run `M-x treemacs-magit` from a buffer inside a Git repository to open a Treemacs view of all changed files.

When point is on a commit in a `magit-revision-mode` or `magit-log-mode` buffer, `M-x treemacs-magit` shows the files touched by that commit instead.

Use `C-u M-x treemacs-magit` to show unstaged changes and new untracked files. If you bind `treemacs-magit` to `C-c g v`, use `C-u C-c g v`.
Opening a tracked file shows its changes relative to the index. Opening an untracked file shows its full contents as an addition. Staged-only and ignored files are omitted.
Press `RET` on the root to see the repository-wide `magit-diff-unstaged` output for tracked files. Press `s` on a tracked file to stage its remaining changes and remove it from this view.

Run `M-x treemacs-magit-branch` and choose a local or remote branch to see changes on the current branch since the branches' merge base (`git diff BRANCH...HEAD`).

Use `C-u M-x treemacs-magit-branch` to compare the two committed branch tips (`git diff BRANCH..HEAD`). If you bind `treemacs-magit-branch` to `C-c g h`, use `C-u C-c g h`.

Opening a node rechecks HEAD and the selected branch locally. If either moved, the tree rebuilds using the same comparison and opens the selected path only if it is still listed. Selecting the root shows the complete range diff, and selecting a file shows its range diff.

Run `M-x treemacs-magit-pr` from a Git repository to show the pull request associated with the current branch. GitHub CLI resolves that association from the branch, so another locally stored PR number is unnecessary. If the exact PR head is already checked out, checkout is skipped.

Use `C-u M-x treemacs-magit-pr` to enter a different pull request number. When switching is needed, the command runs `sake prc NUMBER` (the executable behind the shell alias `s prc`). The worktree must be clean before switching branches.

The local `prc` helper passes `--force` to `gh pr checkout`. A clean existing
local branch with the same name may therefore be reset to the PR head.

Pull request diffs use GitHub's base and head commit IDs with Git's three-dot range semantics. Selecting the root shows the complete PR diff; selecting a file shows only that file's PR diff.

Visiting a file from a pull request tree opens the checked-out worktree file,
so the buffer remains writable and language tooling such as LSP can run
normally. Deleted files, which have no worktree copy, fall back to a read-only
Magit blob. Ordinary commit views continue to use read-only commit blobs.

### Default key bindings

| Key | Action |
| --- | --- |
| `RET` | Open the diff for the file at point |
| `S-RET` | Visit the file itself |
| `c` | Commit the currently staged changes |
| `s` | Toggle staging for the file at point (stages unstaged files, unstages staged files) |
| `q` | Quit and kill the buffer |
| `<mouse-1>` | Open the diff for the clicked file |
| `C-<mouse-1>` | Visit the clicked file |

Press `r` to list review comments for this project and checked-out branch.

Staging with `s` works anywhere on a file's row, including its indentation
and status icon. Staging and unstaging preserve the tree's keyboard and mouse
bindings.

The tree window is dedicated to the Treemacs Magit buffer, so commands that
display another buffer use a different window instead of replacing the tree.
The first changed file is selected automatically. With the default `magit`
file display on a wide frame, its diff is shown in the middle window and its
contents in the rightmost window. On narrower frames, the diff uses the single
content pane beside the tree. Subsequent diff and file visits reuse those same
windows.

Shift-left-click opens only the clicked file in the window immediately to the
right of the tree. In a three-column layout, this replaces the middle window's
contents and leaves the rightmost window alone. It does not open a diff. In a
terminal, this requires the terminal to forward Shift-mouse events to Emacs.

## Configuration

### Branch-local review comments

The companion `treemacs-magit-review-mode` records private code review comments
separately from regular bookmarks. Comments belong to a Git repository and branch;
checking out another branch changes which comments are shown. Linked worktrees
share repository storage, with independent branch and buffer state.

From a source file, run `M-x treemacs-magit-review-comment` to comment on the
current line or selected region. Enter multiline text, then use `C-c C-c` to save
or `C-c C-k` to cancel. Invoking the command on a commented line edits its comment;
use a prefix argument to add another. Each save writes immediately, without saving
the source file. An editor left open across checkout saves to its original branch.

The `C-c C-c`, `C-c C-k`, and `C-c C-r` bindings apply only in the dedicated
comment editor. List actions are local to the review list, and `r` is local to
the tree buffer. The source-buffer review minor mode defines no default key
bindings, and the package installs no global bindings. Bind the public commands
yourself using your preferred keys.

Run **`M-x treemacs-magit-review-list`** from anywhere in the project, or press `r`
in the tree, to read all comments for the current branch. The list works after an
Emacs restart without enabling markers first. It groups full comment text by
relative file path, including comments on unchanged or missing files.
The header links to the saved review JSON. Click the path or press `RET` on it
to open the file.

- `RET`: visit the code after verifying its location; show the saved snippet and
  an explanation if the location is missing, outdated, or ambiguous.
- `n` / `p`: next/previous comment.
- `e`: edit the comment.
- `d`: delete it with confirmation.
- `u`: preview and upload selected comments to a GitHub pull request as a pending review.
- `g`: reload from disk and discover the checkout's current branch.

#### Uploading comments to a GitHub PR

From the review list, press `u` or run `M-x treemacs-magit-review-upload-to-pr`
to open a read-only upload preview for a GitHub pull request (defaulting to the
PR associated with the current branch, or accepting a PR number, URL, or
`OWNER/REPO#NUMBER`). The preview verifies each comment against the pinned PR
head commit and diff hunks on the new-file (`RIGHT`) side via `gh`, displays
the canonical PR URL, state, head OID, and authenticated GitHub account, and
lets you review and toggle items before uploading:

- `SPC` / `m`: toggle selection on an eligible (or confirmed) comment.
- `c`: confirm or unconfirm a text-with-context suggested relocation (shown
  unselected with saved vs. proposed code snippets until confirmed).
- `n` / `p`: move between preview comments.
- `g`: rebuild the preview from fresh GitHub and local review data.
- `R`: reconcile an unresolved upload attempt after an uncertain `POST` outcome
  (`C-u R` clears manually after you verify on GitHub).
- `C-c C-c` / `U`: create a single pending review on GitHub (never submits the
  review automatically; local comments remain intact).

Comments may be skipped or left unselected for clear reasons:

- `resolved`: the local comment status is not `open`.
- `file-not-in-pr` / `pr-file-limit`: the file is not in the PR's changed files
  (or the PR exceeded GitHub's 3,000-file listing cap).
- `deleted-file`: the file is removed in the PR (v1 targets the `RIGHT` side only).
- `missing-patch` / `truncated-patch`: GitHub omitted or truncated the file's
  diff patch, or patch line counts disagree with the file entry.
- `tree-unverified` / `blob-mismatch`: the file blob could not be verified
  against the pinned PR head commit tree.
- `outdated` / `ambiguous`: the anchored text is absent from the PR head or
  matches multiple locations/files.
- `outside-diff` / `crosses-hunks`: one or more selected lines fall outside the
  visible PR diff or span multiple hunks.
- Previously uploaded comments are shown with their GitHub review ID and left
  deselected by default (with indicators if edited locally or deleted on GitHub).
- If the authenticated account already has a pending review on the PR, upload is
  blocked until that pending review is submitted or deleted on GitHub.

Upload receipts, in-flight attempt records, and dedicated upload locks are stored
separately from review comments under
`<git-common-dir>/treemacs-magit-review/github/`.

The main package autoloads these commands. To load only the companion:

```elisp
(require 'treemacs-magit-review)
```

Adding a comment enables markers in that source buffer. Use
`M-x treemacs-magit-review-mode` to toggle them. Newly visited files in an active
review checkout also show markers. Review markers use Nerd Font U+EC37, with an
independent face and an ASCII alternative, so they are distinct from bookmark
markers:

```elisp
(setq treemacs-magit-review-margin-marker "\uec37"
      treemacs-magit-review-margin-ascii-marker "!"
      treemacs-magit-review-margin-use-ascii-marker nil)
;; Customize `treemacs-magit-review-margin-face' separately from bookmarks.
```

Branches changed outside Emacs are checked automatically, and before review
commands. If an old-branch buffer is modified or stale, markers and capture are
suspended. Save/revert deliberately, then invoke the comment command and confirm
adopting the saved buffer for the current branch. Capture is blocked during a
rebase, cherry-pick, or revert sequence.

Data is UTF-8 JSON under
`<git-common-dir>/treemacs-magit-review/scopes/<scope-hash>.json`. It survives
checkout, but is not pushed, cloned, or included in tracked-file backups; back up
that metadata directory to retain reviews. Renaming a branch does not automatically
transfer comments, and deleting a branch does not remove its saved file. Reusing
a branch name reuses its review; detached HEAD has a separate scope per commit.

Concurrent writers use exclusive lock directories and generation checks. If
another writer saved while an editor was open, the save fails and retains the
draft. Use `C-c C-r` in the editor to explicitly accept the latest saved generation
while keeping the draft, then `C-c C-c` to save its replacement. A stale
`<scope-hash>.json.lock` directory is never removed automatically: remove it only
after establishing that its writer is no longer active.

This version supports local worktree source files. Direct capture from Magit
diffs/blobs, Git-assisted rename relocation, tree comment counts, and additional
review lifecycle commands are deferred. Comments with uncertain locations remain
readable and editable in the list.

### Adaptive window layout

The tree pane keeps its width when adjacent content windows are closed,
matching Treemacs.

When a Magit log opens below another window, `C-c g v` opens the tree and
commit diff side by side in the log's row, preserving the window above.

Terminal and graphical Emacs frames are measured in character columns. A
third window is created only when each of the two content windows can be at
least this wide:

```elisp
(setq treemacs-magit-min-content-window-width 50)
```

### Large pull request directories

Pull request trees collapse changed files under configured root-relative directories. The default keeps `vendor` as one intentionally empty directory node, so its potentially large subtree is never built. This affects PR views only.

```elisp
;; Each entry is relative to the repository root.
(setq treemacs-magit-pr-collapsed-directories '("vendor" "third_party/generated"))

;; Build every changed path in the PR tree.
(setq treemacs-magit-pr-collapsed-directories nil)
```

The checkout helper defaults to the `sake` executable found on `PATH`. If needed, set its absolute path:

```elisp
(setq treemacs-magit-pr-checkout-program "/home/hekumar/bin/sake")
```

When the PR head is not already checked out, `treemacs-magit-pr` refuses to
continue if the worktree has uncommitted changes.  Otherwise it runs the
helper, whose `gh pr checkout --force` command may reset an existing local
branch with the same name to the PR head.

### Directory folding

```elisp
;; Fold single-child directory chains deeper than this many levels.
;; Set to nil to disable folding entirely.
(setq treemacs-magit-fold-min-depth 3)
```

### Status icons

Icons require a [Nerd Font](https://www.nerdfonts.com/) in your terminal or GUI Emacs.

```elisp
;; Customize the icon for each status.  Set a value to "" to hide it.
(setq treemacs-magit-status-icons
      '((unstaged  . "󰏫")
        (staged    . "󰄬")
        (both      . "󰏫󰄬")
        (untracked . "󰈔")))

;; Show icons before the file name (prefix), after it (suffix), or not at all (none).
(setq treemacs-magit-status-icon-position 'prefix)

;; Text inserted between the icon and the file name.
(setq treemacs-magit-status-icon-separator " ")
```

## Tests

Run the ERT suite with:

```sh
make test
```

The command loads Magit and Treemacs from `~/.emacs.d/straight/build` by
default. Override `EMACS` or `STRAIGHT_BUILD` when using another executable or
straight.el build directory.

## License

See the source file for license information.

### Inline file diffs

Install diff-review with its `diff-review-open-file` API, then set:

```elisp
(setq treemacs-magit-file-display 'diff-review)
```

File diff actions open a native diff-review session beside the existing tree.
When opened from a single window, Treeview uses two panes even on wide frames,
with the tree on the left and the inline diff on the right.
Files show line numbers during the review. When a file leaves the review,
Treeview turns off any line numbers it enabled for that file.
Treeview enables Emacs' `repeat-mode` for inline reviews, so after `C-c _ n`
or `C-c _ p` you can keep pressing `n` or `p`. When you quit the last Treeview
review with `q`, Treeview turns off Repeat mode if it enabled it.
The file header starts with clickable **Previous**, **Next**, **Difftastic**,
and **Hide removed** or **Show removed** buttons. At the end of a file, **Next**
opens the first hunk of the next file down in Treeview. At the first hunk,
**Previous** opens the last hunk of the previous file up. Both follow the
active comparison and select the destination in Treeview. Difftastic opens
the current file's Magit Difftastic comparison. The removed-lines button
runs the same toggle as `C-c _ d`. LSP breadcrumbs follow
the review header. Terminal clicks require `xterm-mouse-mode`.

Worktree files remain real, editable file buffers, preserving major modes and
LSP integrations. Staged files use the real file when it matches the index;
otherwise they use a revision buffer. Branch, PR, and historical comparisons
use the working-tree file when both its disk and buffer contents match the reviewed
version, including when an older review already owns that buffer. Otherwise,
diff-review's historical worktree/revision selection applies and can be
read-only. Existing unsaved edits are not overwritten.

Review navigation follows the current file in the tree without moving keyboard
focus. While a Treeview diff-review is visible in the current frame, visiting
another changed file in the same comparison via `find-file`, buffer switching,
or LSP/xref jumps (such as `lsp-ui-peek-*`) attaches that file buffer to the
active review while preserving point, column, window scroll position, narrowing,
and window selection. Files outside the active comparison or repository,
unsaved buffers, and mismatched worktree copies remain ordinary visits. Set
`treemacs-magit-diff-review-auto-attach` to `nil` to require explicit tree
visits instead:

```elisp
(setq treemacs-magit-diff-review-auto-attach nil)
```

Added lines use independent `+` margin markers instead of background
tint; these markers come from the review comparison and do not require git-gutter.
When Markdown Modern joins several added source lines on one screen row,
that row shows a single `+`.

Quitting the tree with `q` also ends its diff-review sessions. Review overlays
and disposable revision buffers are removed; normal file buffers and unsaved
edits remain, and saved review comments are retained. Opening a different
comparison in the same tree ends its previous review automatically.

To open the current file in the older read-only diff view, run
`M-x treemacs-magit-difftastic-file`. It uses the active review's exact
comparison for branch/PR and historical reviews, or the current index
comparison for staged/unstaged reviews; outside review mode it
compares the file on disk against HEAD. The separate Magit buffer is limited
to that file, and `q` returns through Magit's normal window handling. This
requires `magit-difftastic` and the `difft` executable and enables
`magit-difftastic-mode` if needed. Unsaved source edits are not saved.
`treemacs-magit-file-display` can remain set to `diff-review`.

Native keys use `diff-review-command-prefix` (default `C-c _`): `n`/`p` walk
hunks, `c` adds a comment, `r` replies, `x` resolves, and `N`/`P` walk comments.
The other native review commands remain available. The diff-review sidebar
starts hidden; treeview remains the navigator. Reviews and comments persist
under `treeview-reviews/` in the shared Git directory, separated by worktree,
branch, and comparison. These are diff-review threads, separate from
treeview-magit's branch-local comments.

Reopen a file or use diff-review's refresh command to refresh the comparison.
File-only actions still open ordinary files. Root actions still open Magit.
Set the option to `magit` (the default) to restore the usual diff display.

Run the adapter's disposable-repository/window regression with
`make test-diff-review DIFF_REVIEW_DIR=/path/to/diff-review`.
