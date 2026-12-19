# Iteration: rebase plan in status (PRD phase 5, rebase plans)

## Outcome

- While a merge-backend rebase is in progress, status shows a foldable
  `Rebase plan (N done, M to do)` section under the operation line: the
  done steps (`here` marks the last, where Git stopped) and the todo.
- `<CR>` on a step with a commit opens that commit (`rebase.step.open`).
- `re` (edit the todo, iteration 0034) and `r` show the edited plan.

## Item/action seam

- operation.lua: `steps(text)` and `plan(git_dir)`, pure file reads;
  `read()` puts the plan on a merge-backend rebase as `op.plan`.
- Status rows are `rebase-step` items; the heading is a `section` node,
  `status:section:rebase-plan`, so folds work like the Changes sections.

## Evidence

- Test-first: tests/e2e/rebase_plan.lua (6 scenarios), all failing on the
  unfixed code. Two failed for test reasons first (literal `s:search`, a
  fixture without a conflict) and were fixed before the implementation.
- Git behavior checked on 2.50.1: `done`/`git-rebase-todo` format while
  stopped at `edit` with exec, break and update-ref; Git writes full
  command names back even with `rebase.abbreviateCommands`; the subject
  comment stays `#` under `core.commentChar=;`.
- The harness's `s:git` takes `env` (for a fixture's sequence editor).

## Bugs found

- Adversarial pass (independent context, tests/e2e/rebase_plan_edges.lua,
  18 scenarios). Fixed by the reviewer:
  - a short SHA without a subject put a highlight past the end of the line
    and broke the status buffer;
  - `pick <sha>~1` was read as `<sha>`: a todo's commit is the whole word,
    and only an all-hex word is opened;
  - `merge -C <sha>` (--rebase-merges) showed the full SHA and opened
    nothing;
  - `git show <sha>` failed when a file has that name; `--` now follows;
  - a subject without `#` lost its first character.
- Fixed after the pass: a letter as `core.commentChar` made a comment a
  step. Status now reads core.commentChar/commentString through the
  executor and parses the plan again with it.

## Drift check

- Not done: starting a rebase from a commit row (Fugitive's `ri`, `rf`,
  `rw`, `rm`, `rd`). `r` is refresh here, and a mapping starting with `r`
  outside an operation would make it wait for 'timeoutlen'; this needs
  its own decision.
- `--apply` rebases keep no todo and show no plan.
- Known: an inline diff's header lines have no fold level of their own
  (also without a rebase); `rr` checks the step number, not the plan, so
  a todo edited elsewhere at the same step is not refused.
