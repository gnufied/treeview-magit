# Restore responsive scrolling and editing in reviewed Markdown

Keep one `+` in the margin when Markdown Modern joins several added source
lines onto one screen row. Opening, scrolling and editing a reviewed document
should cost close to the same operations with the marker callback bypassed.
The fix belongs in Treeview's Diff Review adapter.

## What reproduced

The live Emacs buffer visiting `docs/plans/DIFF-REVIEW-FILE-VISITS-PLAN.md`
had `markdown-modern-mode`, an active Diff Review owner, and Treeview's marker
callback on both its local pre-redisplay and window-scroll hooks. This was a
read-only inspection. All timings below came from separate terminal processes.

The test used a copy of the reported file in a disposable Git repository.
It was untracked, just as in this checkout, so the review marked all 249
source lines as added. Each run used Emacs 31.1.50 on a 140-column, 40-row
PTY, the real Markdown Modern mode and its two tree-sitter parsers. Each
interaction included post-command hooks and a forced frame redisplay.
The figures below are medians of ten events per operation.

- **Opened through the tree.** A two-line keyboard scroll took 95 ms, a
  wheel event 110 ms, and a one-character edit 44 ms. Ten wheel events
  triggered 20 marker callbacks and 928 position-visibility queries from
  inside them.
- **Same review, marker callback bypassed.** Keyboard and wheel scrolling
  took 1.2 and 1.3 ms, and edits took 4.5 ms. The review, native decorations
  and all 249 source anchors were still present. Opening through the tree
  and completing the first redisplay took 261 ms with the callback active
  and 172 ms with it bypassed (one visit each).
- **Same file contents, different entry points.** Visiting the changed file
  with `find-file` and running the xref arrival hook attached it to the
  existing review. Wheel events again took 110 ms. Visiting an identical
  copy outside the worktree with that tree still visible took 0.8 ms per
  wheel event and made zero marker callbacks. A reviewed 249-line Go control
  also made zero Markdown marker callbacks.

The reproduced regression follows **membership in a Treeview-owned review
in Markdown Modern**. A tree click and an automatic attachment both reach it.
The unrelated Markdown control remained responsive.

## Implementation details

### 1. Remove repeated layout measurements from the scroll path

`treemacs-magit--markdown-mark-positions` requests an up-to-date window end,
collects and sorts the added-line overlays in that interval, and asks
`pos-visible-in-window-p` for each one's screen coordinates. In the local
Emacs source, each such query starts a display iterator at the top of the
window and advances it to the position. A dense hunk pays for the same
preceding rows many times. Both hooks can run this work for one scroll.
Whenever the resulting positions differ, `treemacs-magit--markdown-marks`
also deletes and recreates every visible marker in that window.

Keep the existing hunk decorations as the source of added-line positions.
Prototype **one forward traversal of the visible rows per changed window**.
Start at its actual `window-start`, including starts partway through a
source line. Walk row boundaries using the target window's visual layout
and merge the ordered added-line anchors with those boundaries. Emit the
first eligible anchor in each row. A wrapped continuation with no anchor
adds no marker. Keep the existing offset for an added line preceded by a
multiline removed-text overlay so the `+` lands beside the added text.

Try `vertical-motion` with the explicit window under `save-excursion` in the
PTY fixture. Bound the walk by the visible window and guard against lack of
buffer-position progress on rows occupied by display strings. Check its
output against the current coordinate-based implementation on small fixtures
and benchmark it on the reported file before adopting it. If visual motion
cannot distinguish a row boundary, test reading the displayed row positions
from a completed window layout. Keep expensive per-anchor probes in the test
oracle. A switch to `posn-at-point` would still call the same visibility
primitive in this Emacs.

### 2. Coalesce updates and reuse visible markers

- Let a scroll notification invalidate the affected window. Perform one
  update for the resulting layout. Avoid forcing `window-end` to recompute
  from inside the scroll notification, where Emacs documents it as stale.
- Track each displaying window independently. Recompute when its viewport,
  body width, wrapping, narrowing, or review hunks change. Cover edits,
  Markdown Modern's paragraph reveal/reflow, and the removed-lines toggle.
  Reveal can change display overlays without modifying the buffer text.
  Exercise that case before relying on a modification tick as a cache key.
  Record an empty viewport result too, so a screen with no additions stays cheap.
- Retain marker overlays whose anchors are still visible. Move, add or
  delete only the markers that changed. Preserve the width reservation
  shared with Treeview comment markers. Updating a margin must settle
  without triggering another layout pass on an otherwise idle frame.
- Release window-specific markers when a window changes buffers or closes.
  Clear hooks and cached layout on redecoration, review exit, mode change and
  buffer death. Keep this work local to reviewed Markdown Modern buffers.

### 3. Verify latency and what the user sees

Extend the existing `treemacs-magit-review-reflowed-markdown-markers` coverage
with a real terminal command loop and a dense Markdown review. The existing
test directly invokes the marker helper with simulated soft-break overlays.
Keep its precise row assertions and add an integration fixture that exercises
Markdown Modern's own rendering and the installed hooks.

- Compare plain, explicitly reviewed, automatically attached, and
  callback-bypassed visits to the same text. Include a sparse diff, a viewport
  with no additions, and a reviewed Go file. Exercise first display, repeated
  edits, keyboard scrolling, wheel bursts in both directions, and idle redisplay.
- Verify one marker on a joined row, two when the same anchors occupy separate
  rows in a narrower split, and correct placement after revealing a paragraph.
  Include a partial top row, blank added lines, inline removals, a comment
  marker, resize, and two windows on the same buffer. Check cursor position,
  edit text, and directional scroll progress after full-frame redisplay.
- Count full viewport computations, per-anchor geometry probes, and overlay
  creations/deletions. An unchanged layout should do no marker work. A scroll
  should compute the final layout once and reuse markers in the overlap.
  Use these counts for deterministic regressions.
- For local latency acceptance, repeat paired runs after warm-up and report
  median and p95 for scrolling and editing, plus first-display time separately.
  On the reported fixture, target a median within 5 ms of the callback-bypassed
  review for keyboard, wheel and edit operations. Keep machine-specific timing
  thresholds out of ERT. Run `make test-diff-review`, `make test`, and the
  real-mode PTY fixture. Markdown Modern's `make test-wheel-tty` provides
  complementary wheel coverage if an interaction with its scroll logic surfaces.

## Implementation checklist

- [x] Confirm the live buffer's mode and hooks and isolate the callback cost
  on the reported document with ordinary Markdown and reviewed Go controls.
- [x] Add the dense-review PTY reproduction and capture before/after timings.
- [x] Validate one-pass row grouping against the existing marker positions.
- [x] Coalesce window updates, reuse markers and cover teardown.
- [x] Pass the visual, work-count and latency checks in §3.

## Review checklist

- [ ] Confirm that automatic attachment and explicit tree visits have the
  same latency, including during rapid scrolling and continuous typing.
- [ ] Confirm that joining, wrapping and revealing source lines preserve the
  correct marker count in each split and that review exit removes the markers.
