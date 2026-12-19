-- Adversarial cases for closed folds that survive a re-render
-- (docs/iterations/0044). Above all: a mutating key must act on the row the
-- user sees, never on a hidden row under a closed fold or on another
-- window's cursor. Verdicts come from the driver's own git.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function line_of(s, needle, from)
  local lines = s:lines()
  for index = from or 1, #lines do
    if lines[index]:find(needle, 1, true) then return index end
  end
end

local function lines_of(s, needle)
  local found = {}
  for index, line in ipairs(s:lines()) do
    if line:find(needle, 1, true) then found[#found + 1] = index end
  end
  return found
end

local function fold_start(s, line) return s:eval("vim.fn.foldclosed(" .. line .. ")") end

local function closed(s, needle, from)
  local line = assert(line_of(s, needle, from), needle .. " not shown")
  return fold_start(s, line) == line
end

-- `NG` does not open a closed fold ('foldopen' has no "jump"), so this can
-- leave the cursor on a hidden row.
local function go(s, line)
  s:keys("<Esc>" .. line .. "G")
  s:wait("cursor on line " .. line, function()
    return s:eval("vim.api.nvim_win_get_cursor(0)[1]") == line and s:mode().mode == "n"
  end)
end

local function close(s, needle, from)
  local line = assert(line_of(s, needle, from), needle .. " not shown")
  go(s, line)
  s:keys("zc")
  s:wait(needle .. " closed", function() return closed(s, needle, from) end)
end

local function cursor(s) return s:eval("vim.api.nvim_win_get_cursor(0)[1]") end
local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end
local function staged(s) return s:git({ "diff", "--cached", "--name-only" }) end

-- Everything a key could change: HEAD, every ref, the index, the work tree.
local function snapshot(s)
  local files = {}
  local listed = s:git({ "ls-files", "-z", "--cached", "--others" })
  for path in (listed .. "\0"):gmatch("([^%z]+)%z") do
    files[#files + 1] = path .. "=" .. tostring(s:read(path))
  end
  table.sort(files)
  return {
    head = s:git({ "rev-parse", "-q", "--verify", "HEAD" }, { allow_failure = true }),
    refs = s:git({ "for-each-ref", "--format=%(refname) %(objectname)" }),
    index = s:git({ "ls-files", "-s" }),
    cached = s:git({ "diff", "--cached", "--binary" }),
    worktree = s:git({ "diff", "--binary" }),
    status = s:git({ "status", "--porcelain=v1", "-z", "--untracked-files=all" }),
    files = files,
  }
end

local function unchanged(s, before, what)
  s:settle()
  equal(snapshot(s), before, what .. " left the repository unchanged")
end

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

-- f.txt: the block x1..x7 twice (lines 1-7 and 21-27) with other text
-- around it. Changing x4 in both blocks gives two hunks with the very same
-- body; line 34 (y7) is a third, different hunk.
local function twins(s)
  local lines = {}
  for i = 1, 7 do lines[#lines + 1] = "x" .. i end
  for i = 1, 13 do lines[#lines + 1] = "m" .. i end
  for i = 1, 7 do lines[#lines + 1] = "x" .. i end
  for i = 1, 13 do lines[#lines + 1] = "y" .. i end
  s:write("f.txt", table.concat(lines, "\n") .. "\n")
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "base" })
  lines[4], lines[24], lines[34] = "new", "new", "other"
  s:write("f.txt", table.concat(lines, "\n") .. "\n")
end

local function open_diff(s, needle)
  s:search(needle)
  s:keys("d")
  s:wait("diff", function() return s:eval("vim.b.currantgit_title") == "diff" and line_of(s, "@@") ~= nil end)
  s:settle()
end

-- The path on the row the user sees at the cursor: the fold's first line
-- when the cursor is inside a closed fold.
local function visible_row(s)
  local line = cursor(s)
  local start = fold_start(s, line)
  return s:eval("vim.api.nvim_buf_get_lines(0, " .. ((start ~= -1 and start or line) - 1) .. ", "
    .. (start ~= -1 and start or line) .. ", false)[1]"), start
end

local function answer(s, choice)
  s:wait("confirmation prompt", function() return s:mode().mode == "c" end)
  s:keys(choice .. "<CR>")
end

local function inline_diff(s, needle, shows)
  s:search(needle)
  s:keys("=")
  s:wait("inline diff of " .. needle, function() return line_of(s, shows) ~= nil end)
  s:settle()
end

local function conflicts(s, paths)
  for _, path in ipairs(paths) do s:write(path, "a\nb\nc\n") end
  s:git({ "add", "-A" })
  s:git({ "commit", "-q", "-m", "base" })
  s:git({ "checkout", "-q", "-b", "side" })
  for _, path in ipairs(paths) do s:write(path, "a\nTHEIRS\nc\n") end
  s:git({ "commit", "-q", "-am", "theirs" })
  s:git({ "checkout", "-q", "main" })
  for _, path in ipairs(paths) do s:write(path, "a\nOURS\nc\n") end
  s:git({ "commit", "-q", "-am", "ours" })
  s:git({ "merge", "-q", "side" }, { allow_failure = true })
end

return {
  {
    name = "fold edge: in a second window on status, s stages that window's row, not the first window's",
    fixture = fixture,
    run = function(s)
      s:open_status()
      s:keys(":split<CR>")
      s:wait("two windows", function() return #s:eval("vim.fn.win_findbuf(vim.api.nvim_get_current_buf())") == 2 end)
      go(s, line_of(s, "M a.txt"))
      s:keys("<C-w>j")
      s:wait("lower window", function() return s:eval("vim.fn.winnr()") == 2 end)
      go(s, line_of(s, "M b.txt"))
      s:keys("s")
      s:wait("something staged", function() return staged(s) ~= "c.txt" end)
      s:settle()
      equal(staged(s), "b.txt\nc.txt", "the lower window's row (b.txt) was staged, not a.txt")
      equal(s:eval("vim.fn.winnr()"), 2, "focus stayed in the window that pressed s")
    end,
  },
  {
    name = "fold edge: status in two windows keeps each window's closed folds on a refresh",
    fixture = fixture,
    run = function(s)
      s:open_status()
      s:keys(":split<CR>")
      s:wait("two windows", function() return #s:eval("vim.fn.win_findbuf(vim.api.nvim_get_current_buf())") == 2 end)
      close(s, "Staged changes (1)")
      s:keys("<C-w>j")
      s:wait("lower window", function() return s:eval("vim.fn.winnr()") == 2 end)
      close(s, "Unstaged changes (2)")
      s:keys("r")
      s:settle()
      equal(s:eval("vim.fn.winnr()"), 2, "r kept focus in the lower window")
      expect(closed(s, "Unstaged changes (2)"), "lower: Unstaged still closed")
      expect(not closed(s, "Staged changes (1)"), "lower: Staged still open")
      s:keys("<C-w>k")
      s:wait("upper window", function() return s:eval("vim.fn.winnr()") == 1 end)
      expect(closed(s, "Staged changes (1)"), "upper: Staged still closed")
      expect(not closed(s, "Unstaged changes (2)"), "upper: Unstaged still open")
    end,
  },
  {
    name = "fold edge: two hunks with the same body: only the one closed stays closed",
    fixture = twins,
    run = function(s)
      s:open_status()
      open_diff(s, "f.txt")
      local hunks = lines_of(s, "@@")
      equal(#hunks, 3, "three hunks")
      close(s, "@@", hunks[2])
      go(s, hunks[3])
      s:keys("s")
      s:wait("middle hunk staged", function() return s:git({ "diff", "--cached" }):find("+other", 1, true) ~= nil end)
      s:wait("re-rendered", function() return #lines_of(s, "@@") == 2 end)
      s:settle()
      hunks = lines_of(s, "@@")
      expect(fold_start(s, hunks[2]) == hunks[2], "the hunk that was closed is still closed")
      expect(fold_start(s, hunks[1]) == -1, "its twin, never closed, is open")
      expect(s:git({ "diff", "--cached" }):find("+new", 1, true) == nil, "neither twin was staged")
    end,
  },
  {
    name = "fold edge: a closed hunk that becomes the last one stays closed",
    fixture = twins,
    run = function(s)
      s:open_status()
      open_diff(s, "f.txt")
      local hunks = lines_of(s, "@@")
      close(s, "@@", hunks[1])
      -- Stage the other two, one at a time: each re-render moves hunk 1
      -- closer to being the last.
      for _, needle in ipairs({ "+other", "+new" }) do
        local last = lines_of(s, "@@")
        go(s, last[#last])
        s:keys("s")
        s:wait("staged " .. needle, function()
          return s:git({ "diff", "--cached" }):find(needle, 1, true) ~= nil
        end)
        s:wait("re-rendered", function() return #lines_of(s, "@@") == #last - 1 end)
        s:settle()
      end
      hunks = lines_of(s, "@@")
      equal(#hunks, 1, "one hunk left")
      expect(fold_start(s, hunks[1]) == hunks[1], "hunk 1, now the last, is still closed")
      equal(s:git({ "diff" }):match("@@ %-(%d+)"), "1", "the hunk left unstaged is the first")
    end,
  },
  {
    name = "fold edge: after a refresh leaves the cursor in a closed fold, s stages the row shown",
    fixture = function(s)
      fixture(s)
      -- Nothing staged: staging b adds the Staged heading and row above.
      s:git({ "reset", "-q" })
      -- a.txt: two hunks, so staging one hunk is not staging the file.
      local lines = {}
      for i = 1, 20 do lines[i] = "l" .. i end
      s:write("a.txt", table.concat(lines, "\n") .. "\n")
      s:git({ "add", "a.txt" })
      s:git({ "commit", "-q", "-m", "a" })
      lines[1], lines[20] = "first", "more"
      s:write("a.txt", table.concat(lines, "\n") .. "\n")
    end,
    run = function(s)
      s:open_status()
      inline_diff(s, "M a.txt", "+more")
      close(s, "M a.txt")
      -- Visual from c.txt up to b.txt leaves the cursor on b.txt's row; the
      -- new Staged heading and its two rows push a.txt's fold under it.
      go(s, line_of(s, "M c.txt"))
      s:keys("Vks")
      s:wait("b and c staged", function() return staged(s) == "b.txt\nc.txt" end)
      s:wait("re-rendered", function() return line_of(s, "Unstaged changes (1)") ~= nil end)
      s:settle()
      local row, start = visible_row(s)
      -- The point of the scenario: the cursor's line is a hidden row now.
      expect(start ~= -1 and start ~= cursor(s), "cursor on a hidden row (line %d, fold %d)", cursor(s), start)
      equal(row, "M a.txt", "the row shown at the cursor")
      local hidden = s:eval("vim.b.currantgit_line_items[vim.api.nvim_win_get_cursor(0)[1]]")
      equal(type(hidden) == "table" and hidden.kind, "hunk", "the hidden row is one of a.txt's hunk rows")
      s:keys("s")
      s:wait("a staged", function() return staged(s) == "a.txt\nb.txt\nc.txt" end)
      s:settle()
      -- All of a.txt, as shown, not the hidden row's hunk alone.
      equal(s:git({ "diff" }), "", "all of a.txt staged")
    end,
  },
  {
    name = "fold edge: nested closed folds: keys act on the outermost one shown",
    fixture = function(s)
      fixture(s)
      s:write("u.txt", "untracked\n")
    end,
    run = function(s)
      s:open_status()
      inline_diff(s, "M a.txt", "+a changed")
      local body = line_of(s, "+a changed")
      go(s, body)
      s:keys("zC")
      s:wait("Unstaged closed", function() return closed(s, "Unstaged changes (2)") end)
      local before = snapshot(s)
      for _, key in ipairs({ "s", "u", "-", "X", "2X", "3X", "R" }) do
        s:keys(key)
        s:settle()
        equal(s:mode().mode, "n", key .. " on a closed section asks nothing")
      end
      unchanged(s, before, "s/u/-/X/2X/3X/R on a closed section")
      -- One level open: the file's fold is shown, so keys act on the file.
      s:keys("zo")
      s:wait("section open", function() return not closed(s, "Unstaged changes (2)") end)
      expect(closed(s, "M a.txt"), "a.txt's fold still closed")
      equal(cursor(s), body, "cursor still on the hidden diff row")
      s:keys("s")
      s:wait("a staged", function() return staged(s) == "a.txt\nc.txt" end)
      s:settle()
      equal(s:git({ "diff", "--name-only" }), "b.txt", "b.txt untouched")
      equal(s:git({ "ls-files", "--others", "--exclude-standard" }), "u.txt", "u.txt untracked")
    end,
  },
  {
    name = "fold edge: Visual over a closed section covers what Vim covers, and nothing beyond",
    fixture = function(s)
      fixture(s)
      s:write("u.txt", "untracked\n")
    end,
    run = function(s)
      s:open_status()
      close(s, "Unstaged changes (2)")
      -- Moving onto a closed fold in Visual mode takes in the whole fold:
      -- Vim's own yank of the selection says which rows it covers.
      go(s, line_of(s, "M c.txt"))
      s:keys("Vjy")
      s:settle()
      equal(s:eval("vim.fn.getreg('\"')"), "M c.txt\nUnstaged changes (2)\nM a.txt\nM b.txt\n",
        "Vim's yank covers the closed fold")
      go(s, line_of(s, "M c.txt"))
      s:keys("Vjs")
      s:wait("a and b staged", function() return staged(s) == "a.txt\nb.txt\nc.txt" end)
      s:settle()
      equal(s:git({ "ls-files", "--others", "--exclude-standard" }), "u.txt", "u.txt, outside the fold, untracked")
    end,
  },
  {
    name = "fold edge: diff view: s inside a closed hunk stages that hunk, V on one closed hunk stages only it",
    fixture = twins,
    run = function(s)
      s:open_status()
      open_diff(s, "f.txt")
      local hunks = lines_of(s, "@@")
      -- zc on a body row closes the body (its own fold), leaving the
      -- cursor on a hidden row of hunk 2.
      go(s, line_of(s, "+new", hunks[2]))
      s:keys("zc")
      s:wait("hunk 2 body closed", function() return fold_start(s, cursor(s)) ~= -1 end)
      expect(fold_start(s, cursor(s)) ~= cursor(s), "cursor on a hidden row")
      s:keys("s")
      s:wait("hunk 2 staged", function() return s:git({ "diff", "--cached" }):find("@@ -21", 1, true) ~= nil end)
      s:settle()
      equal(select(2, s:git({ "diff", "--cached" }):gsub("\n@@", "")), 1, "one hunk staged")
      hunks = lines_of(s, "@@")
      equal(#hunks, 2, "two hunks left")
      close(s, "@@", hunks[2])
      go(s, hunks[2])
      s:keys("Vs")
      s:wait("hunk 3 staged", function() return s:git({ "diff", "--cached" }):find("+other", 1, true) ~= nil end)
      s:settle()
      equal(s:git({ "diff" }):match("@@ %-(%d+)"), "1", "hunk 1 still unstaged")
      equal(select(2, s:git({ "diff" }):gsub("\n@@", "")), 1, "and only hunk 1")
    end,
  },
  {
    -- zc on a file row folds the section's run of file rows (they are
    -- level 2 under the heading's ">1"): the fold shows k1.txt's row but
    -- also hides k2.txt, so it is no one file's, and a key acts on nothing.
    name = "fold edge: 2X, 3X and R in a fold of several conflict rows touch nothing",
    fixture = function(s) conflicts(s, { "k1.txt", "k2.txt" }) end,
    run = function(s)
      s:open_status()
      go(s, line_of(s, "k2.txt"))
      s:keys("zc")
      s:wait("file rows folded", function() return fold_start(s, cursor(s)) ~= -1 end)
      equal(fold_start(s, cursor(s)), line_of(s, "k1.txt"), "the fold starts on k1.txt's row")
      expect(not closed(s, "Conflicts (2)"), "the heading is left open")
      local before = snapshot(s)
      for _, key in ipairs({ "2X", "3X", "R", "X", "s", "-" }) do
        s:keys(key)
        s:settle()
        equal(s:mode().mode, "n", key .. " asks nothing from a closed section")
      end
      unchanged(s, before, "conflict keys on a closed section")
      -- Open, the same keys act on the row shown, after confirming.
      s:keys("zo")
      s:wait("open", function() return fold_start(s, cursor(s)) == -1 end)
      s:keys("2X")
      answer(s, "1")
      s:wait("ours for k2", function() return s:read("k2.txt") == "a\nOURS\nc\n" end)
      s:settle()
      expect(s:read("k1.txt"):find("<<<<<<<", 1, true) ~= nil, "k1.txt still conflicted")
    end,
  },
  {
    name = "fold edge: X on a hidden branch row in a closed section deletes nothing",
    fixture = function(s)
      s:write("a.txt", "a\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "base" })
      s:git({ "branch", "other" })
    end,
    run = function(s)
      s:keys(":Git branch<CR>")
      s:wait("branches", function() return s:eval("vim.b.currantgit_title") == "branches" end)
      s:settle()
      go(s, line_of(s, "other"))
      s:keys("zc")
      s:wait("Local closed", function() return fold_start(s, cursor(s)) ~= -1 end)
      local before = snapshot(s)
      for _, key in ipairs({ "X", "coo", "cw" }) do
        s:keys(key)
        s:settle()
        equal(s:mode().mode, "n", key .. " asks nothing from a closed section")
      end
      s:keys("r")
      s:settle()
      expect(fold_start(s, cursor(s)) ~= -1, "Local still closed after r")
      s:keys("X")
      s:settle()
      equal(s:mode().mode, "n", "X after r asks nothing")
      unchanged(s, before, "branch keys on a closed section")
    end,
  },
  {
    name = "fold edge: a file that moves to another section does not carry or leave a closed fold",
    fixture = function(s)
      fixture(s)
      s:write("a.txt", "a changed\nmore\n")
    end,
    run = function(s)
      s:open_status()
      inline_diff(s, "M a.txt", "+more")
      close(s, "M a.txt")
      s:keys("s")
      s:wait("a staged", function() return staged(s) == "a.txt\nc.txt" end)
      s:wait("re-rendered", function() return line_of(s, "Staged changes (2)") ~= nil end)
      s:settle()
      for _, needle in ipairs({ "Staged changes (2)", "M a.txt", "M c.txt", "Unstaged changes (1)", "M b.txt" }) do
        expect(not closed(s, needle), needle .. " is open")
      end
      -- Back to Unstaged: its old key would match again, but it was dropped
      -- with the row (and the inline diff with it).
      go(s, line_of(s, "M a.txt"))
      s:keys("u")
      s:wait("a unstaged", function() return staged(s) == "c.txt" end)
      s:wait("re-rendered", function() return line_of(s, "Unstaged changes (2)") ~= nil end)
      s:settle()
      expect(not closed(s, "M a.txt"), "a.txt open in Unstaged again")
      expect(line_of(s, "+more") == nil, "no inline diff came back")
    end,
  },
  {
    name = "fold edge: a section that disappears comes back open; the others keep their state",
    fixture = fixture,
    run = function(s)
      s:open_status()
      close(s, "Staged changes (1)")
      close(s, "Unstaged changes (2)")
      s:git({ "reset", "-q", "--", "c.txt" })
      s:keys("r")
      s:wait("Staged gone", function() return line_of(s, "Staged changes") == nil end)
      s:settle()
      -- Its count changed; its fold is kept by ID, not label.
      expect(closed(s, "Unstaged changes (3)"), "Unstaged still closed")
      s:git({ "add", "c.txt" })
      s:keys("r")
      s:wait("Staged back", function() return line_of(s, "Staged changes (1)") ~= nil end)
      s:settle()
      expect(not closed(s, "Staged changes (1)"), "Staged comes back open: its fold went with it")
      expect(closed(s, "Unstaged changes (2)"), "Unstaged still closed")
    end,
  },
  {
    name = "fold edge: zM then r keeps every section closed",
    fixture = function(s)
      fixture(s)
      s:write("u.txt", "untracked\n")
    end,
    run = function(s)
      s:open_status()
      inline_diff(s, "M a.txt", "+a changed")
      s:keys("zM")
      s:wait("all closed", function() return closed(s, "Unstaged changes (2)") end)
      local before = snapshot(s)
      s:keys("r")
      s:settle()
      for _, needle in ipairs({ "Staged changes (1)", "Unstaged changes (2)", "Untracked files (1)" }) do
        expect(closed(s, needle), needle .. " still closed")
      end
      unchanged(s, before, "zM and r")
    end,
  },
  {
    name = "fold edge: the diff buffer reused for another file does not close that file's hunks",
    fixture = function(s)
      local lines = {}
      for i = 1, 20 do lines[i] = "l" .. i end
      s:write("f.txt", table.concat(lines, "\n") .. "\n")
      s:write("g.txt", table.concat(lines, "\n") .. "\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "base" })
      lines[3], lines[18] = "changed", "changed"
      -- The same change in both files: same hunk bodies, other paths.
      s:write("f.txt", table.concat(lines, "\n") .. "\n")
      s:write("g.txt", table.concat(lines, "\n") .. "\n")
    end,
    run = function(s)
      s:open_status()
      open_diff(s, "f.txt")
      local diff = s:eval("vim.api.nvim_get_current_buf()")
      close(s, "@@", lines_of(s, "@@")[2])
      s:open_status()
      open_diff(s, "g.txt")
      equal(s:eval("vim.api.nvim_get_current_buf()"), diff, "the same diff buffer")
      expect(line_of(s, "b/g.txt") ~= nil, "showing g.txt")
      for _, hunk in ipairs(lines_of(s, "@@")) do
        equal(fold_start(s, hunk), -1, "g.txt's hunk at " .. hunk .. " is open")
      end
      local f_before = s:git({ "diff", "f.txt" })
      go(s, lines_of(s, "@@")[2])
      s:keys("s")
      s:wait("g's second hunk staged", function() return s:git({ "diff", "--cached", "--name-only" }) == "g.txt" end)
      s:settle()
      equal(s:git({ "diff", "--cached" }):match("@@ %-(%d+)"), "15", "only g.txt's second hunk")
      equal(s:git({ "diff", "f.txt" }), f_before, "f.txt untouched")
    end,
  },
  {
    name = "fold edge: a closed fold whose item is gone closes nothing else",
    fixture = function(s)
      fixture(s)
      s:write("a.txt", "a changed\nmore\n")
    end,
    run = function(s)
      s:open_status()
      inline_diff(s, "M a.txt", "+more")
      close(s, "M a.txt")
      close(s, "Staged changes (1)")
      -- a.txt reverted outside Neovim: its row and fold are gone.
      s:git({ "checkout", "--", "a.txt" })
      s:keys("r")
      s:wait("a gone", function() return line_of(s, "M a.txt") == nil end)
      s:settle()
      expect(closed(s, "Staged changes (1)"), "Staged still closed")
      expect(not closed(s, "Unstaged changes (1)"), "Unstaged open")
      expect(not closed(s, "M b.txt"), "b.txt open")
      -- a.txt changes again: a new row, not the old fold.
      s:write("a.txt", "a again\n")
      s:keys("r")
      s:wait("a back", function() return line_of(s, "M a.txt") ~= nil end)
      s:settle()
      expect(not closed(s, "M a.txt"), "a.txt's new row is open")
    end,
  },
  {
    name = "fold edge: Unpushed and Unpulled keep their folds on r; keys on them act on nothing hidden",
    fixture = function(s)
      local function commit(name, subject)
        s:write(name, subject .. "\n")
        s:git({ "add", "--", name })
        s:git({ "commit", "-q", "-m", subject })
      end
      commit("base.txt", "c1")
      commit("theirs.txt", "theirs")
      s:git({ "config", "remote.origin.url", s.dir .. "/origin.git" })
      s:git({ "config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*" })
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
      s:git({ "reset", "-q", "--hard", "HEAD~1" })
      commit("ours1.txt", "ours1")
      s:git({ "config", "branch.main.remote", "origin" })
      s:git({ "config", "branch.main.merge", "refs/heads/main" })
      s:write("ours1.txt", "ours1\nunstaged\n")
    end,
    run = function(s)
      s:open_status()
      go(s, line_of(s, "ours1", line_of(s, "Unpushed to")))
      s:keys("zc")
      s:wait("Unpushed closed", function() return closed(s, "Unpushed to origin/main (1)") end)
      local before = snapshot(s)
      for _, key in ipairs({ "s", "u", "X", "-", "2X", "R" }) do
        s:keys(key)
        s:settle()
        equal(s:mode().mode, "n", key .. " asks nothing on a closed Unpushed")
      end
      s:keys("r")
      s:settle()
      expect(closed(s, "Unpushed to origin/main (1)"), "Unpushed still closed")
      expect(not closed(s, "Unpulled from origin/main (1)"), "Unpulled open")
      close(s, "Unpulled from origin/main (1)")
      s:keys("r")
      s:settle()
      expect(closed(s, "Unpulled from origin/main (1)"), "Unpulled still closed")
      unchanged(s, before, "keys on closed commit sections")
    end,
  },
  {
    name = "fold edge: the rebase plan keeps its fold on r, beside a closed file section",
    fixture = function(s)
      for i = 1, 4 do
        s:write("f" .. i .. ".txt", i .. "\n")
        s:git({ "add", "." })
        s:git({ "commit", "-q", "-m", "c" .. i })
      end
      local todo = s.dir .. ".todo"
      local file = assert(io.open(todo, "wb"))
      file:write(table.concat({
        "edit " .. s:git({ "rev-parse", "HEAD~2" }) .. " # c2",
        "pick " .. s:git({ "rev-parse", "HEAD~1" }) .. " # c3",
        "pick " .. s:git({ "rev-parse", "HEAD" }) .. " # c4",
      }, "\n") .. "\n")
      file:close()
      s:git({ "rebase", "-q", "-i", "HEAD~3" }, { env = { GIT_SEQUENCE_EDITOR = "cp '" .. todo .. "'" } })
      s:write("f2.txt", "edited\n")
    end,
    run = function(s)
      s:open_status()
      close(s, "Rebase plan (")
      close(s, "Unstaged changes (1)")
      local before = snapshot(s)
      s:keys("r")
      s:settle()
      expect(closed(s, "Rebase plan ("), "the plan still closed")
      expect(closed(s, "Unstaged changes (1)"), "Unstaged still closed")
      s:keys("zR")
      close(s, "Unstaged changes (1)")
      expect(not closed(s, "Rebase plan ("), "the plan open after zR")
      s:keys("r")
      s:settle()
      expect(not closed(s, "Rebase plan ("), "the plan still open")
      unchanged(s, before, "r during a rebase")
    end,
  },
  {
    name = "fold edge: 3000 rows: closed folds come back on r without a slow render",
    fixture = function(s)
      s:write("tracked.txt", "t\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "base" })
      for i = 1, 3000 do s:write(("u%04d.txt"):format(i), "u\n") end
      s:write("tracked.txt", "t changed\n")
    end,
    run = function(s)
      s:open_status()
      local function timed_r()
        local mark = s:render_mark()
        local start = vim.uv.hrtime()
        s:keys("r")
        s:wait_render(mark, "re-render")
        s:settle()
        return (vim.uv.hrtime() - start) / 1e6
      end
      local open_ms = timed_r()
      close(s, "Untracked files (3000)")
      inline_diff(s, "M tracked.txt", "+t changed")
      close(s, "M tracked.txt")
      local closed_ms = timed_r()
      expect(closed(s, "Untracked files (3000)"), "Untracked still closed")
      expect(closed(s, "M tracked.txt"), "tracked.txt's diff still closed")
      io.stdout:write(("    r with 3000 rows: %.0f ms all open, %.0f ms with closed folds\n"):format(open_ms, closed_ms))
      expect(closed_ms < open_ms * 3 + 500, "closed folds cost %.0f ms over %.0f ms", closed_ms, open_ms)
    end,
  },
}
