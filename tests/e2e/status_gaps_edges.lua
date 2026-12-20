-- Adversarial cases for docs/iterations/0047: remembering folds nested in
-- a closed fold, following zc/zo without CursorMoved, and Visual R.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function line_of(s, needle, from)
  local lines = s:lines()
  for index = from or 1, #lines do
    if lines[index]:find(needle, 1, true) then return index end
  end
end

local function closed(s, needle)
  local line = assert(line_of(s, needle), needle .. " not shown")
  return s:eval("vim.fn.foldclosed(" .. line .. ")") == line
end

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
  s:wait(needle .. " closed", function() return s:eval("vim.fn.foldclosed(" .. line .. ")") == line end)
end

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end

local function snapshot(s)
  return table.concat({
    s:git({ "rev-parse", "HEAD" }), s:git({ "for-each-ref" }), s:git({ "ls-files", "-s" }),
    s:git({ "status", "--porcelain=v1", "-uall" }), s:git({ "diff" }), s:git({ "diff", "--cached" }),
  }, "\n--\n")
end

local function commit(s, name, text, subject)
  s:write(name, text)
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", subject })
end

-- Two unpushed commits and a dirty file.
local function unpushed(s)
  commit(s, "base.txt", "base\n", "base")
  s:git({ "config", "remote.origin.url", s.dir .. "/origin.git" })
  commit(s, "one.txt", "first line\n", "add one")
  commit(s, "two.txt", "second line\n", "add two")
  s:write("base.txt", "dirty\n")
end

local function footer(s)
  local lines, start = s:lines(), nil
  for index, line in ipairs(lines) do if line == "Available actions" then start = index end end
  return start and table.concat(vim.list_slice(lines, start), "\n") or ""
end

-- A window's whole fold state, read without trusting the code under test:
-- a throwaway split copies the window's folds (`:help :split`), and there
-- each closed fold shown is opened one `zo` at a time, the closed folds
-- shown recorded before every step. The window itself is not touched.
local FINGERPRINT = [[
local window = ...
return vim.api.nvim_win_call(window, function()
  vim.cmd("noautocmd split")
  local steps = {}
  local count = vim.api.nvim_buf_line_count(0)
  for _ = 1, 2000 do
    local shown, first = {}, nil
    local line = 1
    while line <= count do
      if vim.fn.foldclosed(line) == line then
        shown[#shown + 1] = line .. "-" .. vim.fn.foldclosedend(line)
        first = first or line
        line = vim.fn.foldclosedend(line)
      end
      line = line + 1
    end
    steps[#steps + 1] = table.concat(shown, ",")
    if not first then break end
    vim.api.nvim_win_set_cursor(0, { first, 0 })
    vim.cmd("noautocmd normal! zo")
  end
  vim.cmd("noautocmd close")
  return steps
end)
]]

local function fingerprint(s, window)
  return s:eval("assert(loadstring(...))(select(2, ...))", FINGERPRINT, window or 0)
end

local function view(s, window)
  return s:eval([[vim.api.nvim_win_call(..., function()
    local v = vim.fn.winsaveview()
    return { v.lnum, v.col, v.topline, vim.wo.foldlevel, vim.wo.foldenable }
  end)]], window or 0)
end

-- Unstaged: two files with two hunks each; Unpushed: two commits, each
-- touching two files with two hunks.
local function deep(s)
  local body = {}
  for i = 1, 30 do body[#body + 1] = "line " .. i end
  local text = table.concat(body, "\n") .. "\n"
  commit(s, "a.txt", text, "base a")
  commit(s, "b.txt", text, "base b")
  s:git({ "config", "remote.origin.url", s.dir .. "/origin.git" })
  s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
  local function edited(tag)
    local copy = vim.deepcopy(body)
    copy[2] = copy[2] .. " " .. tag
    copy[28] = copy[28] .. " " .. tag
    return table.concat(copy, "\n") .. "\n"
  end
  s:write("a.txt", edited("one"))
  s:write("b.txt", edited("one"))
  s:git({ "commit", "-qam", "commit one" })
  s:write("a.txt", edited("two"))
  s:write("b.txt", edited("two"))
  s:git({ "commit", "-qam", "commit two" })
  s:write("a.txt", edited("dirty"))
  s:write("b.txt", edited("dirty"))
end

-- `=` on every file and commit row, waiting for each diff.
local function expand_all(s)
  for _, needle in ipairs({ "M a.txt", "M b.txt", " commit one", " commit two" }) do
    local line = assert(line_of(s, needle), needle)
    local mark = s:render_mark()
    go(s, line)
    s:keys("=")
    s:wait_render(mark, "diff under " .. needle)
    s:settle()
  end
end

-- Hunks, then their rows, then sections: closed folds three deep.
local function close_deep(s)
  local a = line_of(s, "M a.txt")
  close(s, "@@", a)
  close(s, "@@", line_of(s, "@@", a) + 1)
  close(s, "M a.txt")
  close(s, "Unstaged changes")
  local two = line_of(s, " commit two")
  close(s, "@@", two)
  close(s, " commit two")
  close(s, "Unpushed to *")
end

local function bufleave_count(s)
  return s:eval("vim.g.e2e_bufleave or 0")
end

local function count_bufleave(s)
  s:eval([[(function()
    vim.api.nvim_create_autocmd("BufLeave", { callback = function() vim.g.e2e_bufleave = (vim.g.e2e_bufleave or 0) + 1 end })
  end)()]])
end

return {
  {
    name = "status gaps edge: a BufLeave capture leaves nested folds, cursor, view and foldlevel as they were",
    fixture = deep,
    run = function(s)
      s:open_status()
      expand_all(s)
      close_deep(s)
      -- The cursor on a hidden line inside the scanned folds.
      local hidden = line_of(s, "+line 2 dirty")
      go(s, hidden)
      s:keys(":botright new<CR>")
      s:settle()
      s:keys("<C-w>t")
      s:wait("back in status", function() return s:eval("vim.b.currantgit_title") == "status" end)
      s:settle()
      count_bufleave(s)
      local window = s:eval("vim.api.nvim_get_current_win()")
      local before, before_view = fingerprint(s, window), view(s, window)
      equal(before_view[1], hidden, "cursor on the hidden line")
      for _ = 1, 3 do
        local count = bufleave_count(s)
        s:keys("<C-w>b")
        s:wait("BufLeave ran", function() return bufleave_count(s) > count end)
        s:settle()
        equal(fingerprint(s, window), before, "folds after a BufLeave capture")
        equal(view(s, window), before_view, "cursor, topline and foldlevel after a capture")
        s:keys("<C-w>t")
        s:settle()
      end
      -- And zM (folds closed by 'foldlevel', not one by one).
      s:keys("zM")
      s:settle()
      local zm, zm_view = fingerprint(s, window), view(s, window)
      local count = bufleave_count(s)
      s:keys("<C-w>b")
      s:wait("BufLeave ran", function() return bufleave_count(s) > count end)
      s:settle()
      equal(fingerprint(s, window), zm, "zM folds after a capture")
      equal(view(s, window), zm_view, "view after a zM capture")
      s:keys("<C-w>t")
      s:settle()
      -- zC: every fold around a hunk line closed at once.
      s:keys("zR")
      go(s, line_of(s, "+line 28 one", line_of(s, " commit one")))
      s:keys("zC")
      s:settle()
      local zc = fingerprint(s, window)
      equal(#zc, 5, "zC closed section, commit, hunk and body: " .. vim.inspect(zc))
      count = bufleave_count(s)
      s:keys("<C-w>b")
      s:wait("BufLeave ran", function() return bufleave_count(s) > count end)
      s:settle()
      equal(fingerprint(s, window), zc, "zC folds after a capture")
      s:keys("<C-w>t")
      s:settle()
      s:keys("zM")
      s:settle()
      -- zr then behaves as it would have: one level opens.
      s:keys("zr")
      s:settle()
      local zr = fingerprint(s, window)
      expect(zr[1]:find("^6%-27,"), "zr opens the sections and only them: %s", zr[1])
    end,
  },
  {
    name = "status gaps edge: r keeps two windows' different nested folds, views and foldlevels",
    fixture = deep,
    run = function(s)
      s:open_status()
      expand_all(s)
      close_deep(s)
      local first = s:eval("vim.api.nvim_get_current_win()")
      s:keys(":split<CR>")
      s:settle()
      local second = s:eval("vim.api.nvim_get_current_win()")
      -- The second window: everything open but one hunk of commit one.
      s:keys("zR")
      s:settle()
      close(s, "@@", line_of(s, " commit one"))
      local before = { fingerprint(s, first), fingerprint(s, second) }
      expect(not vim.deep_equal(before[1], before[2]), "the windows differ")
      -- A render sets 'foldlevel' to 99 in every window on it.
      local function views()
        local a, b = view(s, first), view(s, second)
        return { { a[1], a[3] }, { b[1], b[3] } }
      end
      local before_views = views()
      for _, window in ipairs({ second, first }) do
        s:eval("vim.api.nvim_set_current_win(...)", window)
        s:press("r", "refresh")
        s:settle()
        equal({ fingerprint(s, first), fingerprint(s, second) }, before, "both windows' folds after r")
        equal(views(), before_views, "both windows' cursors and views after r")
      end
    end,
  },
  {
    name = "status gaps edge: 600 closed hunks nested in closed folds: capture and r stay fast",
    fixture = function(s)
      local body = {}
      for i = 1, 6000 do body[#body + 1] = "line " .. i end
      commit(s, "big.txt", table.concat(body, "\n") .. "\n", "base")
      for i = 5, 6000, 10 do body[i] = body[i] .. " changed" end
      s:write("big.txt", table.concat(body, "\n") .. "\n")
    end,
    run = function(s)
      s:open_status()
      local mark = s:render_mark()
      go(s, line_of(s, "M big.txt"))
      s:keys("=")
      s:wait_render(mark, "diff")
      s:settle()
      local function timed_r()
        local mark = s:render_mark()
        local start = vim.uv.hrtime()
        s:keys("r")
        s:wait_render(mark, "re-render")
        s:settle()
        return (vim.uv.hrtime() - start) / 1e6
      end
      local open_ms = timed_r()
      s:keys(":botright new<CR>")
      s:settle()
      s:keys("<C-w>t")
      s:settle()
      local function capture_ms()
        return s:eval([[(function()
          local start = vim.uv.hrtime()
          vim.cmd("wincmd b")
          local ms = (vim.uv.hrtime() - start) / 1e6
          vim.cmd("wincmd t")
          return ms
        end)()]])
      end
      local open_capture = capture_ms()
      s:keys("zM")
      s:settle()
      local window = s:eval("vim.api.nvim_get_current_win()")
      local before = fingerprint(s, window)
      local closed_capture = capture_ms()
      equal(fingerprint(s, window), before, "folds after the capture")
      local closed_ms = timed_r()
      io.stdout:write(("    capture: %.0f ms open, %.0f ms after zM; r: %.0f ms open, %.0f ms after zM\n")
        :format(open_capture, closed_capture, open_ms, closed_ms))
      local after = fingerprint(s, window)
      -- Section, file, then all 600 hunks closed. (A hunk's body is a fold
      -- of its own that zM closes too; it is remembered as its hunk, and
      -- not closed again: docs/iterations/0047.)
      equal({ after[1], after[2], after[3] }, { before[1], before[2], before[3] }, "the same folds closed after r")
      equal(select(2, after[3]:gsub(",", "")) + 1, 600, "600 hunks closed")
      expect(closed_capture < 1000, "capture took %.0f ms", closed_capture)
      expect(closed_ms < open_ms * 3 + 1000, "r with closed folds took %.0f ms over %.0f ms", closed_ms, open_ms)
    end,
  },
  {
    name = "status gaps edge: wiping and reopening status and branches leaves one SafeState autocmd each",
    fixture = unpushed,
    run = function(s)
      local function count() return s:eval("#vim.api.nvim_get_autocmds({ event = 'SafeState' })") end
      local baseline = count()
      s:open_status()
      for _ = 1, 3 do s:press("r") s:settle() end
      equal(count(), baseline + 1, "one for status, however many renders")
      for _ = 1, 10 do
        s:keys(":bwipeout<CR>")
        s:settle()
        s:open_status()
      end
      equal(count(), baseline + 1, "one for status after ten wipes")
      s:keys(":Git branch<CR>")
      s:wait("branches", function() return s:eval("vim.b.currantgit_title") == "branches" end)
      s:settle()
      for _ = 1, 5 do
        s:keys(":bwipeout<CR>")
        s:settle()
        s:keys(":Git branch<CR>")
        s:wait("branches", function() return s:eval("vim.b.currantgit_title") == "branches" end)
        s:settle()
      end
      equal(count(), baseline + 2, "and one for branches")
      -- And the idle loop is quiet: no render while nothing happens.
      local tick = s:eval("vim.b.changedtick")
      for _ = 1, 20 do s:eval("vim.b.changedtick") end
      vim.wait(200)
      equal(s:eval("vim.b.changedtick"), tick, "nothing re-rendered while idle")
    end,
  },
  {
    name = "status gaps edge: the R keys and footer follow zc zo za zR zM zv zx over commit rows",
    fixture = unpushed,
    run = function(s)
      s:open_status()
      local before = snapshot(s)
      local row = line_of(s, " add two")
      local mark = s:render_mark()
      go(s, row)
      s:keys("=")
      s:wait_render(mark, "diff")
      s:settle()
      local function on_commit()
        s:settle()
        local mapped = s:eval("vim.fn.maparg('Rw', 'n') ~= ''")
        local listed = footer(s):find("\nRw ", 1, true) ~= nil
        equal(listed, mapped, "footer and R keys agree")
        return mapped
      end
      go(s, line_of(s, "+second line"))
      expect(not on_commit(), "not on a commit row on a diff line")
      -- zc closes the hunk's body, then the hunk, then the commit's fold.
      local steps = 0
      while s:eval("vim.fn.foldclosed('.')") ~= row do
        expect(not on_commit(), "no R keys before the commit row shows")
        s:keys("zc")
        steps = steps + 1
        expect(steps < 6, "zc never reached the commit row")
      end
      expect(on_commit(), "zc: on the commit row")
      s:keys("zo")
      expect(not on_commit(), "zo: the hunk again")
      s:keys("za")
      expect(not on_commit(), "za opens or closes the hunk")
      s:keys("zR")
      expect(not on_commit(), "zR: the diff line")
      s:keys("zM")
      expect(not on_commit(), "zM: the section heading")
      equal(s:eval("vim.fn.foldclosed('.')"), line_of(s, "Unpushed to *"), "zM shows the heading")
      s:keys("zv")
      expect(not on_commit(), "zv: the diff line again")
      -- Now from a commit row with no diff.
      local one = line_of(s, " add one")
      go(s, one)
      expect(on_commit(), "on add one")
      s:keys("zM")
      expect(not on_commit(), "zM over add one: the heading")
      s:keys("zv")
      expect(on_commit(), "zv: add one again")
      s:keys("zM")
      expect(not on_commit(), "zM again")
      s:keys("zx")
      expect(on_commit(), "zx reapplies foldlevel 0, then zv: add one")
      equal(snapshot(s), before, "no fold key changed Git")
    end,
  },
  {
    name = "status gaps edge: following folds never acts for another window or buffer",
    fixture = unpushed,
    run = function(s)
      s:open_status()
      local status = s:eval("vim.api.nvim_get_current_buf()")
      local mark = s:render_mark()
      go(s, line_of(s, " add two"))
      s:keys("=")
      s:wait_render(mark, "diff")
      s:settle()
      local hunk = line_of(s, "+second line")
      go(s, hunk)
      local first = s:eval("vim.api.nvim_get_current_win()")
      -- A second window on status, on a commit row.
      s:keys(":split<CR>")
      s:settle()
      local second = s:eval("vim.api.nvim_get_current_win()")
      go(s, line_of(s, " add one"))
      s:settle()
      local function mapped() s:settle() return s:eval("vim.fn.maparg('Rw', 'n') ~= ''") end
      expect(mapped(), "second window: on a commit row")
      s:keys("<C-w>j")
      s:wait("first window", function() return s:eval("vim.api.nvim_get_current_win()") == first end)
      expect(not mapped(), "first window: on a diff line, so no R keys")
      s:keys("<C-w>k")
      s:wait("second window", function() return s:eval("vim.api.nvim_get_current_win()") == second end)
      expect(mapped(), "second window again: R keys back")
      -- A third window on a file; fold the first window from there.
      s:keys(":botright new<CR>")
      s:settle()
      s:keys(":setlocal buftype=nofile<CR>")
      s:settle()
      local scratch = s:eval("vim.api.nvim_get_current_buf()")
      local tick = s:eval("vim.api.nvim_buf_get_changedtick(...)", status)
      s:keys(":call win_execute(" .. first .. ", 'normal! zczczc')<CR>")
      s:settle()
      equal(s:eval("vim.api.nvim_get_current_buf()"), scratch, "still in the scratch window")
      equal(s:eval("vim.api.nvim_buf_get_changedtick(...)", status), tick, "status not re-rendered for another window")
      equal(s:eval("vim.api.nvim_buf_get_lines(0, 0, -1, false)"), { "" }, "the scratch buffer untouched")
      s:keys(":" .. "call win_gotoid(" .. first .. ")<CR>")
      s:wait("first window", function() return s:eval("vim.api.nvim_get_current_win()") == first end)
      equal(s:eval("vim.fn.foldclosed('.')"), line_of(s, " add two"), "the commit's fold closed over the cursor")
      expect(mapped(), "back in the first window: R keys for the commit row it shows")
      expect(footer(s):find("\nRw ", 1, true), "and its footer")
      -- A cmdline window and Visual mode on status: nothing breaks, and
      -- the keys are right once back in Normal mode.
      s:keys("q:")
      s:settle()
      equal(s:eval("vim.fn.getcmdwintype()"), ":", "in the cmdline window")
      s:keys(":quit<CR>")
      s:settle()
      s:wait("back from the cmdline window", function() return s:eval("vim.fn.getcmdwintype()") == "" end)
      expect(mapped(), "still on the commit row")
      -- Visual mode moves the cursor to a closed fold's start; whatever
      -- row is shown once back in Normal mode, the keys are its.
      local function commit_shown()
        local start = s:eval("vim.fn.foldclosed('.')")
        local line = s:lines()[start ~= -1 and start or s:eval("vim.fn.line('.')")]
        return line:match("^%x%x%x%x%x%x%x ") ~= nil
      end
      s:keys("zR")
      go(s, hunk)
      for _, keys in ipairs({ "Vzc", "Vzc", "Vzo", "VzO", "Vzc" }) do
        s:keys(keys)
        s:settle()
        s:keys("<Esc>")
        equal(mapped(), commit_shown(), "R keys after " .. keys .. "<Esc>")
      end
    end,
  },
  {
    name = "status gaps edge: Visual R with counts, registers, blockwise and gv in status and the log",
    fixture = unpushed,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      local function try(keys)
        s:eval("(function() vim.v.errmsg = '' vim.cmd('messages clear') end)()")
        -- The footer follows the cursor; the rows above it must not change.
        local function body()
          local lines = s:lines()
          for index, line in ipairs(lines) do
            if line == "Available actions" then return vim.list_slice(lines, 1, index - 1) end
          end
          return lines
        end
        local lines = body()
        s:keys(keys)
        s:wait("explained after " .. keys, function()
          return s:mode().mode == "n" and messages(s):find("R acts on one row", 1, true) ~= nil
        end)
        equal(s:eval("vim.v.errmsg"), "", "no error after " .. keys)
        equal(body(), lines, "rows unchanged after " .. keys)
      end
      go(s, line_of(s, " add one"))
      for _, keys in ipairs({ "VR", "3VR", "Vj3R", "<C-v>jR", "vR", "V\"aR" }) do try(keys) end
      go(s, line_of(s, " add one"))
      try("VjR")
      s:keys("gv")
      s:wait("gv", function() return s:mode().mode == "V" end)
      local commit_row = line_of(s, " add one")
      equal(s:eval("{ vim.fn.line('v'), vim.fn.line('.') }"), { commit_row, commit_row + 1 }, "gv selects what VjR did")
      s:keys("<Esc>")
      s:keys(":Git log<CR>")
      s:wait("log", function() return s:eval("vim.b.currantgit_title") == "log" end)
      s:settle()
      for _, keys in ipairs({ "VR", "2VR", "<C-v>R" }) do try(keys) end
      s:settle()
      equal(snapshot(s), before, "nothing in Git changed")
    end,
  },
  {
    name = "status gaps edge: a hunk closed under one commit leaves the same-numbered hunk under another open",
    fixture = deep,
    run = function(s)
      s:open_status()
      expand_all(s)
      -- a.txt's first hunk in each commit is diff:hunk:1 of its own diff.
      local two = line_of(s, " commit two")
      local one = line_of(s, " commit one")
      close(s, "@@", two)
      expect(not closed(s, " commit one"), "commit one open")
      local function hunk_closed(from) local line = line_of(s, "@@", from) return s:eval("vim.fn.foldclosed(" .. line .. ")") == line end
      expect(not hunk_closed(one), "commit one's first hunk open before r")
      s:press("r", "refresh")
      s:settle()
      expect(hunk_closed(line_of(s, " commit two")), "commit two's first hunk still closed")
      expect(not hunk_closed(line_of(s, " commit one")), "commit one's first hunk still open")
    end,
  },
  {
    name = "status gaps edge: s from a window on status keeps the other window's folds where they were",
    fixture = deep,
    run = function(s)
      s:open_status()
      expand_all(s)
      local before = snapshot(s)
      local first = s:eval("vim.api.nvim_get_current_win()")
      s:keys(":split<CR>")
      s:settle()
      local second = s:eval("vim.api.nvim_get_current_win()")
      -- The second window: commit two closed, and inside it its first hunk.
      close(s, "@@", line_of(s, " commit two"))
      close(s, " commit two")
      s:keys("<C-w>j")
      s:wait("first window", function() return s:eval("vim.api.nvim_get_current_win()") == first end)
      -- Staging a.txt from the first window moves every row below it.
      go(s, line_of(s, "M a.txt"))
      s:press("s", "staged")
      s:settle()
      equal(s:git({ "diff", "--cached", "--name-only" }), "a.txt", "only a.txt staged")
      equal(s:git({ "diff", "--name-only" }), "b.txt", "b.txt still unstaged")
      local two = line_of(s, " commit two")
      equal(fingerprint(s, first), { "" }, "the first window: nothing closed")
      local shown = fingerprint(s, second)
      local fold_end = s:eval("vim.api.nvim_win_call(..., function() return vim.fn.foldclosedend(" .. two .. ") end)", second)
      equal(shown[1], two .. "-" .. fold_end, "the second window: commit two closed")
      expect(shown[2] and shown[2]:find("^" .. line_of(s, "@@", two) .. "%-"), "and its first hunk inside: %s", vim.inspect(shown))
      equal(#shown, 3, "and nothing else")
      s:git({ "reset", "-q" })
      equal(snapshot(s), before, "after unstaging again, as before")
    end,
  },
  {
    name = "status gaps edge: diff view in two windows: s in one keeps the other's closed hunk on its hunk",
    fixture = function(s)
      local body = {}
      for i = 1, 40 do body[#body + 1] = "line " .. i end
      commit(s, "f.txt", table.concat(body, "\n") .. "\n", "base")
      body[2], body[20], body[38] = "one", "two", "three"
      s:write("f.txt", table.concat(body, "\n") .. "\n")
    end,
    run = function(s)
      s:open_status()
      s:search("f.txt")
      s:keys("d")
      s:wait("diff", function() return s:eval("vim.b.currantgit_title") == "diff" and line_of(s, "@@") ~= nil end)
      s:settle()
      local first = s:eval("vim.api.nvim_get_current_win()")
      s:keys(":split<CR>")
      s:settle()
      local second = s:eval("vim.api.nvim_get_current_win()")
      -- The second window: the third hunk closed, its body closed first.
      local third = line_of(s, "+three")
      go(s, third)
      s:keys("zc")
      s:settle()
      s:keys("zc")
      s:settle()
      local hunk = s:eval("vim.fn.foldclosed('.')")
      equal(s:lines()[hunk]:sub(1, 2), "@@", "the hunk closed")
      s:keys("<C-w>j")
      s:wait("first window", function() return s:eval("vim.api.nvim_get_current_win()") == first end)
      go(s, line_of(s, "+one"))
      s:press("s", "staged")
      s:settle()
      equal(select(2, s:git({ "diff", "--cached" }):gsub("\n@@", "")), 1, "one hunk staged")
      expect(s:git({ "diff", "--cached" }):find("+one", 1, true), "the first")
      equal(fingerprint(s, first), { "" }, "the first window: nothing closed")
      local shown = fingerprint(s, second)
      local now = line_of(s, "+three")
      local hunk_now = (function() local l = now; local lines = s:lines(); while l > 1 and lines[l]:sub(1, 2) ~= "@@" do l = l - 1 end return l end)()
      equal(shown[1]:match("^(%d+)%-"), tostring(hunk_now), "the second window: the +three hunk closed: " .. vim.inspect(shown))
      -- Its body, closed first, is remembered too (docs/iterations/0048):
      -- the hunk's fold, then the body's from the row below the @@ row.
      local hunk_end = shown[1]:match("%-(%d+)$")
      equal(shown, { hunk_now .. "-" .. hunk_end, (hunk_now + 1) .. "-" .. hunk_end, "" },
        "it, its body and nothing else: " .. vim.inspect(shown))
    end,
  },
}
