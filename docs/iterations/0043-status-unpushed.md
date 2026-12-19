# Iteration: Unpushed/Unpulled sections in status (Fugitive parity)

## Outcome

- On a branch, status lists "Unpushed to X" (`X..HEAD`) and "Unpulled from
  X" (`HEAD..X`) for the refs Git resolves for `@{upstream}` and `@{push}`
  (the push target only when it differs), and Fugitive's "Unpushed to *"
  (`HEAD --not --remotes`) when neither resolves but a remote exists. Each
  section is a fold of commit rows, at most 256 (`256+`).
- `<CR>` on a commit row opens the commit (`commit.open`). No other status
  key acts on a commit row; the R rebase keys stay on the log (0018).

## Item/action seam

- lua/currantgit/tracking.lua (pure): `ranges`, `command`, `section`.
  Commit rows are the log's `commit` items (`log.parse`); headings are
  `section` nodes `status:section:<unpushed|unpulled>:<ref|*>`.
- init.lua `load_commit_sections` runs between the operation lookup and
  the render; `parsed.commit_sections` keeps re-renders consistent.

## Evidence

- Test-first: tests/e2e/status_tracking.lua (6 scenarios), 5 failing on the
  unfixed code (the sixth is a negative check). One failed first for a test
  reason (the fixture directory name, shown in the header, contained
  "Unpulled") and was fixed in the test.
- Adversarial pass by an independent reviewing agent:
  tests/e2e/status_tracking_edges.lua (16 scenarios). Every status key and
  visual key on commit rows and headings, against a full repository
  snapshot; option-like, HEAD-like and unicode ref names shadowed by tags
  and branches; hostile subjects; the 256 cap; unborn, detached, merge and
  rebase in progress; upstream on `.`; pruned upstream; refresh; 20,000
  remote refs; nested folds. Section contents are checked against `git log`
  ranges computed separately. No integrity bugs.
- One finding fixed: with no upstream every status render logged two
  failed `rev-parse` commands in `:GitActivity`. Now a `for-each-ref`
  that always succeeds gates them (docs/gotchas.md). Regression scenario
  "no upstream, or detached, logs no failed command" fails on the ungated
  code.
- `scripts/test`: validate, smoke, help, 280 e2e scenarios OK.

## Drift check

- Not done: rebase keys and `=` (inline commit diff) on status commit rows;
  Fugitive's `gp`/`gP` jumps.
- Pre-existing, not changed: a refresh reopens every closed status fold
  (`set_buffer` sets foldlevel=99).
