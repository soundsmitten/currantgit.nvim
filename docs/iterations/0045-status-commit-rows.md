# Iteration: = and gp/gP on status commit rows (Fugitive parity)

## Outcome

- `=` on an Unpushed/Unpulled commit row shows `git show` of the commit
  under the row (first-parent diff for a merge) and hides it again. The
  diff is a fold of its row and survives a refresh.
- `gp`/`gP` jump to the [count]th commit of the first Unpushed/Unpulled
  section and open its fold; with no such section they say so.

## Item/action seam

- Action `commit.toggle_diff` (`=`, commit items, status only). Commit
  rows now carry their section ID in `item_sections`, which also keys
  their folds and expansions.
- Expansions are Lua-side, `state.commit_expanded[root]`, keyed by section
  and commit: a commit's diff never changes, so a refresh re-renders them
  without running Git. The hunks are `historical`, so no stage action
  applies.

## Evidence

- Test-first: tests/e2e/status_commits.lua (4 scenarios), all failing on
  the unfixed code. Two failed again after the first implementation:
  `jump_to_commits` was a local defined after `attach_status` and needed a
  forward declaration.
- tests/e2e/status_commits_edges.lua (4): a merge (first parent, no
  combined diff); root, binary, empty and renamed commits; `s`/`u`/`-`/`X`
  and their visual forms on a commit's hunk change nothing (snapshot);
  the same commit in two sections expands in one.
- `scripts/test`: validate, smoke, help (44 mappings), 313 e2e scenarios OK.

## Drift check

- Rebasing from these rows is the next slice (iteration 0046).
