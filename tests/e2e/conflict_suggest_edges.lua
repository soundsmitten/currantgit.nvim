-- Adversarial cases for suggested merges (`cm`) and the rerere label
-- (docs/issues/0010 slice 4). Verdicts come from real Git, the file on disk
-- and the result buffer; every `cm` case also checks that the index and the
-- disk did not move.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end
local function has_message(s, text) return messages(s):find(text, 1, true) ~= nil end
local function unmerged(s) return s:git({ "ls-files", "-u" }) end

local function find_line(s, pattern)
  for _, line in ipairs(s:lines()) do
    if line:match(pattern) then return line end
  end
end

-- Commits base, theirs on `side`, ours on main, then merges side.
-- `files` maps path -> { base, ours, theirs } contents (nil: absent).
local function merge(s, files, setup)
  if setup then setup(s) end
  local function stage(side)
    for path, sides in pairs(files) do
      if sides[side] then
        s:write(path, sides[side])
        s:git({ "add", "--", ":(literal)" .. path })
      elseif s:read(path) then
        s:git({ "rm", "-q", "--", ":(literal)" .. path })
      end
    end
    s:git({ "commit", "-q", "--allow-empty", "-m", side })
  end
  local branch = s:git({ "symbolic-ref", "--short", "HEAD" })
  stage("base")
  s:git({ "checkout", "-q", "-b", "side" })
  stage("theirs")
  s:git({ "checkout", "-q", branch })
  stage("ours")
  s:git({ "merge", "-q", "side" }, { allow_failure = true })
  assert(unmerged(s) ~= "", "fixture did not conflict")
end

local function lines(list) return table.concat(list, "\n") .. "\n" end

-- ours changes line 2, theirs line 3: adjacent, so Git conflicts.
local ADJACENT = { base = "1\n2\n3\n4\n5\n", ours = "1\nA\n3\n4\n5\n", theirs = "1\n2\nT\n4\n5\n" }
local CRLF = {
  base = "1\r\n2\r\n3\r\n4\r\n5\r\n", ours = "1\r\nA\r\n3\r\n4\r\n5\r\n", theirs = "1\r\n2\r\nT\r\n4\r\n5\r\n",
}

local function open_resolver(s, path)
  s:open_status()
  s:search(path)
  s:keys("<CR>")
  s:wait("resolver for " .. path, function()
    return s:eval("vim.b.currantgit_conflict_pane") == "result" and s:eval("vim.fn.expand('%:t')") == vim.fs.basename(path)
  end)
  s:keys("gg]x")
  s:wait("cursor on the first region", function() return s:line():match("^<<<<<<<") ~= nil end)
end

-- Moves to the next region start with ]x and waits for the cursor to land.
local function next_region(s)
  local before = s:eval("vim.fn.line('.')")
  s:keys("]x")
  s:wait("next region", function()
    return s:eval("vim.fn.line('.')") > before and s:line():match("^<<<<<<<") ~= nil
  end)
end

local function preview(s)
  return s:eval([[(function()
    local ns = vim.api.nvim_create_namespace("currantgit_conflict")
    local out = {}
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })) do
      for _, chunks in ipairs(mark[4].virt_lines or {}) do
        local text = {}
        for _, chunk in ipairs(chunks) do text[#text + 1] = chunk[1] end
        out[#out + 1] = table.concat(text)
      end
    end
    return out
  end)()]])
end

-- Presses cm where no suggestion should exist: a warning, and the buffer
-- exactly as it was.
local function refuses(s, what)
  local before = s:lines()
  s:keys("cm")
  s:wait("cm explains (" .. what .. ")", function() return has_message(s, "no suggested merge") end)
  s:settle()
  equal(s:lines(), before, "cm must not edit: " .. what)
end

local function untouched(s, path, on_disk, stages)
  equal(s:read(path), on_disk, "nothing written to disk")
  equal(unmerged(s), stages, "index untouched")
end

-- Merge style splits the first diff3 region (base "b") at four lines both
-- sides share; its first half then looks exactly like the later, genuine
-- p/q conflict. Only that later conflict has a suggestion.
local LOOKALIKE_SPLIT = {
  base = lines({ "top", "b", "m1", "m2", "m3", "m4", "p", "q", "end" }),
  ours = lines({ "top", "P", "q", "c1", "c2", "c3", "c4", "o2", "m1", "m2", "m3", "m4", "P", "q", "end" }),
  theirs = lines({ "top", "p", "Q", "c1", "c2", "c3", "c4", "t2", "m1", "m2", "m3", "m4", "p", "Q", "end" }),
}

-- Two conflicts with the same ours and theirs: the first (base p/q) can be
-- merged, the second (base x/y: both sides rewrote it) cannot.
local TWINS = {
  base = lines({ "top", "p", "q", "m1", "m2", "m3", "m4", "x", "y", "end" }),
  ours = lines({ "top", "P", "q", "m1", "m2", "m3", "m4", "P", "q", "end" }),
  theirs = lines({ "top", "p", "Q", "m1", "m2", "m3", "m4", "p", "Q", "end" }),
}

-- rerere on, f.txt resolved and recorded once, then the merge replayed.
local function replayed(s, path, config)
  path = path or "f.txt"
  for key, value in pairs(config or { ["rerere.enabled"] = "true" }) do s:git({ "config", key, value }) end
  merge(s, { [path] = ADJACENT, ["g.txt"] = { base = "x\n", ours = "ours\n", theirs = "theirs\n" } })
  s:write(path, "1\nA\nT\n4\n5\n")
  s:git({ "add", "--", ":(literal)" .. path })
  s:git({ "rerere" })
  s:git({ "merge", "--abort" })
  s:git({ "merge", "-q", "side" }, { allow_failure = true })
end

local function status_row(s, pattern)
  s:open_status()
  s:wait("conflict row " .. pattern, function() return find_line(s, pattern) ~= nil end)
  return find_line(s, pattern)
end

return {
  {
    name = "suggest edge: a split merge-style region does not borrow a later conflict's base",
    fixture = function(s) merge(s, { ["f.txt"] = LOOKALIKE_SPLIT }) end,
    run = function(s)
      local stages, on_disk = unmerged(s), s:read("f.txt")
      open_resolver(s, "f.txt")
      equal(preview(s), {}, "no preview on the split region")
      refuses(s, "region 1's real base is the single line b")
      next_region(s)
      next_region(s)
      expect(table.concat(preview(s), "\n"):find("P", 1, true), "the genuine p/q conflict has its preview")
      s:keys("cm")
      s:wait("third region merged", function() return find_line(s, "^Q$") ~= nil end)
      local text = s:lines()
      equal(vim.list_slice(text, #text - 2, #text), { "P", "Q", "end" }, "region 3 becomes P, Q")
      untouched(s, "f.txt", on_disk, stages)
    end,
  },
  {
    name = "suggest edge: resolving one of two look-alike conflicts does not hand its suggestion to the other",
    fixture = function(s) merge(s, { ["f.txt"] = TWINS }) end,
    run = function(s)
      open_resolver(s, "f.txt")
      expect(#preview(s) > 0, "the first conflict has a suggestion")
      s:keys("co")
      s:wait("first region taken", function() return s:eval("#require('currantgit.conflict').parse_markers(vim.api.nvim_buf_get_lines(0, 0, -1, false))") == 1 end)
      s:keys("gg]x")
      s:wait("cursor on the second region", function() return s:line():match("^<<<<<<<") ~= nil end)
      equal(preview(s), {}, "the x/y conflict (both sides rewrote it) has no suggestion")
      refuses(s, "x/y conflict")
    end,
  },
  {
    name = "suggest edge: the diff3 base section disambiguates look-alike conflicts",
    fixture = function(s) merge(s, { ["f.txt"] = TWINS }, function() s:git({ "config", "merge.conflictStyle", "diff3" }) end) end,
    run = function(s)
      open_resolver(s, "f.txt")
      s:keys("co")
      s:wait("first region taken", function() return s:eval("#require('currantgit.conflict').parse_markers(vim.api.nvim_buf_get_lines(0, 0, -1, false))") == 1 end)
      s:keys("gg]x")
      s:wait("cursor on the second region", function() return s:line():match("^<<<<<<<") ~= nil end)
      refuses(s, "x/y conflict, diff3 markers")
    end,
  },
  {
    name = "suggest edge: 2cm takes only the region under the cursor",
    fixture = function(s)
      merge(s, { ["f.txt"] = {
        base = "1\n2\n3\nk1\nk2\nk3\nk4\n6\n7\n",
        ours = "1\nA\n3\nk1\nk2\nk3\nk4\nB\n7\n",
        theirs = "1\n2\nT\nk1\nk2\nk3\nk4\n6\nU\n",
      } })
    end,
    run = function(s)
      local stages, on_disk = unmerged(s), s:read("f.txt")
      open_resolver(s, "f.txt")
      s:keys("2cm")
      s:wait("first region merged", function() return s:lines()[2] == "A" and s:lines()[3] == "T" end)
      s:settle()
      local text = s:lines()
      equal(vim.list_slice(text, 1, 7), { "1", "A", "T", "k1", "k2", "k3", "k4" }, "region 1 merged")
      expect(find_line(s, "^<<<<<<<"), "region 2 still has its markers")
      untouched(s, "f.txt", on_disk, stages)
    end,
  },
  {
    name = "suggest edge: cm outside a region is Vim's c and edits nothing",
    fixture = function(s) merge(s, { ["f.txt"] = ADJACENT }) end,
    run = function(s)
      open_resolver(s, "f.txt")
      local before = s:lines()
      s:keys("gg")
      s:wait("cursor on line 1", function() return s:eval("vim.fn.line('.')") == 1 end)
      s:keys("cm")
      s:settle()
      equal(s:lines(), before, "c + m (not a motion) changes nothing")
      expect(not has_message(s, "no suggested merge"), "the resolver did not handle it")
      -- And c{motion} still works there: cw replaces the word.
      s:keys("cwONE<Esc>")
      s:wait("cw edited line 1", function() return s:lines()[1] == "ONE" end)
    end,
  },
  {
    name = "suggest edge: editing a side inside the markers drops the suggestion",
    fixture = function(s) merge(s, { ["f.txt"] = ADJACENT }) end,
    run = function(s)
      open_resolver(s, "f.txt")
      expect(#preview(s) > 0, "a suggestion before the edit")
      s:keys("jAA<Esc>")
      s:wait("ours line edited", function() return find_line(s, "^AA$") ~= nil end)
      s:keys("k")
      s:settle()
      equal(preview(s), {}, "no preview once the region text differs from the stages")
      refuses(s, "edited ours")
      expect(find_line(s, "^AA$"), "the user's edit is kept")
    end,
  },
  {
    -- The base section is what tells look-alike conflicts apart, so once it
    -- no longer matches the stages there is nothing to suggest from.
    name = "suggest edge: editing the diff3 base section drops the suggestion",
    fixture = function(s) merge(s, { ["f.txt"] = ADJACENT }, function() s:git({ "config", "merge.conflictStyle", "diff3" }) end) end,
    run = function(s)
      open_resolver(s, "f.txt")
      s:search("||||||| ")
      s:keys("jccjunk<Esc>")
      s:wait("base line edited", function() return find_line(s, "^junk$") ~= nil end)
      s:keys("gg]x")
      s:wait("cursor on region", function() return s:line():match("^<<<<<<<") ~= nil end)
      refuses(s, "edited base")
      s:keys("co")
      s:wait("co still works", function() return vim.deep_equal(s:lines(), { "1", "A", "3", "4", "5" }) end)
    end,
  },
  {
    name = "suggest edge: cm, u, CTRL-R round-trips and the winbar follows",
    fixture = function(s) merge(s, { ["f.txt"] = ADJACENT }) end,
    run = function(s)
      open_resolver(s, "f.txt")
      local marked = s:lines()
      s:keys("cm")
      s:wait("taken", function() return vim.deep_equal(s:lines(), { "1", "A", "T", "4", "5" }) end)
      s:keys("u")
      s:wait("undone", function() return vim.deep_equal(s:lines(), marked) end)
      s:wait("winbar back to 0 of 1", function() return s:eval("vim.wo.winbar"):find("0 of 1 resolved", 1, true) ~= nil end)
      s:keys("<C-r>")
      s:wait("redone", function() return vim.deep_equal(s:lines(), { "1", "A", "T", "4", "5" }) end)
      s:wait("winbar 1 of 1", function() return s:eval("vim.wo.winbar"):find("1 of 1 resolved", 1, true) ~= nil end)
    end,
  },
  {
    name = "suggest edge: two neighbouring deletions remove the region; the preview says so",
    fixture = function(s)
      merge(s, { ["f.txt"] = { base = "1\n2\n3\n4\n", ours = "1\n3\n4\n", theirs = "1\n2\n4\n" } })
    end,
    run = function(s)
      local stages, on_disk = unmerged(s), s:read("f.txt")
      open_resolver(s, "f.txt")
      expect(table.concat(preview(s), "\n"):find("nothing", 1, true), "preview: %s", table.concat(preview(s), "\n"))
      s:keys("cm")
      s:wait("region removed", function() return vim.deep_equal(s:lines(), { "1", "4" }) end)
      untouched(s, "f.txt", on_disk, stages)
    end,
  },
  {
    name = "suggest edge: add/add has no base to merge against",
    fixture = function(s)
      merge(s, { ["f.txt"] = { ours = "same\nA\nend\n", theirs = "same\nB\nend\n" } })
    end,
    run = function(s)
      local row = status_row(s, "f%.txt")
      expect(not row:find("suggested", 1, true), "AA row: %s", row)
      s:search("f.txt")
      s:keys("<CR>")
      s:wait("resolver", function() return s:eval("vim.b.currantgit_conflict_pane") == "result" end)
      s:keys("gg]x")
      s:wait("region", function() return s:line():match("^<<<<<<<") ~= nil end)
      refuses(s, "add/add")
    end,
  },
  {
    name = "suggest edge: cm on a CRLF file keeps one line ending and stays in the buffer",
    fixture = function(s) merge(s, { ["f.txt"] = CRLF }) end,
    run = function(s)
      local stages, on_disk = unmerged(s), s:read("f.txt")
      open_resolver(s, "f.txt")
      equal(s:eval("vim.bo.fileformat"), "dos", "Vim reads the file as dos")
      s:keys("cm")
      s:wait("taken", function() return vim.deep_equal(s:lines(), { "1", "A", "T", "4", "5" }) end)
      untouched(s, "f.txt", on_disk, stages)
    end,
  },
  {
    -- Pre-existing (slice 1): status parses the raw worktree bytes, where
    -- CRLF markers end in "\r" and are not recognised, so the row claims
    -- every region resolved and never counts the suggestion.
    name = "suggest edge: a CRLF conflict counts as unresolved, with its suggestion, in status",
    fixture = function(s) merge(s, { ["f.txt"] = CRLF }) end,
    run = function(s)
      local row = status_row(s, "f%.txt")
      expect(row:find("0/1, 1 suggested", 1, true), "CRLF row: %s", row)
    end,
  },
  {
    name = "suggest edge: conflict-marker-size 9 regions are neither resolved nor rerere's",
    fixture = function(s)
      s:write(".gitattributes", "f.txt conflict-marker-size=9\n")
      s:git({ "config", "rerere.enabled", "true" })
      merge(s, { ["f.txt"] = ADJACENT })
      assert(s:read("f.txt"):find("<<<<<<<<< ", 1, true), "fixture: 9-character markers")
    end,
    run = function(s)
      local row = status_row(s, "f%.txt")
      expect(not row:find("rerere", 1, true) and not row:find("1/1", 1, true), "f.txt still has markers: %s", row)
    end,
  },
  {
    name = "rerere edge: enabled only after the merge, a hand resolution is not rerere's",
    fixture = function(s)
      merge(s, { ["f.txt"] = ADJACENT })
      s:git({ "config", "rerere.enabled", "true" })
      s:write("f.txt", "1\nA\nT\n4\n5\n")
    end,
    run = function(s)
      local row = status_row(s, "f%.txt")
      expect(not row:find("rerere", 1, true), "hand resolution: %s", row)
    end,
  },
  {
    name = "rerere edge: after git rerere clear, a hand resolution is not rerere's",
    fixture = function(s)
      s:git({ "config", "rerere.enabled", "true" })
      merge(s, { ["f.txt"] = ADJACENT })
      s:git({ "rerere", "clear" })
      s:write("f.txt", "1\nA\nT\n4\n5\n")
    end,
    run = function(s)
      local row = status_row(s, "f%.txt")
      expect(not row:find("rerere", 1, true), "hand resolution: %s", row)
    end,
  },
  {
    name = "rerere edge: rerere.enabled=false with an rr-cache is off",
    fixture = function(s)
      replayed(s)
      s:git({ "config", "rerere.enabled", "false" })
    end,
    run = function(s)
      local row = status_row(s, "f%.txt")
      expect(not row:find("rerere", 1, true) and row:find("1/1", 1, true), "rerere off: %s", row)
    end,
  },
  {
    name = "rerere edge: unset rerere.enabled with an rr-cache counts as on",
    fixture = function(s)
      s:git({ "config", "rerere.enabled", "true" })
      merge(s, { ["f.txt"] = ADJACENT, ["g.txt"] = { base = "x\n", ours = "ours\n", theirs = "theirs\n" } })
      s:write("f.txt", "1\nA\nT\n4\n5\n")
      s:git({ "add", "f.txt" })
      s:git({ "rerere" })
      s:git({ "merge", "--abort" })
      s:git({ "config", "--unset", "rerere.enabled" })
      s:git({ "merge", "-q", "side" }, { allow_failure = true })
      assert(s:read("f.txt") == "1\nA\nT\n4\n5\n", "rr-cache alone should enable rerere")
    end,
    run = function(s)
      expect(status_row(s, "f%.txt"):find("resolved by rerere", 1, true), "replayed with rr-cache only")
    end,
  },
  {
    name = "rerere edge: autoupdate stages the replay; no conflict row is left to label",
    fixture = function(s) replayed(s, "f.txt", { ["rerere.enabled"] = "true", ["rerere.autoupdate"] = "true" }) end,
    run = function(s)
      s:open_status()
      s:wait("g.txt conflict row", function() return find_line(s, "g%.txt") ~= nil end)
      expect(not unmerged(s):find("f.txt", 1, true), "autoupdate staged f.txt")
      expect(not find_line(s, "resolved by rerere"), "nothing is labelled rerere")
      equal(s:errors(), {}, "no errors")
    end,
  },
  {
    name = "rerere edge: a replay in a linked worktree is credited there",
    fixture = function(s)
      s:write("README", "r\n")
      s:git({ "add", "README" })
      s:git({ "commit", "-q", "-m", "root" })
      s:git({ "worktree", "add", "-q", "-b", "wt", "linked" })
      local main = s.dir
      s.dir = main .. "/linked"
      local ok, err = pcall(replayed, s)
      s.dir = main
      assert(ok, err)
    end,
    run = function(s)
      s:keys(":cd linked<CR>")
      s:wait("cwd in the linked worktree", function() return s:eval("vim.fn.getcwd()"):match("/linked$") ~= nil end)
      expect(status_row(s, "f%.txt"):find("resolved by rerere", 1, true), "linked worktree replay")
    end,
  },
  {
    name = "rerere edge: a replayed path with a space and unicode is credited",
    fixture = function(s)
      replayed(s, "my fïle.txt")
    end,
    run = function(s)
      expect(status_row(s, "fïle"):find("resolved by rerere", 1, true), "space/unicode path replay")
    end,
  },
}
