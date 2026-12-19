-- Commit rows in status (docs/iterations/0045): `=` toggles the commit's
-- diff under its row, as Fugitive's `=` does; `gp`/`gP` jump to the
-- [count]th commit of the Unpushed/Unpulled section. Neither touches Git
-- state; the driver's git checks that.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function full(s, rev) return s:git({ "rev-parse", rev }) end
local function short(s, rev) return full(s, rev):sub(1, 7) end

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

local function snapshot(s)
  return table.concat({
    s:git({ "rev-parse", "HEAD" }), s:git({ "for-each-ref" }), s:git({ "ls-files", "-s" }),
    s:git({ "status", "--porcelain=v1", "-uall" }), s:git({ "diff" }),
  }, "\n--\n")
end

-- main is two commits ahead of origin/main and one behind it.
local function diverged(s)
  commit(s, "base.txt", "base\n", "base")
  s:git({ "config", "remote.origin.url", s.dir .. "/origin.git" })
  s:git({ "config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*" })
  commit(s, "theirs.txt", "theirs\n", "remote work")
  s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
  s:git({ "reset", "-q", "--hard", "HEAD~1" })
  commit(s, "one.txt", "first line\n", "add one")
  commit(s, "two.txt", "second line\n", "add two")
  s:git({ "config", "branch.main.remote", "origin" })
  s:git({ "config", "branch.main.merge", "refs/heads/main" })
end

return {
  {
    name = "status commits: = shows a commit's diff under its row, and = hides it",
    fixture = diverged,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      s:keys(line_of(s, short(s, "HEAD~1") .. " add one") .. "G")
      local footer = table.concat(s:lines(), "\n")
      expect(footer:find("=%s+show the commit's diff"), "footer offers =:\n%s", footer)
      s:keys("=")
      s:wait("diff shown", function() return line_of(s, "+first line") ~= nil end)
      local row = line_of(s, " add one")
      expect(line_of(s, "+first line") > row, "under its row")
      expect(line_of(s, "+first line") < line_of(s, " add two") or line_of(s, " add two") < row,
        "only that commit's diff")
      expect(not line_of(s, "+second line"), "not the other commit")
      s:keys(row .. "G=")
      s:wait("diff hidden", function() return line_of(s, "+first line") == nil end)
      equal(snapshot(s), before, "nothing in Git changed")
    end,
  },
  {
    name = "status commits: an expanded commit survives r, folds with its row, and offers no staging",
    fixture = diverged,
    run = function(s)
      s:write("base.txt", "changed\n")
      local before = snapshot(s)
      s:open_status()
      s:keys(line_of(s, " add two") .. "G=")
      s:wait("diff shown", function() return line_of(s, "+second line") ~= nil end)
      s:keys("r")
      s:settle()
      expect(line_of(s, "+second line"), "still expanded after r")
      local hunk = line_of(s, "+second line")
      s:keys(hunk .. "G")
      s:keys("s")
      s:settle()
      equal(snapshot(s), before, "s on a commit's hunk stages nothing")
      local row = line_of(s, " add two")
      s:keys(row .. "Gzc")
      s:wait("row's fold closed", function() return s:eval("vim.fn.foldclosed(" .. row .. ")") == row end)
      local next_row = line_of(s, " add one")
      equal(s:eval("vim.fn.foldclosed(" .. next_row .. ")"), -1, "the next commit row is not in it")
    end,
  },
  {
    name = "status commits: gp and gP jump to the [count]th unpushed or unpulled commit",
    fixture = diverged,
    run = function(s)
      s:open_status()
      s:keys("gg")
      s:keys("gp")
      s:wait("first unpushed", function() return s:line() == short(s, "HEAD") .. " add two" end)
      s:keys("gg2gp")
      s:wait("second unpushed", function() return s:line() == short(s, "HEAD~1") .. " add one" end)
      s:keys("gg9gp")
      s:wait("clamped to the last", function() return s:line() == short(s, "HEAD~1") .. " add one" end)
      s:keys("gggP")
      s:wait("first unpulled", function() return s:line() == short(s, "origin/main") .. " remote work" end)
      local heading = line_of(s, "Unpushed to origin/main")
      s:keys(heading .. "Gzcgg")
      s:keys("gp")
      s:wait("jumped into the closed section", function() return s:line() == short(s, "HEAD") .. " add two" end)
      equal(s:eval("vim.fn.foldclosed('.')"), -1, "and opened it")
    end,
  },
  {
    name = "status commits: gp with no Unpushed section says so and stays put",
    fixture = function(s) commit(s, "a.txt", "a\n", "only") end,
    run = function(s)
      s:open_status()
      local before = s:eval("vim.fn.line('.')")
      s:keys("gp")
      s:wait("message", function()
        return s:eval("vim.api.nvim_exec2('messages', { output = true }).output"):find("no Unpushed section", 1, true) ~= nil
      end)
      equal(s:eval("vim.fn.line('.')"), before, "cursor unchanged")
      equal(s:eval("vim.bo.modified"), false, "buffer untouched (no put)")
    end,
  },
}
