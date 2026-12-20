-- Entry point: `nvim -l tests/e2e/run.lua [name-filter]` (see scripts/e2e).
package.path = vim.env.CURRANTGIT_ROOT .. "/tests/?.lua;" .. package.path

local harness = require("e2e.harness")
local scenarios = {}
for _, file in ipairs({ "e2e.scenarios", "e2e.commit", "e2e.commit_edges", "e2e.operations", "e2e.operations_edges", "e2e.conflict_parity", "e2e.conflict_parity_edges", "e2e.branches", "e2e.branches_edges", "e2e.conflict_suggest", "e2e.conflict_suggest_edges", "e2e.unusual_paths", "e2e.worktrees", "e2e.worktrees_edges", "e2e.rebase_plan", "e2e.rebase_plan_edges", "e2e.rebase_keys", "e2e.rebase_keys_edges", "e2e.rebase_push", "e2e.rebase_push_edges", "e2e.status_tracking", "e2e.status_tracking_edges", "e2e.fold_state", "e2e.fold_state_edges", "e2e.status_commits", "e2e.status_commits_edges", "e2e.status_rebase", "e2e.status_rebase_edges", "e2e.status_gaps", "e2e.status_gaps_edges", "e2e.fold_gaps", "e2e.fold_gaps_edges", "e2e.blank_context", "e2e.blank_context_edges", "e2e.show_counts" }) do
  vim.list_extend(scenarios, require(file))
end
local ok = harness.run(scenarios, arg[1])
os.exit(ok and 0 or 1)
