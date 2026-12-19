-- The log's R rebase keys on status commit rows (docs/iterations/0046,
-- docs/decisions/0019). They are mapped only while the cursor is on a
-- commit row: everywhere else `R` is restore-conflict, with no prefix
-- mapping to make it wait out 'timeoutlen'.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function full(s, rev) return s:git({ "rev-parse", rev }) end
local function short(s, rev) return full(s, rev):sub(1, 7) end
local function subjects(s) return s:git({ "log", "--format=%s" }) end
local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end
local function has_message(s, text) return messages(s):find(text, 1, true) ~= nil end
local function rebasing(s)
  local path = s:git({ "rev-parse", "--git-path", "rebase-merge" })
  if not path:match("^/") then path = s.dir .. "/" .. path end
  return vim.uv.fs_stat(path) ~= nil
end
local function buffer_map(s, lhs)
  return s:eval([[(function(lhs)
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(0, "n")) do if m.lhs == lhs then return m.desc or "mapped" end end
    return false
  end)(...)]], lhs)
end

local function commit(s, name, text, subject)
  s:write(name, text)
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", subject })
end

local function line_of(s, needle)
  for index, line in ipairs(s:lines()) do
    if line:find(needle, 1, true) then return index end
  end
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

-- main: base, then c1 c2 c3 not pushed; origin/main has one commit main lacks.
local function tracked(s)
  commit(s, "base.txt", "base\n", "base")
  s:git({ "config", "remote.origin.url", s.dir .. "/origin.git" })
  s:git({ "config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*" })
  commit(s, "theirs.txt", "theirs\n", "remote work")
  s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
  s:git({ "reset", "-q", "--hard", "HEAD~1" })
  for i = 1, 3 do commit(s, "f" .. i .. ".txt", i .. "\n", "c" .. i) end
  s:git({ "config", "branch.main.remote", "origin" })
  s:git({ "config", "branch.main.merge", "refs/heads/main" })
end

local function on_row(s, subject)
  s:keys(line_of(s, " " .. subject) .. "G")
  s:wait("R keys on " .. subject, function() return buffer_map(s, "Rw") ~= false end)
end

return {
  {
    name = "status rebase: Rw on an unpushed commit rewords it, and status shows the new subject",
    fixture = tracked,
    run = function(s)
      s:open_status()
      on_row(s, "c2")
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      s:keys("ccsecond<Esc>:wq<CR>")
      s:wait("reworded", function() return subjects(s) == "c3\nsecond\nc1\nbase" end)
      expect(not rebasing(s), "rebase finished")
      s:wait("status shows it", function()
        return s:eval("vim.b.currantgit_title") == "status" and line_of(s, short(s, "HEAD~1") .. " second") ~= nil
      end)
    end,
  },
  {
    name = "status rebase: Rd drops an unpushed commit after confirming; Ri opens the todo from it",
    fixture = tracked,
    run = function(s)
      s:open_status()
      on_row(s, "c3")
      s:keys("Rd")
      answer(s, "1")
      s:wait("dropped", function() return subjects(s) == "c2\nc1\nbase" end)
      s:wait("status again", function() return s:eval("vim.b.currantgit_title") == "status" and line_of(s, " c2") ~= nil end)
      s:settle()
      on_row(s, "c1")
      s:keys("Ri")
      wait_for_editor(s, "gitrebase", "git-rebase-todo")
      expect(s:lines()[1]:match(" c1$") and s:lines()[2]:match(" c2$"), "c1 then c2")
      s:keys(":wq<CR>")
      s:wait("rebase finished", function() return not rebasing(s) end)
      equal(subjects(s), "c2\nc1\nbase", "unchanged by an untouched todo")
    end,
  },
  {
    name = "status rebase: an unpulled commit is not on the branch, and is refused",
    fixture = tracked,
    run = function(s)
      local before = full(s, "HEAD")
      s:open_status()
      on_row(s, "remote work")
      s:keys("Rw")
      s:wait("refused", function() return has_message(s, "not in the current branch") end)
      s:settle()
      equal(full(s, "HEAD"), before, "HEAD unchanged")
      expect(not rebasing(s), "no rebase")
    end,
  },
  {
    name = "status rebase: R keys exist only on commit rows, and the footer lists them there",
    fixture = function(s)
      tracked(s)
      s:write("base.txt", "dirty\n")
    end,
    run = function(s)
      s:open_status()
      s:search("base.txt")
      s:settle()
      equal(buffer_map(s, "Rw"), false, "no Rw on a file row")
      expect(buffer_map(s, "R") ~= false, "R itself is mapped (restore-conflict)")
      on_row(s, "c1")
      local footer = table.concat(s:lines(), "\n")
      for _, key in ipairs({ "Ri", "Rf", "Ru", "Rp", "Rw", "Rm", "Rd" }) do
        expect(footer:find("\n" .. key .. " ", 1, true), "footer lists %s on a commit row:\n%s", key, footer)
        expect(buffer_map(s, key) ~= false, "%s mapped on a commit row", key)
      end
      -- R alone on a commit row: after 'timeoutlen', nothing happens.
      local lines = s:lines()
      local timeout = s:eval("vim.o.timeoutlen") -- not while R is pending
      s:keys("R")
      vim.wait(timeout + 300)
      s:keys("<Esc>")
      s:settle()
      equal(s:lines(), lines, "status unchanged")
      expect(not rebasing(s), "no rebase")
      s:search("base.txt")
      s:settle()
      equal(buffer_map(s, "Rw"), false, "gone again on a file row")
    end,
  },
  {
    name = "status rebase: during a merge, R on a conflict restores at once; R keys on a commit refuse",
    fixture = function(s)
      tracked(s)
      s:write("f1.txt", "ours\n")
      s:git({ "commit", "-q", "-am", "ours" })
      s:git({ "checkout", "-q", "-b", "side", "HEAD~1" })
      s:write("f1.txt", "theirs\n")
      s:git({ "commit", "-q", "-am", "theirs" })
      s:git({ "checkout", "-q", "main" })
      s:git({ "merge", "-q", "side" }, { allow_failure = true })
    end,
    run = function(s)
      local before = full(s, "HEAD")
      s:open_status()
      s:search("f1.txt")
      s:settle()
      equal(buffer_map(s, "Ri"), false, "no R prefix keys on a conflict row")
      local timeout = s:eval("vim.o.timeoutlen")
      s:keys("R")
      -- The restore prompt opens before 'timeoutlen' would have run out.
      s:wait("restore prompt", function() return s:mode().mode == "c" end, timeout - 50)
      s:keys("2<CR>")
      s:settle()
      on_row(s, "c2")
      s:keys("Rw")
      s:wait("refused", function() return has_message(s, "in progress") end)
      equal(full(s, "HEAD"), before, "HEAD unchanged")
      expect(s:git({ "ls-files", "-u" }) ~= "", "the conflict is still there")
    end,
  },
}
