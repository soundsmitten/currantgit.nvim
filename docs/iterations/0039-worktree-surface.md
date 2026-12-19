# Iteration: worktree surface (PRD phase 5, worktrees)

## Outcome

- `:Git worktree` with no arguments opens `currantgit://worktrees`, one
  row per worktree from `git worktree list --porcelain -z`: `*` for this
  one, path, short HEAD, `[branch]` / `(detached)` / `(bare)`, and
  `main worktree`, `locked: <reason>`, `prunable: <reason>`.
- `<CR>` opens that worktree's status; `X` removes a clean worktree after
  confirming; `cn` adds one at a prompted path; `r`, `g?`.
- On the branch surface, `cw` checks a local branch out in a new worktree.
- `:Git worktree <anything>` still runs Git unchanged.

## Item/action seam

- New module lua/currantgit/worktrees.lua (arguments, parse, render);
  items are `worktree` with identity `worktree:<path>`.
- New actions `worktree.status`, `worktree.remove`, `worktree.add`,
  `branch.worktree`; context helpers `worktree_status`, `remove_worktree`,
  `add_worktree`. `cw` reuses `ref_unchanged` (docs/decisions/0016).

## Bugs found

- Adversarial pass (independent context), all fixed:
  - `X` on a clean worktree deleted another worktree nested inside it,
    uncommitted files included (Git saw only an ignored directory). `X`
    now refuses when any other worktree is at or under the path.
  - `cn ../-D` reached `git branch` as an option (Git runs
    `git branch --quiet <basename> HEAD` without `--`); a leading "-" in
    the directory name is refused.
  - `cw` on a branch named `HEAD` gave a detached worktree; names are now
    checked with `check-ref-format --branch`.
  - `cw` on a row whose branch was deleted fell through to a same-named
    tag; the ref is re-read first.
  - `git worktree remove` deletes ignored files (`.env`) silently; the
    prompt says so.
- After the pass: `cn ~user/x` would have created a literal `~user`
  directory; refused.

## Evidence

- Test-first: tests/e2e/worktrees.lua (9 scenarios); 8 failed on the
  unfixed code, the escape-hatch one already passed. Plus the `~user`
  scenario, written before its fix.
- tests/e2e/worktrees_edges.lua (19 scenarios, adversarial).
- Git behavior checked on 2.50.1: porcelain -z fields, `worktree add`
  with and without a branch and with `--`, `remove` refusals (dirty,
  locked, main).

## Drift check

- Not done: move, lock/unlock, prune and repair from the surface (use
  `:Git worktree ...`); `--force` removal.
- Not tested: removing the worktree that is Neovim's own cwd from another
  worktree's surface; relative `cn` paths from a subdirectory (they are
  relative to the repository root, as documented).
- Known gap: a small window between the re-list and `git worktree remove`
  (docs/decisions/0016).
