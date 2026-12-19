-- Rp on the log: Fugitive's rp, an interactive rebase onto @{push}
-- (docs/iterations/0042). The fixtures fake a triangular workflow with
-- remote-tracking refs, so @{push} and @{upstream} name different commits.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end
local function has_message(s, text) return messages(s):find(text, 1, true) ~= nil end
local function full(s, rev) return s:git({ "rev-parse", rev }) end
local function rebasing(s)
  local path = s:git({ "rev-parse", "--git-path", "rebase-merge" })
  if not path:match("^/") then path = s.dir .. "/" .. path end
  return vim.uv.fs_stat(path) ~= nil
end

local function wait_for_editor(s, filetype, name)
  s:wait(name .. " buffer", function()
    return s:eval("vim.bo.filetype") == filetype and s:eval("vim.fn.expand('%:t')") == name
  end)
  s:wait("normal mode in the editor buffer", function() return s:mode().mode == "n" end)
end

local function commits(s, n)
  for i = 1, n or 4 do
    s:write("f" .. i .. ".txt", i .. "\n")
    s:git({ "add", "." })
    s:git({ "commit", "-q", "-m", "c" .. i })
  end
end

-- origin/main is the upstream at c1; fork/main is where `git push` goes, at
-- c3 (push.default=current, remote.pushDefault=fork).
local function triangular(s)
  commits(s)
  for _, remote in ipairs({ "origin", "fork" }) do
    s:git({ "config", "remote." .. remote .. ".url", s.dir .. "/" .. remote .. ".git" })
    s:git({ "config", "remote." .. remote .. ".fetch", "+refs/heads/*:refs/remotes/" .. remote .. "/*" })
  end
  s:git({ "update-ref", "refs/remotes/origin/main", "HEAD~3" })
  s:git({ "update-ref", "refs/remotes/fork/main", "HEAD~1" })
  s:git({ "config", "branch.main.remote", "origin" })
  s:git({ "config", "branch.main.merge", "refs/heads/main" })
  s:git({ "config", "remote.pushDefault", "fork" })
  s:git({ "config", "push.default", "current" })
end

local function open_log(s)
  s:keys(":Git log<CR>")
  s:wait("log", function() return s:eval("vim.b.currantgit_title") == "log" end)
  s:settle()
end

return {
  {
    name = "rebase push: Rp opens the todo for the commits not yet pushed",
    fixture = triangular,
    run = function(s)
      equal(full(s, "@{push}"), full(s, "fork/main"), "fixture: @{push} is fork/main")
      open_log(s)
      s:keys("Rp")
      wait_for_editor(s, "gitrebase", "git-rebase-todo")
      local todo = {}
      for _, line in ipairs(s:lines()) do
        if line:match("^pick ") then todo[#todo + 1] = line end
      end
      equal(#todo, 1, "only the unpushed commit: " .. table.concat(todo, " | "))
      expect(todo[1]:match(" c4$"), "c4 is the step: %s", todo[1])
      s:keys(":wq<CR>")
      s:wait("rebase finished", function() return not rebasing(s) end)
      equal(full(s, "HEAD~1"), full(s, "fork/main"), "still on the push target")
    end,
  },
  {
    name = "rebase push: Rp without a push destination is refused with Git's reason",
    fixture = function(s) commits(s, 2) end,
    run = function(s)
      local before = full(s, "HEAD")
      open_log(s)
      s:keys("Rp")
      s:wait("refusal", function() return has_message(s, "not rebasing") and has_message(s, "no upstream") end)
      s:settle()
      expect(not rebasing(s), "no rebase started")
      equal(full(s, "HEAD"), before, "HEAD unchanged")
    end,
  },
  {
    name = "rebase push: the log footer lists Rp",
    fixture = triangular,
    run = function(s)
      open_log(s)
      local text = table.concat(s:lines(), "\n")
      expect(text:find("Rp", 1, true), "footer lists Rp:\n%s", text)
    end,
  },
}
