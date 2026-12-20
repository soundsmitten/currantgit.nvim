# 0048: hunk body folds and Visual/Select R everywhere

Slice: the two gaps iteration 0047 left open.

- A hunk's body (its lines below the `@@` row) is a fold with no marker:
  the diff parser gives the `@@` row `>1` and the body plain `2`, so Vim
  starts a level-2 fold on the first body line (`:help fold-expr`). The
  fold memory only looked at `>N` starts, and the body's first row has the
  hunk's own key, so a closed body was either forgotten or confused with
  its hunk. A fold now also starts on a row whose plain level is deeper
  than the row above's, and such a fold's key is its row's key plus
  `\0inner`. Closing both the body and then the hunk is remembered as
  both.
- `R` in Visual or Select mode was Vim's replace, E21 on a read-only
  buffer, in the diff view, the branch list, the worktree list and the activity
  view (and in
  Select mode in status and the log). All of these now share one
  `visual_R(buffer)` map for `x` and `s` that leaves the mode and says what
  the R keys do.
- Test first: `tests/e2e/fold_gaps.lua`, 6 scenarios, all 6 failing before
  the fix (body fold lost by one row; E21). One older edge test
  (`status_gaps_edges`, two windows) asserted the old limit, that the body
  came back open; it now expects the body closed as well.

Adversarial pass (`tests/e2e/fold_gaps_edges.lua`, 7 scenarios):

- Bug: with `diff.suppressBlankEmpty=true` a blank context line is empty
  and level 0, so a hunk's body is cut into pieces, each a fold starting
  on a row of the same hunk, all with the same `\0inner` key. Closing the
  first piece closed every piece after a render. Only a row's first
  unmarked fold now gets the key (`fold_starts`). The hunk's own fold
  still ends at the first blank line (docs/gotchas.md): not fixed here.
- Held up: body folds in a status commit diff (`=` on a commit row),
  in the second file of `:Git diff`, after staging the hunk above in a
  status inline diff, and nested in a closed file and section; a closed
  run of file rows in status (a plain level-2 run under its section) is
  now remembered by its first row and comes back over the same rows;
  Select `R` leaves the per-row normal `R` and `Ri`.. maps alone and is
  buffer-local. The 600-hunk timing test is unchanged (about 1.1 s per r,
  open or after zM, on main and on this branch).
