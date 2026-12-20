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
  buffer, in the diff view, the branch list and the worktree list (and in
  Select mode in status and the log). All of these now share one
  `visual_R(buffer)` map for `x` and `s` that leaves the mode and says what
  the R keys do.
- Test first: `tests/e2e/fold_gaps.lua`, 6 scenarios, all 6 failing before
  the fix (body fold lost by one row; E21). One older edge test
  (`status_gaps_edges`, two windows) asserted the old limit, that the body
  came back open; it now expects the body closed as well.
