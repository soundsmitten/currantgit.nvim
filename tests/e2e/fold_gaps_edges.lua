-- Adversarial edges for iteration 0048 (hunk body folds, Visual/Select R).

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function line_of(s, needle, from)
  for index, line in ipairs(s:lines()) do
    if index >= (from or 1) and line:find(needle, 1, true) then return index end
  end
end

local function closed_at(s, line) return s:eval("vim.fn.foldclosed(" .. line .. ")") end

local function fold_start(s, needle, from)
  return closed_at(s, assert(line_of(s, needle, from), needle .. " not shown"))
end

local function commit(s, name, text, subject)
  s:write(name, text)
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", subject })
end

local function numbered(prefix, count)
  local lines = {}
  for i = 1, count do lines[#lines + 1] = prefix .. " " .. i end
  return lines
end

-- main is one commit ahead of origin/main; that commit changes two files
-- with a multi-line hunk each.
local function unpushed(s)
  commit(s, "a.txt", table.concat(numbered("a", 10), "\n") .. "\n", "base")
  s:write("b.txt", table.concat(numbered("b", 10), "\n") .. "\n")
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "base b" })
  s:git({ "config", "remote.origin.url", s.dir .. "/origin.git" })
  s:git({ "config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*" })
  s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
  s:git({ "config", "branch.main.remote", "origin" })
  s:git({ "config", "branch.main.merge", "refs/heads/main" })
  local a, b = numbered("a", 10), numbered("b", 10)
  a[5] = "a changed"
  b[5] = "b changed"
  s:write("a.txt", table.concat(a, "\n") .. "\n")
  s:write("b.txt", table.concat(b, "\n") .. "\n")
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "change both" })
end

-- Three modified files, nothing expanded.
local function three_files(s)
  for _, name in ipairs({ "a.txt", "b.txt", "c.txt" }) do s:write(name, name .. "\n") end
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "base" })
  for _, name in ipairs({ "a.txt", "b.txt", "c.txt" }) do s:write(name, name .. " changed\n") end
end

-- Two files, each with two hunks far apart.
local function two_files(s)
  for _, name in ipairs({ "a", "b" }) do
    s:write(name .. ".txt", table.concat(numbered(name, 30), "\n") .. "\n")
  end
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "base" })
  for _, name in ipairs({ "a", "b" }) do
    local lines = numbered(name, 30)
    lines[2] = name .. " first"
    lines[28] = name .. " second"
    s:write(name .. ".txt", table.concat(lines, "\n") .. "\n")
  end
end

-- diff.suppressBlankEmpty prints a blank context line as an empty line
-- (git-config(1)), which the diff parser gives level 0: the hunk's body is
-- cut into pieces, each a fold that starts on a row of the same hunk.
local function blank_context(s)
  s:write("f.txt", "l1\nl2\nl3\n\nl5\nl6\n\nl8\nl9\nl10\nl11\nl12\nl13\nl14\nl15\nl16\nl17\nl18\nl19\nl20\n")
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "base" })
  s:write("f.txt", "l1\nl2\nL3\n\nl5\nL6\n\nl8\nl9\nl10\nl11\nl12\nl13\nl14\nl15\nl16\nl17\nl18\nL19\nl20\n")
  s:git({ "config", "diff.suppressBlankEmpty", "true" })
end

return {
  {
    name = "fold gaps edge: with blank context lines, a closed body closes only its own piece after a render",
    fixture = blank_context,
    run = function(s)
      s:open_status()
      s:search("f.txt")
      s:keys("d")
      s:wait("diff", function() return line_of(s, "+L19") ~= nil end)
      s:settle()
      local header = line_of(s, "@@ -1,")
      s:keys((header + 2) .. "Gzc")
      s:wait("body closed", function() return closed_at(s, header + 2) == header + 1 end)
      equal(fold_start(s, " l5"), -1, "the next piece open")
      s:search("@@ -16")
      s:press("s")
      s:wait("second hunk gone", function() return line_of(s, "+L19") == nil end)
      s:settle()
      header = line_of(s, "@@ -1,")
      equal(closed_at(s, header + 1), header + 1, "the closed piece still closed")
      equal(closed_at(s, header), -1, "the @@ row shown")
      equal(fold_start(s, " l5"), -1, "the next piece still open")
      equal(fold_start(s, " l8"), -1, "the last piece still open")
    end,
  },
  {
    name = "fold gaps edge: a closed hunk body in a status commit diff stays closed on r, and only it",
    fixture = unpushed,
    run = function(s)
      s:open_status()
      s:search(" change both")
      s:keys("=")
      s:wait("commit diff", function() return line_of(s, "+b changed") ~= nil end)
      s:settle()
      local body = line_of(s, " b 3")
      s:keys(body .. "Gzc")
      s:wait("body closed", function() return fold_start(s, " b 3") == line_of(s, "@@", line_of(s, "b.txt")) + 1 end)
      s:keys("gg")
      s:press("r")
      s:settle()
      local header = line_of(s, "@@", line_of(s, "+++ b/b.txt"))
      equal(fold_start(s, " b 3"), header + 1, "b's body still closed")
      equal(closed_at(s, header), -1, "b's @@ row shown")
      equal(fold_start(s, " a 3"), -1, "a's body open")
      equal(fold_start(s, " change both"), -1, "the commit row's fold open")
    end,
  },
  {
    name = "fold gaps edge: a closed run of file rows in status closes the same rows after r",
    fixture = three_files,
    run = function(s)
      s:open_status()
      s:search("M b.txt")
      s:keys("zc")
      s:wait("rows closed", function() return fold_start(s, "M b.txt") == line_of(s, "M a.txt") end)
      local before = { closed_at(s, line_of(s, "M a.txt")), s:eval("vim.fn.foldclosedend(" .. line_of(s, "M a.txt") .. ")") }
      s:keys("gg")
      s:press("r")
      s:settle()
      local a = line_of(s, "M a.txt")
      equal({ closed_at(s, a), s:eval("vim.fn.foldclosedend(" .. a .. ")") }, before, "same rows closed")
      equal(fold_start(s, "Unstaged"), -1, "the section heading shown")
    end,
  },
  {
    name = "fold gaps edge: a closed body in the second file of a whole-repo diff survives staging in the first",
    fixture = two_files,
    run = function(s)
      s:keys(":Git diff<CR>")
      s:wait("diff", function() return line_of(s, "+b second") ~= nil end)
      s:settle()
      local b_second = line_of(s, "@@", line_of(s, "+b first"))
      s:keys((b_second + 2) .. "Gzc")
      s:wait("body closed", function() return closed_at(s, b_second + 2) == b_second + 1 end)
      s:search("+a first")
      s:press("s")
      s:wait("a first gone", function() return line_of(s, "+a first") == nil end)
      s:settle()
      local header = line_of(s, "@@", line_of(s, "+b first"))
      equal(closed_at(s, header + 1), header + 1, "b's second body still closed")
      equal(closed_at(s, header), -1, "its @@ row shown")
      equal(fold_start(s, "+a second"), -1, "a's other hunk open")
      equal(fold_start(s, "+b first"), -1, "b's first hunk open")
    end,
  },
  {
    name = "fold gaps edge: body, file and section all closed in status come back nested after r",
    fixture = two_files,
    run = function(s)
      s:open_status()
      s:search("M b.txt")
      s:keys("=")
      s:wait("inline diff", function() return line_of(s, "+b second") ~= nil end)
      s:settle()
      local body = line_of(s, " b 27")
      s:keys(body .. "Gzc")
      local header = line_of(s, "@@ -25")
      s:wait("body closed", function() return fold_start(s, " b 27") == header + 1 end)
      s:keys(line_of(s, "M b.txt") .. "Gzc")
      s:wait("file closed", function() return fold_start(s, "M b.txt") == line_of(s, "M b.txt") end)
      s:keys(line_of(s, "Unstaged") .. "Gzc")
      s:wait("section closed", function() return fold_start(s, "Unstaged") == line_of(s, "Unstaged") end)
      s:keys("gg")
      s:press("r")
      s:settle()
      local section = line_of(s, "Unstaged")
      equal(fold_start(s, "Unstaged"), section, "section closed")
      s:keys(section .. "Gzo")
      s:wait("section open", function() return fold_start(s, "Unstaged") == -1 end)
      equal(fold_start(s, "M b.txt"), line_of(s, "M b.txt"), "file closed")
      equal(fold_start(s, "M a.txt"), -1, "a's row shown")
      s:keys(line_of(s, "M b.txt") .. "Gzo")
      s:wait("file open", function() return fold_start(s, "M b.txt") == -1 end)
      header = line_of(s, "@@ -25")
      equal(fold_start(s, " b 27"), header + 1, "body closed")
      equal(closed_at(s, header), -1, "@@ row shown")
      equal(fold_start(s, "+b first"), -1, "the other hunk open")
    end,
  },
  {
    name = "fold gaps edge: a closed body in a status inline diff survives staging the hunk above it",
    fixture = two_files,
    run = function(s)
      s:open_status()
      s:search("M a.txt")
      s:keys("=")
      s:wait("inline diff", function() return line_of(s, "+a second") ~= nil end)
      s:settle()
      local header = line_of(s, "@@ -25")
      s:keys((header + 2) .. "Gzc")
      s:wait("body closed", function() return closed_at(s, header + 2) == header + 1 end)
      s:search("@@ -1,")
      s:press("s")
      s:wait("first hunk staged", function() return line_of(s, "Staged") ~= nil end)
      s:settle()
      local unstaged = line_of(s, "Unstaged")
      header = line_of(s, "@@ -25", unstaged)
      equal(closed_at(s, header + 1), header + 1, "the body still closed")
      equal(closed_at(s, header), -1, "its @@ row shown")
      equal(fold_start(s, "M b.txt"), -1, "b's row shown")
      equal(s:git({ "diff", "--cached", "--stat" }):match("a.txt") ~= nil, true, "a's first hunk staged")
    end,
  },
  {
    name = "fold gaps edge: Select-mode typing and normal R keys still behave around the s-mode R map",
    fixture = unpushed,
    run = function(s)
      s:open_status()
      equal(s:eval("vim.fn.maparg('R', 'n', false, true).desc ~= nil"), true, "normal R still mapped")
      s:search(" change both")
      s:settle()
      local n_map = s:eval("vim.fn.maparg('Ri', 'n', false, true).lhs")
      equal(n_map, "Ri", "Ri mapped on the commit row")
      s:keys("ghR")
      s:wait("explained", function()
        return s:eval("vim.api.nvim_exec2('messages', { output = true }).output"):find("R acts on one row", 1, true) ~= nil
      end)
      equal(s:mode().mode, "n", "back in Normal mode")
      equal(s:eval("vim.fn.maparg('Ri', 'n', false, true).lhs"), "Ri", "Ri still mapped")
      -- A Select map is buffer-local: other buffers keep Vim's Select R.
      s:keys(":enew<CR>")
      s:settle()
      s:eval("vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'hello' })")
      s:keys("0ghRx<Esc>")
      s:wait("replaced", function() return s:eval("vim.api.nvim_get_current_line()") == "Rxello" end)
    end,
  },
}
