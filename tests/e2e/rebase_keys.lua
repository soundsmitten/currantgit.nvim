-- Starting a rebase from a log row (docs/iterations/0041): Fugitive's r*
-- keys under an R prefix, since r is refresh here (docs/decisions/0018).
-- Ri and Ru open the todo; Rf autosquashes without it; Rw, Rm and Rd
-- reword, edit or drop the commit under the cursor.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end
local function has_message(s, text) return messages(s):find(text, 1, true) ~= nil end
local function full(s, rev) return s:git({ "rev-parse", rev }) end
local function subjects(s) return s:git({ "log", "--format=%s" }) end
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

local function answer(s, choice)
  s:wait("confirmation prompt", function() return s:mode().mode == "c" end)
  s:keys(choice .. "<CR>")
end

local function commits(s)
  for i = 1, 3 do
    s:write("f" .. i .. ".txt", i .. "\n")
    s:git({ "add", "." })
    s:git({ "commit", "-q", "-m", "c" .. i })
  end
end

local function open_log(s, args)
  s:keys(":Git log" .. (args and " " .. args or "") .. "<CR>")
  s:wait("log", function() return s:eval("vim.b.currantgit_title") == "log" end)
  s:settle()
end

local function on_commit(s, subject)
  s:search("  " .. subject)
end

return {
  {
    name = "rebase keys: Ri on a commit opens the todo from that commit",
    fixture = commits,
    run = function(s)
      local before = full(s, "HEAD")
      open_log(s)
      on_commit(s, "c2")
      s:keys("Ri")
      wait_for_editor(s, "gitrebase", "git-rebase-todo")
      expect(s:lines()[1]:match("^pick " .. full(s, "HEAD~1"):sub(1, 7) .. ".* c2$"), "first step is c2: %s", s:lines()[1])
      expect(s:lines()[2]:match(" c3$"), "then c3")
      s:keys(":wq<CR>")
      s:wait("rebase finished", function() return not rebasing(s) end)
      equal(full(s, "HEAD"), before, "nothing changed")
    end,
  },
  {
    name = "rebase keys: Rw rewords the commit and keeps the ones after it",
    fixture = commits,
    run = function(s)
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      equal(s:lines()[1], "c2", "c2's message")
      s:keys("ccsecond<Esc>:wq<CR>")
      s:wait("reworded", function() return subjects(s) == "c3\nsecond\nc1" end)
      expect(not rebasing(s), "rebase done")
      equal(s:read("f3.txt"), "3\n", "c3's change kept")
    end,
  },
  {
    name = "rebase keys: Rw on the root commit rebases from the root",
    fixture = commits,
    run = function(s)
      open_log(s)
      on_commit(s, "c1")
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      s:keys("ccfirst<Esc>:wq<CR>")
      s:wait("reworded", function() return subjects(s) == "c3\nc2\nfirst" end)
    end,
  },
  {
    name = "rebase keys: Rm stops at the commit to amend it",
    fixture = commits,
    run = function(s)
      local c2 = full(s, "HEAD~1")
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rm")
      s:wait("stopped at c2", function() return rebasing(s) and full(s, "HEAD") == c2 end)
      s:open_status()
      s:wait("plan shows it", function()
        for _, line in ipairs(s:lines()) do
          if line == "  here  edit " .. c2:sub(1, 7) .. " c2" then return true end
        end
      end)
    end,
  },
  {
    name = "rebase keys: Rd drops the commit after confirming",
    fixture = commits,
    run = function(s)
      local before = full(s, "HEAD")
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rd")
      answer(s, "2")
      s:settle()
      equal(full(s, "HEAD"), before, "Cancel changes nothing")
      on_commit(s, "c2")
      s:keys("Rd")
      answer(s, "1")
      s:wait("dropped", function() return subjects(s) == "c3\nc1" end)
      expect(not rebasing(s), "rebase done")
      equal(s:read("f2.txt"), nil, "c2's file gone")
      equal(s:read("f3.txt"), "3\n", "c3's kept")
      s:wait("log redrawn", function()
        for _, line in ipairs(s:lines()) do if line:find("  c2", 1, true) then return false end end
        return true
      end)
    end,
  },
  {
    name = "rebase keys: Rf squashes fixup! commits without opening the todo",
    fixture = function(s)
      commits(s)
      s:write("f2.txt", "2 fixed\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "fixup! c2" })
    end,
    run = function(s)
      open_log(s)
      on_commit(s, "c1")
      s:keys("Rf")
      s:wait("squashed", function() return subjects(s) == "c3\nc2\nc1" end)
      equal(s:git({ "show", "HEAD~1:f2.txt" }), "2 fixed", "the fixup is in c2")
      expect(s:eval("vim.fn.expand('%:t')") ~= "git-rebase-todo", "no todo opened")
    end,
  },
  {
    name = "rebase keys: Ru rebases onto the upstream",
    fixture = function(s)
      commits(s)
      s:git({ "branch", "base", "HEAD~2" })
      s:git({ "branch", "--set-upstream-to=base" })
    end,
    run = function(s)
      open_log(s)
      s:keys("Ru")
      wait_for_editor(s, "gitrebase", "git-rebase-todo")
      expect(s:lines()[1]:match(" c2$") and s:lines()[2]:match(" c3$"), "c2 and c3 to replay")
      s:keys(":wq<CR>")
      s:wait("rebase finished", function() return not rebasing(s) end)
    end,
  },
  {
    name = "rebase keys: refused for a commit not on HEAD, under a merge, or with changes",
    fixture = function(s)
      commits(s)
      s:git({ "checkout", "-q", "-b", "other", "HEAD~1" })
      s:write("o.txt", "o\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "only on other" })
      s:git({ "checkout", "-q", "main" })
    end,
    run = function(s)
      local before = full(s, "HEAD")
      open_log(s, "other")
      on_commit(s, "only on other")
      s:keys("Rw")
      s:wait("not on HEAD", function() return has_message(s, "not in the current branch") end)
      s:git({ "merge", "-q", "--no-edit", "other" })
      local merged = full(s, "HEAD")
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rw")
      s:wait("merge refusal", function() return has_message(s, "merge commit") end)
      equal(full(s, "HEAD"), merged, "nothing rewritten")
      s:git({ "reset", "-q", "--hard", before })
      s:write("f1.txt", "dirty\n")
      s:keys("r")
      s:wait("log without the merge", function()
        for _, line in ipairs(s:lines()) do if line:find("only on other", 1, true) then return false end end
        return true
      end)
      on_commit(s, "c3")
      s:keys("Rd")
      answer(s, "1")
      s:wait("Git's refusal", function() return has_message(s, "unstaged changes") end)
      s:settle()
      expect(not rebasing(s), "no rebase started")
      equal(full(s, "HEAD"), before, "HEAD unchanged")
      equal(s:read("f1.txt"), "dirty\n", "the change kept")
    end,
  },
}
