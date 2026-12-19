-- Issue 0010 slice 4, adversarial pass: suggested merges (conflict.suggest)
-- and merge-style base derivation (conflict.derive_bases), against real
-- `git merge-file` output in all three marker styles. Pure: no buffers,
-- no repository, nothing to undo.
local conflict = require("currantgit.conflict")
local split = require("currantgit.panes").split_content

local scratch = vim.fn.tempname()
vim.fn.mkdir(scratch, "p")

local function write_lines(path, lines)
  local file = assert(io.open(path, "wb"))
  file:write(#lines > 0 and table.concat(lines, "\n") .. "\n" or "")
  file:close()
end

-- `git merge-file -p` of ours/base/theirs in `style` (nil: the default,
-- merge-style markers). Exit status is the conflict count.
local function merge_file(style, base, ours, theirs)
  write_lines(scratch .. "/base", base)
  write_lines(scratch .. "/ours", ours)
  write_lines(scratch .. "/theirs", theirs)
  local args = { "git", "merge-file", "-p", "-q", "-L", "ours", "-L", "base", "-L", "theirs" }
  if style then args[#args + 1] = "--" .. style end
  vim.list_extend(args, { scratch .. "/ours", scratch .. "/base", scratch .. "/theirs" })
  local result = vim.system(args, { text = true }):wait()
  assert(result.code >= 0 and result.code <= 127, result.stderr)
  return split(result.stdout)
end

-- Regions as resolver loading builds them: merge style gets bases derived
-- from a second, diff3-style merge.
local function regions(style, base, ours, theirs)
  local lines = merge_file(style, base, ours, theirs)
  local parsed = conflict.parse_markers(lines)
  if not style then conflict.derive_bases(parsed, merge_file("diff3", base, ours, theirs)) end
  return parsed, lines
end

-- The whole file with every region replaced by its suggestion, or nil when
-- some region has none.
local function suggested_file(style, base, ours, theirs)
  local parsed, lines = regions(style, base, ours, theirs)
  if #parsed == 0 then return nil end
  local out, line = {}, 1
  for _, region in ipairs(parsed) do
    local suggestion = conflict.suggest(region)
    if not suggestion then return nil end
    for index = line, region.start - 1 do out[#out + 1] = lines[index] end
    vim.list_extend(out, suggestion)
    line = region.finish + 1
  end
  for index = line, #lines do out[#out + 1] = lines[index] end
  return out
end

local function show(value) return vim.inspect(value, { newline = " ", indent = "" }) end

-- 1. Hand-built regions: what a suggestion must be, edge by edge.
local function test_suggest_cases()
  local function check(base, ours, theirs, expected, what)
    local got, why = conflict.suggest({ base = base, ours = ours, theirs = theirs })
    assert(vim.deep_equal(got, expected), string.format("%s: expected %s, got %s (%s)",
      what, show(expected), show(got), tostring(why)))
  end
  check({ "1", "2" }, { "A", "2" }, { "1", "B" }, { "A", "B" }, "neighbouring line edits")
  check({ "1", "2" }, { "N", "1", "2" }, { "1", "B" }, { "N", "1", "B" }, "insertion at the region start")
  check({ "1", "2" }, { "A", "2" }, { "1", "2", "N" }, { "A", "2", "N" }, "insertion at the region end")
  check({ "1", "2", "3" }, { "1", "X", "2", "3" }, { "1", "2", "Y", "3" }, { "1", "X", "2", "Y", "3" },
    "both sides insert at different points")
  check({ "1", "2", "3" }, { "2", "3" }, { "1", "B", "3" }, { "B", "3" }, "deletion next to an edit")
  check({ "1", "2" }, { "2" }, { "1" }, {}, "the two deletions remove the whole region")
  check({ "1", "2" }, {}, {}, {}, "the same whole-region deletion on both sides, once")
  check({ "1", "2", "3" }, { "A", "2", "3" }, { "A", "2", "C" }, { "A", "2", "C" }, "an identical edit counts once")
  check({ "1" }, { "A" }, { "B" }, nil, "both change the same line")
  check({}, { "a" }, { "b" }, nil, "add/add: both insert at the same place")
  check({ "1", "2" }, { "1", "X", "2" }, { "1", "Y", "2" }, nil, "different insertions at one point")
  check({ "1", "2", "3" }, { "1", "X", "2", "3" }, { "B", "C", "3" }, nil, "insertion inside a replaced range")
  check({ "1", "2", "3" }, { "1", "X", "2", "3" }, { "1", "B", "C" }, { "1", "X", "B", "C" },
    "insertion where the other side's replacement starts goes before it")
  -- Lines are compared byte for byte: no CR or whitespace folding.
  check({ "a\r", "b\r" }, { "A\r", "b\r" }, { "a\r", "B\r" }, { "A\r", "B\r" }, "CRLF lines")
  check({ "a", "b" }, { "a", "b " }, { "A", "b" }, { "A", "b " }, "a whitespace-only change is a change")
  check({ "a", "b" }, { "a", "b\r" }, { "A", "b" }, { "A", "b\r" }, "an added CR is a change")
  local none, why = conflict.suggest({ ours = { "a" }, theirs = { "b" } })
  assert(none == nil and why, "no base, no suggestion")
end

-- 2. Both sides end with the same line (here theirs appended b3, ours
-- rewrote the region ending in b3). diff3 markers keep the shared b3 in
-- both sides; zdiff3 moves it out. A suggestion must not depend on that
-- and must not write b3 twice.
local function test_shared_edges_not_duplicated()
  for _, case in ipairs({
    { { "d", "b", "c" }, { "d", "c1", "a", "b3" }, { "d", "b", "c", "b3" } },
    { { "a" }, { "a", "a1" }, { "a1" } },
    { { "d" }, { "c", "d", "c1" }, { "c" } },
    { { "d" }, { "a3" }, { "d", "b3", "a", "a3" } },
    { { "b", "d" }, { "b", "d", "d3" }, { "d2", "b2", "d3" } },
  }) do
    local base, ours, theirs = case[1], case[2], case[3]
    local results = {}
    for _, style in ipairs({ "diff3", "zdiff3" }) do
      results[style] = suggested_file(style, base, ours, theirs)
    end
    if results.diff3 and results.zdiff3 then
      assert(vim.deep_equal(results.diff3, results.zdiff3), string.format(
        "diff3 and zdiff3 markers suggest different merges for base=%s ours=%s theirs=%s: %s vs %s",
        show(base), show(ours), show(theirs), show(results.diff3), show(results.zdiff3)))
    end
  end
end

-- 3. Merge style splits one diff3 region at lines both sides share and
-- keeps a later, identical-looking conflict separate. The first merge
-- region must not borrow the later conflict's base.
local function test_derived_base_is_anchored()
  local base = { "top", "b", "m1", "m2", "m3", "m4", "p", "q", "end" }
  local ours = { "top", "P", "q", "c1", "c2", "c3", "c4", "o2", "m1", "m2", "m3", "m4", "P", "q", "end" }
  local theirs = { "top", "p", "Q", "c1", "c2", "c3", "c4", "t2", "m1", "m2", "m3", "m4", "p", "Q", "end" }
  local parsed = regions(nil, base, ours, theirs)
  assert(#parsed == 3, "fixture shape changed: " .. #parsed .. " merge-style regions")
  -- Region 1 is half of a conflict whose real base is { "b" }: both sides
  -- replaced that one line with different blocks. Nothing to suggest.
  assert(parsed[1].derived_base == nil and conflict.suggest(parsed[1]) == nil, string.format(
    "region 1 took a base from elsewhere: base %s, suggestion %s",
    show(parsed[1].derived_base), show((conflict.suggest(parsed[1])))))
  -- Region 3 is its own diff3 region, base { "p", "q" }.
  assert(vim.deep_equal(parsed[3].derived_base, { "p", "q" }), "region 3 base: " .. show(parsed[3].derived_base))
  assert(vim.deep_equal(conflict.suggest(parsed[3]), { "P", "Q" }))
end

-- Merge style joins two diff3 conflicts one shared line apart into one
-- region; its base is both diff3 bases with that line between them.
local function test_derived_base_coalesces()
  local base = { "1", "2", "3", "4", "5", "6", "7" }
  local ours = { "1", "A", "3", "4", "B", "6", "7" }
  local theirs = { "1", "2", "T", "4", "5", "U", "7" }
  local parsed = regions(nil, base, ours, theirs)
  assert(#parsed == 1, "fixture shape changed: " .. #parsed .. " merge-style regions")
  assert(vim.deep_equal(parsed[1].derived_base, { "2", "3", "4", "5", "6" }), show(parsed[1].derived_base))
  assert(vim.deep_equal(conflict.suggest(parsed[1]), { "A", "T", "4", "B", "U" }))
end

-- 4. Property: random small files with repeated lines. Whenever every
-- region has a suggestion, (a) each line's count changes by exactly what
-- ours and theirs each changed it by (an identical change counted once),
-- so nothing is dropped or doubled, and (b) the three marker styles agree
-- on the merged file.
local function test_suggest_property()
  local alphabet = { "a", "b", "c", "d" }
  local function counts(lines)
    local result = {}
    for _, line in ipairs(lines) do result[line] = (result[line] or 0) + 1 end
    return result
  end
  local function delta(from, to)
    local a, b, result = counts(from), counts(to), {}
    for line in pairs(vim.tbl_extend("force", {}, a, b)) do result[line] = (b[line] or 0) - (a[line] or 0) end
    return result
  end
  local function mutate(lines)
    local out = vim.deepcopy(lines)
    for _ = 1, math.random(0, 3) do
      local op = math.random(3)
      if op == 1 and #out > 0 then
        table.remove(out, math.random(#out))
      elseif op == 2 then
        table.insert(out, math.random(#out + 1), alphabet[math.random(#alphabet)] .. (math.random(2) == 1 and "" or math.random(3)))
      elseif #out > 0 then
        out[math.random(#out)] = alphabet[math.random(#alphabet)] .. math.random(3)
      end
    end
    return out
  end
  math.randomseed(20261219)
  local suggested = 0
  for _ = 1, 150 do
    local base = {}
    for index = 1, math.random(0, 6) do base[index] = alphabet[math.random(#alphabet)] end
    local ours, theirs = mutate(base), mutate(base)
    local case = string.format("base=%s ours=%s theirs=%s", show(base), show(ours), show(theirs))
    local files = {}
    for _, style in ipairs({ "merge", "diff3", "zdiff3" }) do
      local parsed = regions(style ~= "merge" and style or nil, base, ours, theirs)
      for _, region in ipairs(parsed) do
        local suggestion = conflict.suggest(region)
        if suggestion then
          local region_base = region.base or region.derived_base
          local d_ours, d_theirs = delta(region_base, region.ours), delta(region_base, region.theirs)
          local d_result = delta(region_base, suggestion)
          for line in pairs(vim.tbl_extend("force", {}, d_ours, d_theirs, d_result)) do
            local o, t, r = d_ours[line] or 0, d_theirs[line] or 0, d_result[line] or 0
            assert(r == o + t or (o == t and r == o), string.format(
              "%s region %s: line %q changed by %d, ours %d, theirs %d; suggestion %s", style, show(region), line, r, o, t,
              show(suggestion)))
          end
        end
      end
      files[style] = suggested_file(style ~= "merge" and style or nil, base, ours, theirs)
    end
    if files.diff3 then suggested = suggested + 1 end
    for _, pair in ipairs({ { "diff3", "zdiff3" }, { "diff3", "merge" } }) do
      local a, b = files[pair[1]], files[pair[2]]
      if a and b then
        assert(vim.deep_equal(a, b), string.format("%s: %s suggests %s, %s suggests %s",
          case, pair[1], show(a), pair[2], show(b)))
      end
    end
  end
  assert(suggested > 10, "the property run produced too few suggestions to mean anything: " .. suggested)
end

-- Repeated lines can pair up differently under different diff algorithms
-- (myers keeps the `c` ours deleted here, patience drops it); no
-- algorithm-dependent suggestion is offered.
local function test_algorithm_dependent()
  local merged, why = conflict.suggest({ base = { "a", "c", "a" }, ours = { "a", "a" }, theirs = { "a", "a", "c", "a1" } })
  assert(merged == nil and why and why:find("line up differently", 1, true),
    "algorithm-dependent suggestion offered: " .. vim.inspect(merged))
end

test_suggest_cases()
test_algorithm_dependent()
test_derived_base_is_anchored()
test_derived_base_coalesces()
test_shared_edges_not_duplicated()
test_suggest_property()
vim.fn.delete(scratch, "rf")
print("CurrantGit conflict suggest: ok")
