# Iteration: rebase keys on the log (Fugitive's r* under R)

## Outcome

- On `:Git log`, `Ri`, `Rf`, `Ru`, `Rw`, `Rm`, `Rd` start an interactive,
  autosquash, upstream, reword, edit or drop rebase from the commit row.
  `R` alone does nothing. The user chose the R prefix over `r`, which is
  refresh (docs/decisions/0018).

## Item/action seam

- Actions `rebase.interactive`, `rebase.autosquash`, `rebase.upstream`,
  `rebase.reword`, `rebase.edit`, `rebase.drop`; context `rebase_from`.
- `execute` takes `sequence_editor` for one command; the todo edit is
  lua/currantgit/git_sequence_shim.lua (`git_editor.sequence`), which
  changes only the first step and only if it picks the row's commit.

## Bugs found

- Adversarial pass (tests/e2e/rebase_keys_edges.lua, 22 scenarios), all
  fixed by the reviewer:
  - a short ID that is also a branch name made Git reword or drop the
    wrong commit, even in a todo Git wrote; Git now runs with
    `core.abbrev=no` and the shim writes the full ID;
  - with no `v:servername`, Git's editor was `false` and the rebase was
    left stopped halfway; refused;
  - a merge in progress with a clean index was silently discarded;
    refused while any operation is in progress;
  - `Rd` on the only commit left an empty, message-less commit; refused;
  - a shallow clone's boundary commit was rebased with `--root`, cutting
    the branch off its history; refused;
  - `R` alone fell through to Replace mode (E21); mapped to <Nop>.
- After the pass: `Rd` re-checks the commit after its prompt; the success
  message is Git's "Successfully rebased"/"Stopped at" line, not a ref
  name; no doubled prefix.

## Evidence

- Test-first: tests/e2e/rebase_keys.lua (8 scenarios), all failing on the
  unfixed code; one failed for a test reason (a merge blocked the later
  case) and was fixed in the test.
- Git behavior checked on 2.50.1: `<root>^` is an invalid upstream; a
  failing sequence editor leaves no rebase; abbreviated todo commands.

## Drift check

- Not done: Fugitive's `rp` (rebase onto the push target) and `ri` from
  status (status has no commit rows).
- Ri/Ru todos still show Git's short IDs, as in a terminal.
