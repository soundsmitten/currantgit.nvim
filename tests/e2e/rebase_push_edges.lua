-- Adversarial pass over Rp (tests/e2e/rebase_push.lua) and the Ru path it
-- now shares: the push.default modes and triangular settings Git uses to
-- name @{push}, push targets that do not exist here, names that shadow the
-- remote-tracking ref, and repository states where a rebase must not start.
-- Remotes are faked with remote-tracking refs; nothing is fetched. Every Git
-- fact is read back with the driver's own git.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end
local function has_message(s, text) return messages(s):find(text, 1, true) ~= nil end
local function full(s, rev) return s:git({ "rev-parse", rev }) end
local function subjects(s, rev) return s:git({ "log", "--format=%s", rev or "HEAD" }) end
local function git_path(s, name)
  local path = s:git({ "rev-parse", "--git-path", name })
  if not path:match("^/") then path = s.dir .. "/" .. path end
  return path
end
local function rebasing(s) return vim.uv.fs_stat(git_path(s, "rebase-merge")) ~= nil end
-- Every ref but the current branch, which a finished rebase may move.
local function other_refs(s)
  local branch = s:git({ "symbolic-ref", "-q", "HEAD" }, { allow_failure = true })
  local lines = {}
  for line in s:git({ "for-each-ref", "--format=%(refname) %(objectname)" }):gmatch("[^\n]+") do
    if line:match("^%S+") ~= branch then lines[#lines + 1] = line end
  end
  return table.concat(lines, "\n")
end

local function wait_for_editor(s, filetype, name)
  s:wait(name .. " buffer", function()
    return s:eval("vim.bo.filetype") == filetype and s:eval("vim.fn.expand('%:t')") == name
  end)
  s:wait("normal mode in the editor buffer", function() return s:mode().mode == "n" end)
end

local function commit(s, path, text, subject)
  s:write(path, text)
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", subject })
end

local function commits(s, n)
  for i = 1, n or 4 do commit(s, "f" .. i .. ".txt", i .. "\n", "c" .. i) end
end

local function remote(s, name)
  s:git({ "config", "remote." .. name .. ".url", s.dir .. "/" .. name .. ".git" })
  s:git({ "config", "remote." .. name .. ".fetch", "+refs/heads/*:refs/remotes/" .. name .. "/*" })
end

-- c1..c4 on main. origin/main (upstream) at c1, fork/main at c3,
-- remote.pushDefault=fork. push.default is left to each scenario.
local function triangular(s, push_default)
  commits(s)
  remote(s, "origin")
  remote(s, "fork")
  s:git({ "update-ref", "refs/remotes/origin/main", "HEAD~3" })
  s:git({ "update-ref", "refs/remotes/fork/main", "HEAD~1" })
  s:git({ "config", "branch.main.remote", "origin" })
  s:git({ "config", "branch.main.merge", "refs/heads/main" })
  s:git({ "config", "remote.pushDefault", "fork" })
  if push_default then s:git({ "config", "push.default", push_default }) end
end

local function open_log(s)
  s:keys(":Git log<CR>")
  s:wait("log", function() return s:eval("vim.b.currantgit_title") == "log" end)
  s:settle()
end

local function todo_picks(s)
  local picks = {}
  for _, line in ipairs(s:lines()) do
    local subject = line:match("^pick %x+ (.*)$")
    if subject then subject = subject:gsub("^# ", "") end
    if subject then picks[#picks + 1] = subject end
  end
  return table.concat(picks, " ")
end

-- Presses key, waits for the todo, checks its picks, accepts it, and
-- proves the branch now sits on `onto` with no other ref moved.
local function rebases_onto(s, key, onto, picks)
  local refs = other_refs(s)
  open_log(s)
  s:keys(key)
  wait_for_editor(s, "gitrebase", "git-rebase-todo")
  equal(todo_picks(s), picks, key .. "'s todo")
  s:keys(":wq<CR>")
  s:wait("rebase finished", function() return not rebasing(s) end)
  s:settle()
  local _, code = s:git({ "merge-base", "--is-ancestor", onto, "HEAD" }, { allow_failure = true })
  equal(code, 0, "HEAD is on " .. onto)
  equal(other_refs(s), refs, "no other ref moved")
end

-- Waits for a refusal, then proves nothing moved.
local function refused(s, key, text)
  local head, refs = full(s, "HEAD"), other_refs(s)
  open_log(s)
  s:keys(key)
  s:wait("refusal: " .. text, function() return has_message(s, text) end)
  s:settle()
  expect(has_message(s, "not rebasing"), "CurrantGit's refusal, not Git's:\n%s", messages(s))
  expect(not rebasing(s), "no rebase started")
  equal(full(s, "HEAD"), head, "HEAD unchanged")
  equal(other_refs(s), refs, "no ref changed")
  expect(s:eval("vim.fn.expand('%:t')") ~= "git-rebase-todo", "no todo opened")
end

return {
  {
    -- branch.<name>.pushRemote beats remote.pushDefault (git help config).
    name = "rebase push edges: branch.pushRemote wins over remote.pushDefault",
    fixture = function(s)
      triangular(s, "current")
      remote(s, "mirror")
      s:git({ "update-ref", "refs/remotes/mirror/main", "HEAD~2" })
      s:git({ "config", "branch.main.pushRemote", "mirror" })
    end,
    run = function(s)
      equal(s:git({ "rev-parse", "--symbolic-full-name", "@{push}" }), "refs/remotes/mirror/main", "fixture")
      rebases_onto(s, "Rp", full(s, "mirror/main"), "c3 c4")
    end,
  },
  {
    -- 'simple' (the default) refuses a triangular push; Git says so.
    name = "rebase push edges: push.default=simple in a triangular workflow is refused with Git's reason",
    fixture = function(s) triangular(s) end,
    run = function(s) refused(s, "Rp", "cannot resolve 'simple' push") end,
  },
  {
    name = "rebase push edges: push.default=nothing is refused with Git's reason",
    fixture = function(s) triangular(s, "nothing") end,
    run = function(s) refused(s, "Rp", "push.default is 'nothing'") end,
  },
  {
    -- Git names @{push} as @{upstream} for push.default=upstream even with
    -- remote.pushDefault set (docs/gotchas.md). Rp follows Git, not a guess.
    name = "rebase push edges: push.default=upstream with pushDefault follows Git's @{push}",
    fixture = function(s) triangular(s, "upstream") end,
    run = function(s)
      equal(s:git({ "rev-parse", "--symbolic-full-name", "@{push}" }), "refs/remotes/origin/main", "Git's answer")
      rebases_onto(s, "Rp", full(s, "origin/main"), "c2 c3 c4")
    end,
  },
  {
    name = "rebase push edges: push.default=matching rebases onto the same-named branch on the push remote",
    fixture = function(s) triangular(s, "matching") end,
    run = function(s) rebases_onto(s, "Rp", full(s, "fork/main"), "c4") end,
  },
  {
    -- Without a remote-tracking ref Git only says "ambiguous argument".
    name = "rebase push edges: a push target never fetched is refused, and no ref is created",
    fixture = function(s)
      triangular(s, "current")
      s:git({ "update-ref", "-d", "refs/remotes/fork/main" })
    end,
    run = function(s)
      refused(s, "Rp", "does not exist here (never fetched, or pruned)")
      local _, code = s:git({ "rev-parse", "--verify", "-q", "refs/remotes/fork/main" }, { allow_failure = true })
      expect(code ~= 0, "fork/main still absent")
    end,
  },
  {
    name = "rebase push edges: Rp and Ru on a detached HEAD are refused",
    fixture = function(s)
      triangular(s, "current")
      s:git({ "checkout", "-q", "--detach" })
    end,
    run = function(s)
      refused(s, "Rp", "HEAD does not point to a branch")
      s:keys(":messages clear<CR>")
      refused(s, "Ru", "HEAD does not point to a branch")
    end,
  },
  {
    -- `fork/main` alone is ambiguous here (gitrevisions: refs/tags and
    -- refs/heads come before refs/remotes); the rebase must use the
    -- remote-tracking ref Git named.
    name = "rebase push edges: a local branch and a tag named like the push ref do not change the target",
    fixture = function(s)
      triangular(s, "current")
      s:git({ "branch", "fork/main", "HEAD~3" })
      s:git({ "tag", "fork/main", "HEAD~2" })
    end,
    run = function(s)
      expect(full(s, "fork/main") ~= full(s, "refs/remotes/fork/main"), "fixture: the short name is shadowed")
      rebases_onto(s, "Rp", full(s, "refs/remotes/fork/main"), "c4")
      equal(full(s, "HEAD~1"), full(s, "refs/remotes/fork/main"), "replayed onto the remote-tracking ref")
    end,
  },
  {
    -- Same for @{upstream} when it names a local branch.
    name = "rebase push edges: Ru onto a local upstream branch shadowed by a tag uses the branch",
    fixture = function(s)
      commits(s)
      s:git({ "branch", "base", "HEAD~2" })
      s:git({ "branch", "--set-upstream-to=base" })
      s:git({ "tag", "base", "HEAD~3" })
    end,
    run = function(s)
      rebases_onto(s, "Ru", full(s, "refs/heads/base"), "c3 c4")
      equal(full(s, "HEAD~2"), full(s, "refs/heads/base"), "replayed onto the branch, not the tag")
    end,
  },
  {
    -- In a triangular workflow Ru and Rp name different commits.
    name = "rebase push edges: Ru still rebases onto the upstream in a triangular workflow",
    fixture = function(s) triangular(s, "current") end,
    run = function(s) rebases_onto(s, "Ru", full(s, "origin/main"), "c2 c3 c4") end,
  },
  {
    name = "rebase push edges: a merge in @{push}..HEAD is refused",
    fixture = function(s)
      triangular(s, "current")
      s:git({ "checkout", "-q", "-b", "side", "HEAD~1" })
      commit(s, "s.txt", "s\n", "side")
      s:git({ "checkout", "-q", "main" })
      s:git({ "merge", "-q", "--no-edit", "side" })
    end,
    run = function(s) refused(s, "Rp", "merge commit") end,
  },
  {
    -- A merge below @{push} is not replayed, so it is not in the way.
    name = "rebase push edges: a merge below @{push} does not block Rp",
    fixture = function(s)
      commits(s, 2)
      s:git({ "checkout", "-q", "-b", "side", "HEAD~1" })
      commit(s, "s.txt", "s\n", "side")
      s:git({ "checkout", "-q", "main" })
      s:git({ "merge", "-q", "--no-edit", "side" })
      commit(s, "f3.txt", "3\n", "c3")
      remote(s, "origin")
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD~1" })
      s:git({ "config", "branch.main.remote", "origin" })
      s:git({ "config", "branch.main.merge", "refs/heads/main" })
    end,
    run = function(s)
      local merge = full(s, "HEAD~1")
      rebases_onto(s, "Rp", full(s, "origin/main"), "c3")
      equal(full(s, "HEAD~1"), merge, "the merge is kept as it was")
    end,
  },
  {
    -- Nothing to replay: Git's todo is a noop, and HEAD stays.
    name = "rebase push edges: HEAD already at @{push} opens a noop todo and changes nothing",
    fixture = function(s)
      triangular(s, "current")
      s:git({ "update-ref", "refs/remotes/fork/main", "HEAD" })
    end,
    run = function(s)
      local head = full(s, "HEAD")
      rebases_onto(s, "Rp", head, "")
      equal(full(s, "HEAD"), head, "HEAD unchanged")
    end,
  },
  {
    -- `git rebase -i @{push}` from behind fast-forwards to it: Git's (and
    -- Fugitive's) behavior, kept.
    name = "rebase push edges: HEAD behind @{push} fast-forwards to it, as git rebase does",
    fixture = function(s)
      triangular(s, "current")
      s:git({ "update-ref", "refs/remotes/fork/main", "HEAD" })
      s:git({ "reset", "-q", "--hard", "HEAD~2" })
    end,
    run = function(s)
      rebases_onto(s, "Rp", full(s, "fork/main"), "")
      equal(full(s, "HEAD"), full(s, "fork/main"), "fast-forwarded")
      equal(s:read("f4.txt"), "4\n", "worktree followed")
    end,
  },
  {
    -- Diverged: the local commit is replayed onto the push target's tip.
    name = "rebase push edges: a diverged @{push} gets the local commits replayed on top",
    fixture = function(s)
      triangular(s, "current")
      s:git({ "checkout", "-q", "-b", "remote-side", "HEAD~1" })
      commit(s, "r.txt", "r\n", "pushed from elsewhere")
      s:git({ "update-ref", "refs/remotes/fork/main", "HEAD" })
      s:git({ "checkout", "-q", "main" })
      s:git({ "branch", "-q", "-D", "remote-side" })
    end,
    run = function(s)
      rebases_onto(s, "Rp", full(s, "fork/main"), "c4")
      equal(subjects(s), "c4\npushed from elsewhere\nc3\nc2\nc1", "c4 on top of the push target")
    end,
  },
  {
    name = "rebase push edges: a push target that is not a commit is refused",
    fixture = function(s)
      triangular(s, "current")
      local blob = s:git({ "rev-parse", "HEAD:f1.txt" })
      s:git({ "update-ref", "--no-deref", "refs/remotes/fork/main", blob })
    end,
    run = function(s) refused(s, "Rp", "is not a commit") end,
  },
  {
    name = "rebase push edges: a merge in progress is refused before @{push} is read",
    fixture = function(s)
      triangular(s, "current")
      s:git({ "checkout", "-q", "-b", "side", "HEAD~2" })
      commit(s, "s.txt", "s\n", "side")
      s:git({ "checkout", "-q", "main" })
      s:git({ "merge", "-q", "--no-commit", "-s", "ours", "side" })
    end,
    run = function(s)
      refused(s, "Rp", "in progress")
      expect(vim.uv.fs_stat(git_path(s, "MERGE_HEAD")), "the merge is still in progress")
    end,
  },
  {
    name = "rebase push edges: unsaved edits in a repository buffer are refused",
    fixture = function(s) triangular(s, "current") end,
    run = function(s)
      s:keys(":edit f1.txt<CR>")
      s:wait("f1.txt open", function() return s:eval("vim.fn.expand('%:t')") == "f1.txt" end)
      s:keys("ccedited<Esc>")
      refused(s, "Rp", "unsaved changes")
      equal(s:read("f1.txt"), "1\n", "file on disk untouched")
    end,
  },
  {
    -- Git refuses before the todo; its reason must reach the user.
    name = "rebase push edges: a dirty worktree is refused by Git and the change is kept",
    fixture = function(s) triangular(s, "current") end,
    run = function(s)
      local head, refs = full(s, "HEAD"), other_refs(s)
      s:write("f1.txt", "dirty\n")
      open_log(s)
      s:keys("Rp")
      s:wait("Git's refusal", function() return has_message(s, "unstaged changes") end)
      s:settle()
      expect(not rebasing(s), "no rebase started")
      equal(full(s, "HEAD"), head, "HEAD unchanged")
      equal(other_refs(s), refs, "no ref changed")
      equal(s:read("f1.txt"), "dirty\n", "the change kept")
    end,
  },
  {
    -- An emptied todo is Git's way to cancel.
    name = "rebase push edges: emptying Rp's todo cancels the rebase",
    fixture = function(s) triangular(s, "current") end,
    run = function(s)
      local head, refs = full(s, "HEAD"), other_refs(s)
      open_log(s)
      s:keys("Rp")
      wait_for_editor(s, "gitrebase", "git-rebase-todo")
      s:keys("ggdG:wq<CR>")
      s:wait("Git's message", function() return has_message(s, "nothing to do") end)
      s:settle()
      expect(not rebasing(s), "no rebase left")
      equal(full(s, "HEAD"), head, "HEAD unchanged")
      equal(other_refs(s), refs, "no ref changed")
    end,
  },
  {
    -- After `fetch --prune` the upstream's tracking ref is gone but the
    -- config stays; Git only says "ambiguous argument".
    name = "rebase push edges: Ru with a pruned upstream is refused",
    fixture = function(s)
      triangular(s, "current")
      s:git({ "update-ref", "-d", "refs/remotes/origin/main" })
    end,
    run = function(s) refused(s, "Ru", "does not exist here (never fetched, or pruned)") end,
  },
  {
    name = "rebase push edges: Rp with an upstream but no push remote falls back to it, as Git does",
    fixture = function(s)
      commits(s)
      remote(s, "origin")
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD~2" })
      s:git({ "config", "branch.main.remote", "origin" })
      s:git({ "config", "branch.main.merge", "refs/heads/main" })
    end,
    run = function(s)
      equal(s:git({ "rev-parse", "--symbolic-full-name", "@{push}" }), "refs/remotes/origin/main", "Git's answer")
      rebases_onto(s, "Rp", full(s, "origin/main"), "c3 c4")
    end,
  },
}
