-- Two gaps left by iterations 0047 (docs/iterations/0048): a fold closed
-- inside a hunk (its body, below the @@ row) reopened on a re-render; and
-- Visual or Select `R` in the diff and branches views, and Select `R` in
-- status and the log, hit Vim's E21 on a read-only buffer.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function line_of(s, needle)
  for index, line in ipairs(s:lines()) do
    if line:find(needle, 1, true) then return index end
  end
end

local function fold_start(s, needle)
  local line = assert(line_of(s, needle), needle .. " not shown")
  return s:eval("vim.fn.foldclosed(" .. line .. ")")
end

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end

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

local function branches(s)
  s:write("a.txt", "a\n")
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "base" })
  s:git({ "branch", "other" })
end

-- Closes the fold of a hunk's body from one of its lines: the @@ row
-- stays shown, its body is one closed fold below it.
local function close_body(s, header, body_line)
  s:keys(line_of(s, body_line) .. "Gzc")
  s:wait("body closed", function()
    local header_line = line_of(s, header)
    return fold_start(s, body_line) == header_line + 1
  end)
  equal(fold_start(s, header), -1, "the @@ row itself is shown")
end

local function visual_R_explained(s, keys, label)
  s:eval("(function() vim.v.errmsg = ''; vim.cmd('messages clear') end)()")
  local before = s:eval("vim.api.nvim_buf_get_lines(0, 0, -1, false)")
  s:keys(keys)
  s:wait(label .. " explained", function() return messages(s):find("R acts on one row", 1, true) ~= nil end)
  equal(s:eval("vim.v.errmsg"), "", label .. ": no error")
  equal(s:mode().mode, "n", label .. ": back in Normal mode")
  equal(s:eval("vim.api.nvim_buf_get_lines(0, 0, -1, false)"), before, label .. ": buffer unchanged")
end

return {
  {
    name = "fold gaps: a closed hunk body in the diff view stays closed when another hunk is staged",
    fixture = two_hunks,
    run = function(s)
      s:open_status()
      s:search("f.txt")
      s:keys("d")
      s:wait("diff", function() return line_of(s, "+second change") ~= nil end)
      close_body(s, "@@ -25", " line 27")
      s:search("@@ -1,")
      local mark = s:render_mark()
      s:keys("s")
      s:wait_render(mark, "render after s")
      s:wait("first hunk gone", function() return line_of(s, "+first change") == nil end)
      s:settle()
      equal(fold_start(s, " line 27"), line_of(s, "@@ -25") + 1, "the body is still closed")
      equal(fold_start(s, "@@ -25"), -1, "the @@ row still shown")
    end,
  },
  {
    name = "fold gaps: a closed hunk body in a status inline diff stays closed on r",
    fixture = two_hunks,
    run = function(s)
      s:open_status()
      s:search("f.txt")
      s:keys("=")
      s:wait("inline diff", function() return line_of(s, "+second change") ~= nil end)
      close_body(s, "@@ -25", " line 27")
      s:keys("gg")
      s:press("r")
      s:settle()
      equal(fold_start(s, " line 27"), line_of(s, "@@ -25") + 1, "the body is still closed")
      equal(fold_start(s, "@@ -25"), -1, "the @@ row still shown")
      equal(fold_start(s, "+first change"), -1, "the other hunk's body open")
    end,
  },
  {
    name = "fold gaps: a closed body inside a closed hunk is remembered, and only that hunk's",
    fixture = two_hunks,
    run = function(s)
      s:open_status()
      s:search("f.txt")
      s:keys("=")
      s:wait("inline diff", function() return line_of(s, "+second change") ~= nil end)
      close_body(s, "@@ -25", " line 27")
      s:keys(line_of(s, "@@ -25") .. "Gzc")
      s:wait("hunk closed", function() return fold_start(s, "@@ -25") == line_of(s, "@@ -25") end)
      s:keys("gg")
      s:press("r")
      s:settle()
      local header = line_of(s, "@@ -25")
      equal(fold_start(s, "@@ -25"), header, "the hunk still closed")
      s:keys(header .. "Gzo")
      s:wait("hunk open", function() return fold_start(s, "@@ -25") == -1 end)
      equal(fold_start(s, " line 27"), header + 1, "its body still closed")
      equal(fold_start(s, "+first change"), -1, "the first hunk's body open")
    end,
  },
  {
    name = "fold gaps: Visual and Select R in the diff view say what R does, with no E21",
    fixture = two_hunks,
    run = function(s)
      s:open_status()
      s:search("f.txt")
      s:keys("d")
      s:wait("diff", function() return line_of(s, "+second change") ~= nil end)
      s:search("+second change")
      visual_R_explained(s, "VR", "Visual R")
      visual_R_explained(s, "ghR", "Select R")
      expect(s:git({ "diff", "--cached" }) == "", "nothing staged")
    end,
  },
  {
    name = "fold gaps: Visual and Select R in the branch list say what R does, with no E21",
    fixture = branches,
    run = function(s)
      s:keys(":Git branch<CR>")
      s:wait("branches", function() return s:eval("vim.b.currantgit_title") == "branches" end)
      s:settle()
      s:search("other")
      visual_R_explained(s, "VR", "Visual R")
      visual_R_explained(s, "ghR", "Select R")
      expect(s:git({ "branch", "--list", "other" }) ~= "", "other still there")
    end,
  },
  {
    name = "fold gaps: Visual and Select R in the activity view say what R does, with no E21",
    fixture = branches,
    run = function(s)
      s:open_status()
      s:keys(":GitActivity<CR>")
      s:wait("activity", function() return s:eval("vim.b.currantgit_title") == "activity" end)
      s:settle()
      s:keys("gg")
      visual_R_explained(s, "VR", "Visual R")
      visual_R_explained(s, "ghR", "Select R")
    end,
  },
  {
    name = "fold gaps: Select R in status and the log says what R does, with no E21",
    fixture = branches,
    run = function(s)
      s:open_status()
      s:search("Branch: main")
      visual_R_explained(s, "ghR", "Select R in status")
      s:keys(":Git log<CR>")
      s:wait("log", function() return s:eval("vim.b.currantgit_title") == "log" end)
      s:settle()
      s:keys("ggj")
      visual_R_explained(s, "ghR", "Select R in the log")
    end,
  },
}
