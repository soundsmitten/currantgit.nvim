-- Three gaps left by iterations 0044-0046 (docs/iterations/0047):
-- Visual `R` in status and the log hit Vim's E21; the action footer (and
-- status's per-row R keys) went stale after zc/zo, which change the row
-- shown without CursorMoved; a fold closed inside another closed fold was
-- forgotten by a re-render.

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

local function footer(s)
  local lines, start = s:lines(), nil
  for index, line in ipairs(lines) do if line == "Available actions" then start = index end end
  return start and table.concat(vim.list_slice(lines, start), "\n") or ""
end

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end

local function snapshot(s)
  return table.concat({
    s:git({ "rev-parse", "HEAD" }), s:git({ "for-each-ref" }), s:git({ "ls-files", "-s" }),
    s:git({ "status", "--porcelain=v1", "-uall" }), s:git({ "diff" }),
  }, "\n--\n")
end

local function commit(s, name, text, subject)
  s:write(name, text)
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", subject })
end

-- Two unpushed commits ("Unpushed to *") and a dirty file.
local function unpushed(s)
  commit(s, "base.txt", "base\n", "base")
  s:git({ "config", "remote.origin.url", s.dir .. "/origin.git" })
  commit(s, "one.txt", "first line\n", "add one")
  commit(s, "two.txt", "second line\n", "add two")
  s:write("base.txt", "dirty\n")
end

local function conflicted(s)
  commit(s, "f.txt", "a\nb\nc\n", "base")
  s:git({ "checkout", "-q", "-b", "side" })
  commit(s, "f.txt", "a\nTHEIRS\nc\n", "theirs")
  s:git({ "checkout", "-q", "main" })
  commit(s, "f.txt", "a\nOURS\nc\n", "ours")
  s:git({ "merge", "-q", "side" }, { allow_failure = true })
end

return {
  {
    name = "status gaps: Visual R in status and the log says what R does, with no E21 and no change",
    fixture = conflicted,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      s:eval("(function() vim.v.errmsg = '' end)()")
      s:search("f.txt")
      s:keys("VR")
      s:wait("explained", function() return messages(s):find("R acts on one row", 1, true) ~= nil end)
      equal(s:eval("vim.v.errmsg"), "", "no error")
      equal(s:mode().mode, "n", "back in Normal mode")
      equal(snapshot(s), before, "nothing in Git changed")
      s:keys(":Git log<CR>")
      s:wait("log", function() return s:eval("vim.b.currantgit_title") == "log" end)
      s:keys("ggjVR")
      s:settle()
      equal(s:eval("vim.v.errmsg"), "", "no error in the log")
      equal(s:mode().mode, "n", "back in Normal mode in the log")
      equal(snapshot(s), before, "nothing in Git changed")
    end,
  },
  {
    name = "status gaps: zc and zo update the footer and the R keys for the row now shown",
    fixture = unpushed,
    run = function(s)
      s:open_status()
      local row = line_of(s, " add two")
      s:keys(row .. "G=")
      s:wait("diff shown", function() return line_of(s, "+second line") ~= nil end)
      s:keys(line_of(s, "+second line") .. "G")
      s:settle()
      expect(not footer(s):find("\nRw ", 1, true), "no Rw on a hunk line:\n%s", footer(s))
      for _ = 1, 4 do
        if s:eval("vim.fn.foldclosed('.')") == row then break end
        s:keys("zc")
        s:settle()
      end
      equal(s:eval("vim.fn.foldclosed('.')"), row, "the commit's fold is closed")
      s:wait("footer for the commit row", function() return footer(s):find("\nRw ", 1, true) ~= nil end)
      expect(s:eval("vim.fn.maparg('Rw', 'n') ~= ''"), "Rw mapped without moving the cursor")
      s:keys("zO")
      s:wait("footer for the hunk line again", function() return not footer(s):find("\nRw ", 1, true) end)
      -- And a fold closed over a file row: the footer is the heading's.
      local file = line_of(s, " base.txt")
      s:keys(file .. "G")
      s:wait("file footer", function() return footer(s):find("\ns ", 1, true) ~= nil end)
      s:keys("zc")
      s:wait("heading footer", function() return not footer(s):find("\ns ", 1, true) end)
    end,
  },
  {
    name = "status gaps: a fold closed inside a closed section is still closed after r and zo",
    fixture = unpushed,
    run = function(s)
      s:open_status()
      s:keys(line_of(s, " base.txt") .. "G=")
      s:wait("diff shown", function() return line_of(s, "+dirty") ~= nil end)
      close(s, " base.txt")
      close(s, "Unstaged changes")
      s:keys("r")
      s:settle()
      expect(closed(s, "Unstaged changes"), "section still closed after r")
      s:keys(line_of(s, "Unstaged changes") .. "Gzo")
      s:wait("section open", function() return not closed(s, "Unstaged changes") end)
      expect(closed(s, " base.txt"), "the file's fold inside it is still closed")
      expect(line_of(s, "+dirty"), "and still expanded under it")
    end,
  },
  {
    name = "status gaps: remembering nested folds leaves the window's folds and view as they were",
    fixture = unpushed,
    run = function(s)
      s:open_status()
      s:keys(line_of(s, " add one") .. "G=")
      s:wait("diff shown", function() return line_of(s, "+first line") ~= nil end)
      close(s, " add one")
      close(s, "Unpushed to *")
      s:keys(":split<CR>")
      s:settle()
      local other = s:eval("vim.fn.win_getid(vim.fn.winnr('j'))")
      local function other_view()
        return s:eval("vim.api.nvim_win_call(..., function() local v = vim.fn.winsaveview() return { v.lnum, v.topline } end)", other)
      end
      local view = other_view()
      -- Leaving and coming back snapshots every window, then re-renders.
      -- (`:buffer`, not CTRL-O: a jump opens the fold it lands in, by
      -- 'foldopen'.)
      s:keys(":edit base.txt<CR>")
      s:settle()
      s:keys(":buffer #<CR>")
      s:wait("status again", function() return s:eval("vim.b.currantgit_title") == "status" end)
      s:settle()
      equal(other_view(), view, "the untouched window's cursor and view are as they were")
      for _, window in ipairs(s:eval("vim.api.nvim_tabpage_list_wins(0)")) do
        s:eval("vim.api.nvim_set_current_win(...)", window)
        if s:eval("vim.b.currantgit_title") == "status" then
          expect(closed(s, "Unpushed to *"), "section closed in window %d", window)
          s:keys(line_of(s, "Unpushed to *") .. "Gzo")
          s:settle()
          expect(closed(s, " add one"), "commit fold closed in window %d", window)
          s:keys(line_of(s, "Unpushed to *") .. "Gzc")
          s:settle()
        end
      end
    end,
  },
}
