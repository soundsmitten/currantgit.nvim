-- The branch surface (docs/iterations/0036): `:Git branch` lists local and
-- remote-tracking branches; <CR> opens a branch's log, coo switches to it,
-- X deletes it and cb creates one from it. Every verdict reads real Git.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end
local function has_message(s, text) return messages(s):find(text, 1, true) ~= nil end
local function short(s, rev) return s:git({ "rev-parse", "--short=7", rev }) end
local function head_ref(s) return s:git({ "symbolic-ref", "-q", "HEAD" }, { allow_failure = true }) end
local function exists(s, ref)
  local _, code = s:git({ "rev-parse", "--verify", "-q", ref }, { allow_failure = true })
  return code == 0
end

local function find_line(s, pattern)
  for _, line in ipairs(s:lines()) do
    if line:match(pattern) then return line end
  end
end

local function answer(s, choice)
  s:wait("confirmation prompt", function() return s:mode().mode == "c" end)
  s:keys(choice .. "<CR>")
end

-- main (two commits), side (merged: points at main~1), topic (one commit
-- of its own, unmerged), and an origin with main and feat.
local function repo(s)
  s:write("f.txt", "one\n")
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "base" })
  s:git({ "branch", "side" })
  s:write("f.txt", "two\n")
  s:git({ "commit", "-q", "-am", "main second" })
  s:git({ "checkout", "-q", "-b", "topic" })
  s:write("t.txt", "topic\n")
  s:git({ "add", "t.txt" })
  s:git({ "commit", "-q", "-m", "topic work" })
  s:git({ "checkout", "-q", "main" })
  local origin = s.dir .. "-origin"
  vim.fn.mkdir(origin, "p")
  s:git({ "init", "-q", "--bare", origin })
  s:git({ "remote", "add", "origin", origin })
  s:git({ "push", "-q", "origin", "main", "topic:feat" })
  s:git({ "remote", "set-head", "origin", "main" })
  s:git({ "branch", "-q", "--set-upstream-to=origin/main", "main" })
  s:write("f.txt", "three\n")
  s:git({ "commit", "-q", "-am", "main ahead" })
end

local function open_branches(s)
  s:keys(":Git branch<CR>")
  s:wait("branch surface", function()
    return s:eval("vim.b.currantgit_title") == "branches" and find_line(s, "^Local") ~= nil
  end)
end

-- Puts the cursor on the row of `name` (a local or remote-tracking name as
-- the row shows it).
local function on_branch(s, name)
  s:search(" " .. name .. " ")
end

return {
  {
    name = "branches: :Git branch lists local and remote branches with upstream state",
    fixture = repo,
    run = function(s)
      s:git({ "worktree", "add", "-q", s.dir .. "-wt", "side" })
      open_branches(s)
      equal(s:eval("vim.bo.filetype"), "currantgit", "a CurrantGit surface")
      expect(find_line(s, "^Local %(3%)$"), "Local heading with its count")
      expect(find_line(s, "^Remote %(2%)$"), "Remote heading with its count (origin/HEAD is not a branch)")
      local main = find_line(s, "^%* main ")
      expect(main, "current branch marked with *")
      expect(main:find(short(s, "main"), 1, true), "main row shows its commit")
      expect(main:find("[origin/main: ahead 1]", 1, true), "main row shows its upstream and how far ahead")
      expect(main:find("main ahead", 1, true), "main row shows its subject")
      expect(find_line(s, "^%+ side "), "a branch checked out in another worktree is marked with +")
      expect(find_line(s, "^  topic "), "a plain branch has no marker")
      expect(find_line(s, "^  origin/feat "), "remote-tracking branches are listed")
      expect(not find_line(s, "origin/HEAD"), "origin/HEAD is not listed")
      s:keys("gg")
      s:search("Local (3)")
      s:keys("zc")
      s:wait("Local section folds", function() return s:eval("vim.fn.foldclosed('.')") ~= -1 end)
    end,
  },
  {
    name = "branches: <CR> opens the branch's log",
    fixture = repo,
    run = function(s)
      open_branches(s)
      on_branch(s, "topic")
      s:keys("<CR>")
      s:wait("log of topic", function()
        return s:eval("vim.b.currantgit_title") == "log" and (s:lines()[2] or ""):find("topic work", 1, true) ~= nil
      end)
      expect(s:lines()[2]:sub(1, 8) == s:git({ "rev-parse", "--short=8", "topic" }), "first commit is topic's tip")
    end,
  },
  {
    name = "branches: coo switches to a local branch and reloads open files",
    fixture = repo,
    run = function(s)
      s:keys(":edit f.txt<CR>")
      s:wait("f.txt open", function() return s:eval("vim.fn.expand('%:t')") == "f.txt" end)
      open_branches(s)
      on_branch(s, "side")
      s:keys("coo")
      s:wait("switched to side", function() return head_ref(s) == "refs/heads/side" end)
      s:wait("list re-rendered", function() return find_line(s, "^%* side ") ~= nil end)
      s:settle()
      local text = s:eval([[(function()
        local buffer = vim.fn.bufnr(vim.fn.getcwd() .. '/f.txt')
        return table.concat(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), '\n')
      end)()]])
      equal(text, "one", "the open f.txt shows side's content")
    end,
  },
  {
    name = "branches: coo refuses while a repository buffer has unsaved edits",
    fixture = repo,
    run = function(s)
      s:keys(":edit f.txt<CR>")
      s:wait("f.txt open", function() return s:eval("vim.fn.expand('%:t')") == "f.txt" end)
      s:keys("ccedited<Esc>")
      open_branches(s)
      on_branch(s, "side")
      s:keys("coo")
      s:wait("refusal", function() return has_message(s, "unsaved changes") end)
      s:settle()
      equal(head_ref(s), "refs/heads/main", "still on main")
    end,
  },
  {
    name = "branches: coo on a remote branch creates a local tracking branch",
    fixture = repo,
    run = function(s)
      open_branches(s)
      on_branch(s, "origin/feat")
      s:keys("coo")
      s:wait("switched to feat", function() return head_ref(s) == "refs/heads/feat" end)
      equal(s:git({ "rev-parse", "--abbrev-ref", "feat@{upstream}" }), "origin/feat", "feat tracks origin/feat")
      s:wait("list shows feat as current", function() return find_line(s, "^%* feat ") ~= nil end)
    end,
  },
  {
    name = "branches: coo is not offered on the current branch",
    fixture = repo,
    run = function(s)
      open_branches(s)
      on_branch(s, "main")
      local footer = table.concat(s:lines(), "\n")
      expect(not footer:find("coo", 1, true), "no coo in the action list on the current branch")
      on_branch(s, "topic")
      s:wait("coo offered on topic", function()
        return table.concat(s:lines(), "\n"):find("coo", 1, true) ~= nil
      end)
    end,
  },
  {
    name = "branches: X deletes a merged branch after confirming and names its commit",
    fixture = repo,
    run = function(s)
      local was = short(s, "side")
      open_branches(s)
      on_branch(s, "side")
      s:keys("X")
      answer(s, "2")
      s:settle()
      expect(exists(s, "refs/heads/side"), "Cancel keeps the branch")
      on_branch(s, "side")
      s:keys("X")
      answer(s, "1")
      s:wait("side deleted", function() return not exists(s, "refs/heads/side") end)
      s:wait("deletion reported with the old commit", function()
        return has_message(s, "Deleted branch side (was " .. was .. ")")
      end)
      s:wait("row gone", function() return find_line(s, " side ") == nil end)
    end,
  },
  {
    name = "branches: X on an unmerged branch asks again before forcing",
    fixture = repo,
    run = function(s)
      open_branches(s)
      on_branch(s, "topic")
      s:keys("X")
      answer(s, "1")
      answer(s, "2")
      s:settle()
      expect(exists(s, "refs/heads/topic"), "declining the force keeps topic")
      on_branch(s, "topic")
      s:keys("X")
      answer(s, "1")
      answer(s, "1")
      s:wait("topic deleted", function() return not exists(s, "refs/heads/topic") end)
    end,
  },
  {
    name = "branches: X is not offered on the current branch or a remote branch",
    fixture = repo,
    run = function(s)
      open_branches(s)
      on_branch(s, "main")
      s:keys("X")
      s:settle()
      expect(exists(s, "refs/heads/main"), "main still exists")
      equal(s:mode().mode, "n", "no prompt for the current branch")
      on_branch(s, "origin/feat")
      s:keys("X")
      s:settle()
      equal(s:mode().mode, "n", "no prompt for a remote branch")
      expect(exists(s, "refs/remotes/origin/feat"), "origin/feat untouched")
    end,
  },
  {
    name = "branches: X refuses a branch that moved since the list was drawn",
    fixture = repo,
    run = function(s)
      open_branches(s)
      on_branch(s, "side")
      local before = s:git({ "rev-parse", "main" })
      s:git({ "branch", "-f", "side", "main" })
      s:keys("X")
      answer(s, "1")
      s:wait("refusal", function() return has_message(s, "changed since") end)
      s:settle()
      equal(s:git({ "rev-parse", "side" }), before, "side kept at its new commit")
    end,
  },
  {
    name = "branches: cb creates a branch at the row's commit",
    fixture = repo,
    run = function(s)
      open_branches(s)
      on_branch(s, "topic")
      s:keys("cb")
      s:wait("name prompt", function() return s:mode().mode == "c" end)
      s:keys("fresh<CR>")
      s:wait("fresh created", function() return exists(s, "refs/heads/fresh") end)
      equal(s:git({ "rev-parse", "fresh" }), s:git({ "rev-parse", "topic" }), "fresh starts at topic")
      equal(head_ref(s), "refs/heads/main", "creating does not switch")
      s:wait("fresh listed", function() return find_line(s, "^  fresh ") ~= nil end)
      on_branch(s, "topic")
      s:keys("cb")
      s:wait("name prompt", function() return s:mode().mode == "c" end)
      s:keys("bad name<CR>")
      s:wait("Git's refusal", function() return has_message(s, "not a valid branch name") end)
      s:settle()
      -- `git branch` expands @{-N}: "@{-1}x" would quietly become "<previous>x".
      s:git({ "checkout", "-q", "side" })
      s:git({ "checkout", "-q", "main" })
      on_branch(s, "topic")
      s:keys("cb")
      s:wait("name prompt", function() return s:mode().mode == "c" end)
      s:keys("@{-1}x<CR>")
      s:wait("expansion refused", function() return has_message(s, "Git would name it") end)
      s:settle()
      expect(not exists(s, "refs/heads/sidex"), "no branch created under the expanded name")
    end,
  },
  {
    name = "branches: cb refuses a row whose branch moved since the list was drawn",
    fixture = repo,
    run = function(s)
      open_branches(s)
      on_branch(s, "side")
      s:git({ "branch", "-f", "side", "topic" })
      s:keys("cb")
      s:wait("name prompt", function() return s:mode().mode == "c" end)
      s:keys("late<CR>")
      s:wait("refusal", function() return has_message(s, "changed since") end)
      s:settle()
      expect(not exists(s, "refs/heads/late"), "nothing created from the moved branch")
    end,
  },
  {
    name = "branches: a remote branch whose name ends in /HEAD is still a branch",
    fixture = function(s)
      repo(s)
      s:git({ "update-ref", "refs/remotes/origin/feature/HEAD", "main" })
    end,
    run = function(s)
      open_branches(s)
      expect(find_line(s, "^  origin/feature/HEAD "), "plain ref ending in /HEAD listed")
      expect(not find_line(s, "^  origin/HEAD "), "the symbolic origin/HEAD is not")
      expect(find_line(s, "^Remote %(3%)$"), "Remote count includes it")
    end,
  },
  {
    name = "branches: r picks up outside changes and keeps the cursor on its branch",
    fixture = repo,
    run = function(s)
      open_branches(s)
      on_branch(s, "topic")
      s:git({ "branch", "aaa" })
      s:keys("r")
      s:wait("aaa listed", function() return find_line(s, "^  aaa ") ~= nil end)
      expect(s:line():find(" topic ", 1, true), "cursor still on topic")
    end,
  },
  {
    name = "branches: :Git branch with arguments runs Git unchanged",
    fixture = repo,
    run = function(s)
      s:keys(":Git branch --show-current<CR>")
      s:wait("command output", function()
        return s:eval("vim.b.currantgit_title") == "command" and s:lines()[1] == "main"
      end)
    end,
  },
}
