# Iteration: fugitive parity for conflicts (issue 0010, after slice 3)

## Outcome

- `2X`/`3X` on a conflict row take ours or theirs for the whole file
  (`git checkout --ours|--theirs`), after confirming. If that side deleted
  the file, the worktree file is deleted, as fugitive does. The index is
  not touched: the file stays unmerged until `s`, `R` still recreates the
  conflict, and the other count takes the other side. Visual `2X`/`3X` do
  every selected conflict row and name what they skip. Plain `X` on a
  conflict row only points at `2X`/`3X`; other counts do nothing there.
- `re` runs `git rebase --edit-todo`, with the todo opened in a split via
  git_editor. It is mapped only during a rebase that has a todo
  (`rebase-merge/`); the `--apply` backend has none.
- The status header names the merged commit and a rebase's target by a
  ref that points at them: "Merging side", "Rebasing side onto main (1/2)".
  An octopus merge lists every head. With no ref, the short SHA shows as
  before. Cherry-pick and revert keep the SHA.

## Item/action seam

- New actions: `conflict-file.take_ours` (2X), `conflict-file.take_theirs`
  (3X), `operation.edit_todo` (re). `conflict.take_ours`/`take_theirs`
  already belonged to the resolver's region actions; reusing them silently
  replaced those registrations (docs/gotchas.md).
- `operation.read` gains `backend` ("merge"/"apply") and `heads` (every
  line of MERGE_HEAD). `operation.named`, `operation.ref_name` and
  `op.names` carry the header's ref names; `operation.same` is unchanged,
  so naming never makes rr/rs/ra/re refuse.
- `conflict.parse_unmerged` is now public. 2X/3X use it to re-read the
  stages at the key press and refuse if they changed since status was
  drawn.

## Bugs found

- During implementation: a conflict's `stages` table is sparse for
  delete/modify (DU: 1 and 3), and it comes back from `vim.b` as
  `{ a, vim.NIL, c }`. The staleness check refused every DU row until it
  treated `vim.NIL` as missing (docs/gotchas.md).
- Found by the adversarial pass: deleting the file for a side that deleted
  it used a raw unlink, which follows a symlinked parent directory. With
  `d/` replaced by a symlink to a directory outside the repository, `2X` on
  `d/f.txt` deleted the outside file. In the same state, Git's own
  checkout would not write through the symlink. Now every directory
  between the root and the file must lstat as a real directory, or the
  whole batch is refused before anything runs.
- Found by the adversarial pass: an octopus merge was labelled with only
  its first head, while stage 3 is the last head. The header now lists
  every head.

## Evidence

- Test-first: tests/e2e/conflict_parity.lua (11 scenarios). 10 failed on
  the unfixed code; the SHA fallback already passed.
- Adversarial, from an independent context: tests/e2e/conflict_parity_edges.lua.
  - The conflict was resolved outside Neovim before 2X.
  - Visual 2X with one stale row: everything is refused.
  - A glob-named path (`[ab].txt` next to `a.txt`), and `-x y é.txt`.
  - A motion count (`V3jX`) is not read as 3X; 1X and 4X change nothing.
  - Ours/theirs during a rebase match the help text.
  - add/add, binary and submodule conflicts.
  - `re` after the rebase ended outside Neovim.
  - A tag and a branch with the same name.
  - The symlinked parent directory.
  - An octopus merge.
- The three operation tests that expected SHAs in the header now expect ref
  names.
- Contracts checked against Git 2.50.1 before relying on them:
  - `checkout --ours/--theirs` writes only the worktree and errors with
    "does not have our version" when that stage is missing.
  - `git add` on a removed unmerged path stages the deletion.
  - `rebase --edit-todo` works for the default backend, including a
    non-interactive rebase, and refuses `--apply`, merges and cherry-pick
    sequences.
  - `for-each-ref --points-at` peels annotated tags and sorts by refname.
  - Refnames cannot contain spaces (`check-ref-format`).

## Drift check

- Not done:
  - Slice 4 (suggested auto-merge, rerere).
  - Naming cherry-pick/revert commits by subject.
  - Telling the user why 3X is refused on a submodule conflict.
- Known gap: deleting a file leaves an open buffer of it as it was, so a
  later `:w` would recreate it. Checked-out files are reloaded.
- Not tested:
  - `:cd` to another repository while the 2X confirmation is open (the
    root is captured in the closure, as for every other action).
  - Rename/delete and rename/rename conflicts.
  - `re` with `--exec` or `--rebase-merges` todos.
  - Header cost with very many refs.
