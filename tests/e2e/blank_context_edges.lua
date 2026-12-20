-- Edges of counting a hunk's rows from its @@ header (docs/iterations/0049).
-- Visual `s`/`u` join hunks into one patch: with diff.suppressBlankEmpty a
-- hunk whose last row is a blank context line ends on an empty line, which
-- is a row of the hunk, not padding to drop. Combined diffs (`@@@`, a merge
-- in progress) are for review, not `git apply` (git-diff(1)): their hunks
-- are not stageable, and a `diff --cc` header starts a new file.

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

-- f.txt: blank every fourth line. Edits at 5 (its hunk ends on the blank
-- line 8), 15 (its hunk starts on the blank line 12) and 25 (ends on the
-- blank line 28). g.txt's only hunk ends on its blank last line.
local BASE = {}
for i = 1, 30 do BASE[i] = (i % 4 == 0) and "" or ("l" .. i) end
local G_BASE, G_NEW = "a\nb\nc\n\n", "a\nB\nc\n\n"
local function text(lines) return table.concat(lines, "\n") .. "\n" end
local function f_with(...)
  local lines = vim.deepcopy(BASE)
  for _, i in ipairs({ ... }) do lines[i] = "L" .. i end
  return text(lines)
end

local function fixture(suppress)
  return function(s)
    s:write("f.txt", text(BASE))
    s:write("g.txt", G_BASE)
    s:git({ "add", "." })
    s:git({ "commit", "-q", "-m", "base" })
    s:write("f.txt", f_with(5, 15, 25))
    s:write("g.txt", G_NEW)
    s:git({ "config", "diff.suppressBlankEmpty", suppress and "true" or "false" })
  end
end

-- Blob IDs, not text: the harness trims Git's output, and g.txt ends on a
-- blank line.
local function blob(content)
  return vim.trim(vim.system({ "git", "hash-object", "--stdin" }, { stdin = content, text = true }):wait().stdout)
end
local function index_of(s, path) return s:git({ "rev-parse", ":" .. path }) end

local function git_diff(s, args, needle)
  s:keys(":Git " .. args .. "<CR>")
  s:wait(args, function() return s:eval("vim.b.currantgit_title") == "diff" and line_with(s, needle) ~= nil end)
  s:settle()
end

local scenarios = {}
for _, suppress in ipairs({ true, false }) do
  local setting = suppress and "on" or "off"
  vim.list_extend(scenarios, {
    {
      name = "blank context edge (" .. setting .. "): Visual s stages hunks that end on a blank context line",
      fixture = fixture(suppress),
      run = function(s)
        s:open_status()
        git_diff(s, "diff", "+B")
        -- The f.txt hunks for the edits at 5 and 15; the one at 25 stays.
        local first, third = line_with(s, "@@ -2,"), line_with(s, "@@ -22,")
        expect(first and third, "the f.txt hunks")
        s:keys(first .. "GV" .. (third - 1) .. "G")
        s:press("s")
        s:settle()
        equal(index_of(s, "f.txt"), blob(f_with(5, 15)), "the edits at 5 and 15 staged, not 25")
        equal(index_of(s, "g.txt"), blob(G_BASE), "g.txt not staged")
        -- Then the last f.txt hunk and g.txt's, both ending on a blank line.
        local last = line_with(s, "@@ -22,")
        s:keys(last .. "GVG")
        s:press("s")
        s:settle()
        equal(index_of(s, "f.txt"), blob(f_with(5, 15, 25)), "all of f.txt staged")
        equal(index_of(s, "g.txt"), blob(G_NEW), "g.txt staged")
        equal(s:read("f.txt"), f_with(5, 15, 25), "the worktree untouched")
        -- And Visual u over all of the staged diff unstages every hunk.
        git_diff(s, "diff --cached", "+B")
        s:keys("ggVG")
        s:press("u")
        s:settle()
        equal(index_of(s, "f.txt"), blob(text(BASE)), "f.txt unstaged")
        equal(index_of(s, "g.txt"), blob(G_BASE), "g.txt unstaged")
        equal(s:read("g.txt"), G_NEW, "the worktree untouched")
      end,
    },
    {
      name = "blank context edge (" .. setting .. "): Visual s over status inline diff hunks ending on a blank line",
      fixture = fixture(suppress),
      run = function(s)
        s:open_status()
        s:search("f.txt")
        s:keys("=")
        s:wait("inline diff", function() return line_with(s, "+L25") ~= nil end)
        s:settle()
        local first, third = line_with(s, "@@ -2,"), line_with(s, "@@ -22,")
        s:keys(first .. "GV" .. (third - 1) .. "G")
        s:press("s")
        s:settle()
        equal(index_of(s, "f.txt"), blob(f_with(5, 15)), "the edits at 5 and 15 staged, not 25")
      end,
    },
  })
end

-- A merge stopped on conflicts in a.txt and b.txt; c.txt has an ordinary
-- unstaged edit. `git diff` shows a.txt and b.txt as combined diffs.
local function merge_conflict(s)
  s:write("a.txt", "1\n\n2\n\n3\n")
  s:write("b.txt", "x\n\ny\n")
  s:write("c.txt", "c\n")
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "base" })
  s:git({ "checkout", "-q", "-b", "other" })
  s:write("a.txt", "1\n\nO\n\n3\n")
  s:write("b.txt", "x\n\nO\n")
  s:git({ "commit", "-q", "-am", "other" })
  s:git({ "checkout", "-q", "main" })
  s:write("a.txt", "1\n\nM\n\n3\n")
  s:write("b.txt", "x\n\nM\n")
  s:git({ "commit", "-q", "-am", "main" })
  pcall(function() s:git({ "merge", "-q", "other" }) end)
  s:write("c.txt", "C\n")
  s:git({ "config", "diff.suppressBlankEmpty", "true" })
end

vim.list_extend(scenarios, {
  {
    name = "blank context edge: a diff --cc header is not a row of the previous file's hunk",
    fixture = merge_conflict,
    run = function(s)
      s:open_status()
      git_diff(s, "diff", "@@@")
      local header = line_of(s, "diff --cc b.txt")
      expect(header, "a combined diff for b.txt (the fixture is real)")
      equal(s:eval("vim.fn.foldlevel(" .. header .. ")"), 0, "the b.txt header is outside every fold")
      s:keys(line_with(s, "@@@") .. "Gzc")
      s:wait("closed", function() return s:eval("vim.fn.foldclosed(" .. line_with(s, "@@@") .. ")") ~= -1 end)
      expect(s:eval("vim.fn.foldclosedend(" .. line_with(s, "@@@") .. ")") < header, "a.txt's hunk ends before it")
    end,
  },
  {
    name = "blank context edge: Visual s over combined diff hunks refuses them and leaves the index alone",
    fixture = merge_conflict,
    run = function(s)
      local before = s:git({ "ls-files", "--stage" })
      s:open_status()
      git_diff(s, "diff", "@@@")
      -- Every row up to c.txt's diff: the two conflicted files' hunks only.
      s:keys("ggV" .. (line_of(s, "diff --git a/c.txt b/c.txt") - 1) .. "G")
      s:keys("s")
      s:settle()
      equal(s:git({ "ls-files", "--stage" }), before, "the index unchanged, conflicts still unmerged")
      -- c.txt's ordinary hunk still stages.
      s:search("+C")
      s:press("s")
      s:settle()
      equal(index_of(s, "c.txt"), blob("C\n"), "c.txt staged")
    end,
  },
})

return scenarios
