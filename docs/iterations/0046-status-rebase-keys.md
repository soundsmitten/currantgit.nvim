# Iteration: rebase from status commit rows

## Outcome

- The log's rebase keys `Ri Rf Ru Rp Rw Rm Rd` work on status's
  Unpushed/Unpulled commit rows, with the same checks. An Unpulled commit
  is refused ("not in the current branch"). After the rebase, status
  refreshes.

## Key choice (decision 0019)

- The same keys as the log, not new ones: one set to learn.
- The conflict: status `R` is restore-conflict. A buffer-local `Ri` would
  make `R` wait out 'timeoutlen' on every row. So the R keys are mapped
  only while the cursor is on a commit row (CursorMoved); there `R` alone
  is `<Nop>`. On every other row `R` is restore-conflict, immediately.
- Checked against the maintainer's config with it loaded (lazy.nvim,
  VeryLazy fired, status open): no mapping starts with `R` or `r`. `gr*`
  is taken by Neovim's LSP defaults and a References map, which ruled out a
  `gr` prefix. `gp`/`gP` (slice 0045) are also free there.

## Evidence

- Test-first: tests/e2e/status_rebase.lua (5 scenarios), all failing on
  the unfixed code: Rw rewords and status shows it; Rd confirms and drops,
  Ri opens the todo from the row; an Unpulled row is refused; the R keys
  exist only on commit rows and lone `R` there does nothing; during a
  merge `R` on a conflict restores before 'timeoutlen' and Rw refuses.
- Two test bugs, not code bugs: `s:eval` cannot answer while the child
  has a pending `R` (read 'timeoutlen' first), and Ri left a rebase open.
- Adversarial pass: tests/e2e/status_rebase_edges.lua (18 scenarios). One
  bug: `zc`/`zo` fire no CursorMoved, so closing a commit's diff fold
  showed the commit row with no R keys, and `Rw` restored-or-moved then
  reworded the next commit. Fix: `R` is always `status_R`, which re-syncs
  against the row shown and re-feeds itself once (`feedkeys "mi"`).
  Both repros failed on the unfixed code.
- `scripts/test`: validate, smoke, help (44 mappings), 336 e2e scenarios OK.
- Known: visual `R` gives Vim's E21 (no Git runs, as before); the footer
  is stale after `zc`/`zo` until the cursor moves.
