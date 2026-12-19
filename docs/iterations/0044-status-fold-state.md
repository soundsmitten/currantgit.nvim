# Iteration: closed folds survive a re-render

## Outcome

- Status, the diff view and the branch list keep closed folds closed
  through `r`, actions, and the refresh on return; open folds stay open.
  Folds used to reopen on every render (`foldlevel=99`).
- Inside a closed fold, keys act on the fold's first, visible line.
- Inline `=` diffs fold correctly: their header lines were at level 0,
  which ended the file's and the section's folds at the file row, so `zc`
  on a section did not hide an expanded diff. The expansion now also ends
  the file's fold, so the next file row does not join it.

## Item/action seam

- init.lua: `fold_key` (item ID + status section; hunks by mode, path and
  patch body, since hunk IDs are positions), `closed_fold_keys`,
  `close_folds`, and a BufLeave snapshot in `state.closed_folds` (Lua-side:
  keys can hold a NUL). `cursor_row` feeds `current_item` and
  `current_item_section`.

## Evidence

- Test-first: tests/e2e/fold_state.lua. The 6 fold scenarios all failed on
  the unfixed code: five because the fold reopened, and the inline-diff one
  because its fold could not be closed at all, which exposed the header
  fold bug. Two failed for test reasons along the way: a search reopened a
  fold through 'foldopen', and `zc` on a file row closes the rows' fold,
  not the section. Both were fixed in the tests.
- "a key on a closed fold acts on the visible heading" stages the hidden
  file without `cursor_row` and nothing with it.
- Adversarial pass by an independent reviewing agent:
  tests/e2e/fold_state_edges.lua (18 scenarios), with index, worktree,
  HEAD and refs snapshotted from the driver. Four bugs, all fixed with
  regressions:
  - (pre-existing, the worst) with status in two windows, keys read the
    first window's cursor (`bufwinid`): `s` in the bottom window staged the
    file under the top window's cursor. `surface_window` reads the current
    window; `r` re-renders where you are;
  - folds in other windows on the buffer reopened on a refresh; each
    window is snapshotted and restored;
  - the last hunk's patch carries the diff's trailing blank line, so its
    key changed when it became last, and identical hunk bodies shared a
    key: staging hunk 3 closed hunk 1 instead of 2. Keys trim trailing
    newlines and count twins (`row_keys`);
  - `zc` on a file row folds the run of sibling rows, and the first
    implementation resolved keys to its first row: `2X` offered to take ours
    for the wrong conflict. Keys on such a fold now do nothing.
- `scripts/test`: validate, smoke, help, 305 e2e scenarios OK.

## Drift check

- The action footer still updates on CursorMoved only, so after `zc`
  without moving it can list the hidden row's keys until the cursor moves.
- A fold closed inside another closed fold is not remembered.
