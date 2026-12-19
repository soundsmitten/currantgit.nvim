# 0018: Fugitive's rebase keys live under R on the log

## Context

Fugitive maps `ri`, `rf`, `ru`, `rw`, `rm` and `rd` to start a rebase from
the commit under the cursor. CurrantGit's surfaces use `r` for refresh. A
buffer mapping that starts with `r` makes a plain `r` wait for
'timeoutlen' before it refreshes, which is why status maps `rr`, `rs`, `ra`
and `re` only while an operation is in progress (iteration 0034).

## Decision

- The keys are `Ri`, `Rf`, `Ru`, `Rp`, `Rw`, `Rm` and `Rd`, on the log
  surface (`Rp` added in iteration 0042).
  `R` alone does nothing there. On status, `R` stays restore-conflict;
  status has no commit rows.
- Each commit key rebases from the row's exact parent ID (or `--root`),
  never a revision expression typed or rendered.
- They refuse before Git runs when a merge would be flattened (a merge row,
  or `rev-list --merges <parent>..HEAD`), when the commit is not an
  ancestor of HEAD, or when repository buffers have unsaved edits.
- They also refuse with no Neovim server, an operation in progress, a
  shallow boundary commit, or `Rd` on the only commit (iteration 0041).
- `Ru` and `Rp` rebase onto the full ID Git resolves `@{upstream}` or
  `@{push}` to when the key is pressed, and pass on Git's refusal when it
  resolves none. CurrantGit never works out a push destination itself.
- `Rw`, `Rm` and `Rd` set GIT_SEQUENCE_EDITOR for that one command to a
  shim that changes only the todo's first line, and only if it picks the
  row's commit; otherwise it exits 1 and Git starts nothing. The rest of
  the plan is Git's, with `--no-autosquash` so the first line is the
  commit.

## Consequences

- A deliberate difference from Fugitive, documented in
  `:help currantgit-log-rebase`.
- `--rebase-merges` and other options stay on `:Git rebase`.
- Status's Unpushed/Unpulled commit rows (iteration 0043) offer only
  `<CR>`: in status `R` is restore-conflict, so the R keys stay on the log.

## Revisit if

- CurrantGit moves refresh off `r`; then the Fugitive spellings could
  return.
