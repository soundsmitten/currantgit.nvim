-- Closed folds survive a re-render (docs/iterations/0044): status refreshed
-- by r, by an action, or on return after a write; the diff surface after a
-- hunk is staged; the branch list after r. A fold is remembered by what it
-- folds (a section, a file row, a hunk's text), never by its line number.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function line_of(s, needle)
  for index, line in ipairs(s:lines()) do
    if line:find(needle, 1, true) then return index end
  end
end

local function closed(s, needle)
  local line = assert(line_of(s, needle), needle .. " not shown")
  return s:eval("vim.fn.foldclosed(" .. line .. ")") == line
end

local function close(s, needle)
  local line = assert(line_of(s, needle), needle .. " not shown")
  s:keys(line .. "Gzc")
  s:wait(needle .. " closed", function() return closed(s, needle) end)
end

local function staged(s) return s:git({ "diff", "--cached", "--name-only" }) end

local function fixture(s)
  s:write("a.txt", "a\n")
  s:write("b.txt", "b\n")
  s:write("c.txt", "c\n")
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "base" })
  s:write("a.txt", "a changed\n")
  s:write("b.txt", "b changed\n")
  s:write("c.txt", "c staged\n")
  s:git({ "add", "c.txt" })
end

-- One file, two hunks far apart.
local function two_hunks(s)
  local lines = {}
  for i = 1, 30 do lines[#lines + 1] = "line " .. i end
  s:write("f.txt", table.concat(lines, "\n") .. "\n")
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "base" })
  lines[2] = "first change"
  lines[28] = "second change"
  s:write("f.txt", table.concat(lines, "\n") .. "\n")
end

return {
  {
    name = "fold state: r keeps a closed status section closed, and the rest open",
    fixture = fixture,
    run = function(s)
      s:open_status()
      close(s, "Unstaged changes (2)")
      s:keys("r")
      s:settle()
      expect(closed(s, "Unstaged changes (2)"), "Unstaged still closed")
      expect(not closed(s, "Staged changes (1)"), "Staged still open")
    end,
  },
  {
    name = "fold state: staging from another section keeps the closed one closed",
    fixture = fixture,
    run = function(s)
      s:open_status()
      close(s, "Staged changes (1)")
      s:search("b.txt")
      s:keys("s")
      s:wait("b staged", function() return staged(s) == "b.txt\nc.txt" end)
      s:wait("re-rendered", function() return line_of(s, "Staged changes (2)") ~= nil end)
      s:settle()
      expect(closed(s, "Staged changes (2)"), "Staged still closed after its count changed")
      expect(not closed(s, "Unstaged changes (1)"), "Unstaged open")
    end,
  },
  {
    name = "fold state: a closed inline diff stays closed when another file is staged",
    fixture = fixture,
    run = function(s)
      s:open_status()
      s:search("a.txt")
      s:keys("=")
      s:wait("inline diff", function() return line_of(s, "+a changed") ~= nil end)
      s:search("a.txt")
      s:keys("zc")
      s:wait("a's diff closed", function() return closed(s, "M a.txt") end)
      -- A search would open the fold ('foldopen'); jump by line instead.
      s:keys(line_of(s, "M b.txt") .. "G")
      expect(closed(s, "M a.txt"), "closed before s")
      s:keys("s")
      s:wait("b staged", function() return staged(s) == "b.txt\nc.txt" end)
      s:wait("re-rendered", function() return line_of(s, "Unstaged changes (1)") ~= nil end)
      s:settle()
      expect(closed(s, "M a.txt"), "a's inline diff still closed")
      expect(not closed(s, "Unstaged changes (1)"), "its section open")
      -- The diff's header lines belong to the file's fold, so closing the
      -- section hides the whole diff.
      close(s, "Unstaged changes (1)")
      local heading = line_of(s, "Unstaged changes (1)")
      expect(s:eval("vim.fn.foldclosedend(" .. heading .. ")") >= line_of(s, "+a changed"),
        "the section's fold covers a's diff")
    end,
  },
  {
    name = "fold state: leaving status to write a file and coming back keeps folds",
    fixture = fixture,
    run = function(s)
      s:open_status()
      close(s, "Staged changes (1)")
      s:search("a.txt")
      s:keys("<CR>")
      s:wait("a.txt open", function() return s:eval("vim.fn.expand('%:t')") == "a.txt" end)
      s:keys("ccedited<Esc>:w<CR>")
      s:keys(":Git<CR>")
      s:wait("status", function() return s:eval("vim.b.currantgit_title") == "status" end)
      s:settle()
      expect(closed(s, "Staged changes (1)"), "Staged still closed")
    end,
  },
  {
    name = "fold state: in the diff view, a closed hunk stays closed when another is staged",
    fixture = two_hunks,
    run = function(s)
      s:open_status()
      s:search("f.txt")
      s:keys("d")
      s:wait("diff", function() return line_of(s, "+second change") ~= nil end)
      s:search("@@ -25")
      s:keys("zc")
      s:wait("second hunk closed", function() return closed(s, "@@ -25") end)
      s:search("@@ -1,")
      s:keys("s")
      s:wait("first hunk staged", function()
        return s:git({ "diff", "--cached" }):find("first change", 1, true) ~= nil
      end)
      s:wait("re-rendered", function() return line_of(s, "+first change") == nil end)
      s:settle()
      expect(closed(s, "@@ -25"), "the second hunk is still closed")
      equal(#vim.tbl_filter(function(l) return l:match("^@@") end, s:lines()), 1, "one hunk left")
    end,
  },
  {
    name = "fold state: the branch list keeps a closed section on r",
    fixture = function(s)
      s:write("a.txt", "a\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "base" })
      s:git({ "branch", "other" })
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
    end,
    run = function(s)
      s:keys(":Git branch<CR>")
      s:wait("branches", function() return s:eval("vim.b.currantgit_title") == "branches" end)
      s:settle()
      close(s, "Local (2)")
      s:keys("G")
      s:keys("r")
      s:settle()
      expect(closed(s, "Local (2)"), "Local still closed")
      expect(not closed(s, "Remote (1)"), "Remote open")
    end,
  },
  {
    -- zc from a file row leaves the cursor's line on the now hidden row;
    -- keys act on what is shown there, the heading, not on that row.
    name = "fold state: a key on a closed fold acts on the visible heading, not a hidden row",
    fixture = fixture,
    run = function(s)
      s:open_status()
      s:keys(line_of(s, "M a.txt") .. "G")
      s:keys("zC")
      s:wait("Unstaged closed", function() return closed(s, "Unstaged changes (2)") end)
      s:keys("s")
      s:settle()
      equal(staged(s), "c.txt", "a.txt not staged")
    end,
  },
}
