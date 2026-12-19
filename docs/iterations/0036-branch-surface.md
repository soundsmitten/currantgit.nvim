# Iteration: branch surface (PRD phase 5, branches)

## Outcome

- `:Git branch` with no arguments opens `currantgit://branches`: local and
  remote-tracking branches from one `git for-each-ref`, in foldable
  `Local (n)` / `Remote (n)` sections. Rows read like `git branch -vv`:
  `*` current, `+` checked out in another worktree, short commit,
  `[upstream: ahead/behind|gone]`, subject.
- `<CR>` opens the branch's log; `coo` switches (a remote row creates its
  tracking branch); `X` deletes after confirming, with a second
  confirmation for an unmerged branch; `cb` creates a branch at the row;
  `=` folds; `r` refreshes keeping the cursor on its branch; `g?` help.
- `:Git branch <anything>` still runs Git unchanged.

## Item/action seam

- New module lua/currantgit/branches.lua (arguments, parse, render). Items
  are `local-branch` / `remote-branch` with identity `branch:<refname>`.
- New actions: `branch.log`, `branch.switch` (coo), `branch.delete` (X),
  `branch.create` (cb). New context helpers: `ref_unchanged`,
  `switch_branch`, `delete_branch`, `create_branch`, and
  `repository_buffers` for the unsaved-buffer guard.
- docs/decisions/0016: branch actions act on what the row shows.

## Bugs found

- During implementation: `git branch` expands `@{-N}` in a new name
  (`@{-1}x` → `mainx`); `cb` now refuses names Git would rewrite.
- Adversarial pass (independent context), all fixed:
  - `coo` on a local branch named `--orphan=evil` (creatable with
    update-ref) ran `git switch --no-guess --orphan=evil`, emptying the
    index and work tree. Dash-named local branches are now refused.
  - `X` on a branch named `-D` ran `git branch -d -D`; now `-- <name>`.
  - The unsaved-buffer guard missed modified buffers whose file is not on
    disk (fs_realpath is nil); it resolves the nearest existing parent.
  - `coo` on `refs/remotes/a/b/feat` (remote `a/b`) created `b/feat`; the
    local name is now derived from the longest remote prefix.
  - A plain ref ending in `/HEAD` was hidden as if it were origin/HEAD;
    the filter now uses `%(symref)`.
  - `cb` started from a moved branch's new tip; it now re-reads first.
  - `coo` was offered on a branch checked out in another worktree (Git
    refused); it is no longer offered.

## Evidence

- Test-first: tests/e2e/branches.lua (15 scenarios); the first 12 failed
  on the unfixed code, the escape-hatch one already passed. The
  `@{-1}x` assertion was checked to fail with its guard disabled.
- tests/e2e/branches_edges.lua (20 scenarios, adversarial): dash names,
  tag/remote/path name collisions, unicode/slash/@ names, slash remotes,
  linked worktrees, detached/unborn/empty/bare repositories, moves during
  the force prompt, `:cd` while a prompt is open, conflicting local
  changes, gone upstreams, 2,000 branches, closed folds and counts,
  control characters in subjects.
- Git contracts checked on 2.50.1: for-each-ref field output (`%(HEAD)`,
  `%(worktreepath)`, `%(upstream:track,nobracket)` incl. "gone", subject
  joining), `branch -d` messages and refusals (worktree, unmerged),
  `switch --track`, `--no-guess`, `check-ref-format --branch`.

## Drift check

- Not done: rename, set-upstream, push/fetch, remote branch deletion,
  visual-mode actions, a link from the status header.
- Known gap: after a switch, a buffer of a file missing on the target is
  left as it was; a later `:w` recreates it as untracked.
- Known gap: a small race between the ref re-read and `git branch`
  (docs/decisions/0016).
- Not tested: real async picker plugins (a stub `vim.ui.select` was used),
  submodules.
