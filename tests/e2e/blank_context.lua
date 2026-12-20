-- diff.suppressBlankEmpty prints a blank context line as an empty line,
-- not " " (git-config(1)). A hunk's rows are counted from its @@ header,
-- so such a line is still part of its hunk: in its fold, and staged with it
-- (docs/iterations/0049). Each staging check runs with the setting on and
-- off, and compares the index with the file Git itself would make.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function line_of(s, needle, after)
  for index, line in ipairs(s:lines()) do
    if index > (after or 0) and line == needle then return index end
  end
end

local function line_with(s, needle)
  for index, line in ipairs(s:lines()) do
    if line:find(needle, 1, true) then return index end
  end
end

local function fold_end(s, line) return s:eval("vim.fn.foldclosedend(" .. line .. ")") end

-- Blank lines every third line; edits at the top, middle and bottom, so
-- each hunk has blank context lines, and the last one ends on one.
local BASE, NEW = {}, {}
for i = 1, 40 do
  BASE[i] = (i % 3 == 0) and "" or ("l" .. i)
  NEW[i] = BASE[i]
end
NEW[2], NEW[20], NEW[38] = "L2", "L20", "L38"
local function text(lines) return table.concat(lines, "\n") .. "\n" end
-- The file with only some of the edits.
local function only(...)
  local lines = vim.deepcopy(BASE)
  for _, i in ipairs({ ... }) do lines[i] = NEW[i] end
  return text(lines)
end

local function fixture(suppress)
  return function(s)
    s:write("f.txt", text(BASE))
    s:git({ "add", "." })
    s:git({ "commit", "-q", "-m", "base" })
    s:write("f.txt", text(NEW))
    s:git({ "config", "diff.suppressBlankEmpty", suppress and "true" or "false" })
  end
end

local function open_diff(s)
  s:open_status()
  s:search("f.txt")
  s:keys("d")
  s:wait("diff", function() return line_with(s, "+L38") ~= nil end)
  s:settle()
end

local function headers(s)
  local found = {}
  for index, line in ipairs(s:lines()) do
    if line:sub(1, 2) == "@@" then found[#found + 1] = index end
  end
  return found
end

local function index_text(s) return s:git({ "show", ":f.txt" }) .. "\n" end

local scenarios = {
  {
    name = "blank context: with suppressBlankEmpty, the diff shows empty context lines (the fixture is real)",
    fixture = fixture(true),
    run = function(s)
      open_diff(s)
      local first = headers(s)[1]
      expect(line_of(s, "", first) and line_of(s, "", first) < headers(s)[2], "an empty line inside the first hunk")
    end,
  },
  {
    name = "blank context: with suppressBlankEmpty, zc on an @@ row folds the whole hunk in the diff view",
    fixture = fixture(true),
    run = function(s)
      open_diff(s)
      local rows = headers(s)
      for index, header in ipairs(rows) do
        s:keys(header .. "Gzc")
        s:wait("hunk " .. index .. " closed", function() return s:eval("vim.fn.foldclosed(" .. header .. ")") == header end)
        local last = rows[index + 1] and rows[index + 1] - 1 or #vim.tbl_filter(function() return true end, s:lines())
        -- The last hunk's fold stops at its last row, before the blank
        -- line the parser adds after the diff.
        if not rows[index + 1] then last = line_with(s, " l40") end
        equal(fold_end(s, header), last, "hunk " .. index .. " folds to its last row")
        s:keys("zo")
      end
    end,
  },
  {
    name = "blank context: with suppressBlankEmpty, zc on an @@ row folds the whole hunk in a status inline diff",
    fixture = fixture(true),
    run = function(s)
      s:open_status()
      s:search("f.txt")
      s:keys("=")
      s:wait("inline diff", function() return line_with(s, "+L38") ~= nil end)
      s:settle()
      local rows = headers(s)
      s:keys(rows[1] .. "Gzc")
      s:wait("closed", function() return s:eval("vim.fn.foldclosed(" .. rows[1] .. ")") == rows[1] end)
      equal(fold_end(s, rows[1]), rows[2] - 1, "the first hunk folds to the row before the next @@")
      s:keys("zo" .. rows[3] .. "Gzc")
      s:wait("closed", function() return s:eval("vim.fn.foldclosed(" .. rows[3] .. ")") == rows[3] end)
      equal(fold_end(s, rows[3]), line_with(s, " l40"), "the last hunk folds to its last row")
      equal(s:eval("vim.fn.foldclosed(" .. line_with(s, "Unstaged changes") .. ")"), -1, "the section open")
    end,
  },
  {
    name = "blank context: with suppressBlankEmpty, lines past an empty context line keep their diff colors",
    fixture = fixture(true),
    run = function(s)
      open_diff(s)
      local function line_hl(needle)
        return s:eval([[(function(row)
          for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, { row, 0 }, { row, -1 }, { details = true })) do
            if m[4].line_hl_group then return m[4].line_hl_group end
          end
          return ""
        end)(...)]], line_with(s, needle) - 1)
      end
      expect(line_of(s, "", line_with(s, "@@ -17")) < line_with(s, "+L20"), "an empty row before +L20")
      equal(line_hl("+L20"), "CurrantGitDiffAdd", "+L20 has the add background")
      equal(line_hl("-l20"), "CurrantGitDiffDelete", "-l20 has the delete background")
    end,
  },
}

for _, suppress in ipairs({ true, false }) do
  local setting = suppress and "on" or "off"
  vim.list_extend(scenarios, {
    {
      name = "blank context (" .. setting .. "): s on an empty context line stages that hunk only",
      fixture = fixture(suppress),
      run = function(s)
        open_diff(s)
        local rows = headers(s)
        -- The blank line just below L20 (line 21 is "l21", 21 % 3 == 0 is blank).
        local blank = line_with(s, "+L20") + 1
        while s:lines()[blank] ~= "" and s:lines()[blank] ~= " " do blank = blank + 1 end
        expect(blank < (rows[3] or math.huge), "a blank row inside the middle hunk")
        s:keys(blank .. "G")
        s:press("s")
        s:settle()
        equal(index_text(s), only(20), "only the middle edit staged")
        equal(s:read("f.txt"), text(NEW), "the worktree untouched")
      end,
    },
    {
      name = "blank context (" .. setting .. "): s on the last hunk, which ends on a blank line, stages it",
      fixture = fixture(suppress),
      run = function(s)
        open_diff(s)
        s:keys(line_with(s, " l40") .. "G")
        s:press("s")
        s:settle()
        equal(index_text(s), only(38), "only the last edit staged")
      end,
    },
    {
      name = "blank context (" .. setting .. "): Visual s over a hunk, then s and u, stage and unstage the right edits",
      fixture = fixture(suppress),
      run = function(s)
        open_diff(s)
        local rows = headers(s)
        s:keys(rows[1] .. "G")
        s:keys("V" .. (rows[2] - 1) .. "G")
        s:press("s")
        s:settle()
        equal(index_text(s), only(2), "the first edit staged")
        open_diff(s)
        s:keys(line_with(s, "+L38") .. "G")
        s:press("s")
        s:settle()
        equal(index_text(s), only(2, 38), "and then the last")
        s:keys(":Git diff --cached<CR>")
        s:wait("staged diff", function() return line_with(s, "+L38") ~= nil end)
        s:settle()
        s:keys(line_with(s, "+L2") .. "G")
        s:press("u")
        s:settle()
        equal(index_text(s), only(38), "u unstages the first again")
      end,
    },
  })
end

return scenarios
