-- Conflict model and resolver view (docs/issues/0010, slices 1-2 and 4).
--
-- Two sources, never confused:
--   * sides (ours/base/theirs, and how many regions the file started with)
--     come from the index stages -- `git ls-files -u` for which stages
--     exist, `git merge-file --object-id` to re-merge them, `git show
--     :<n>:<path>` for the panes -- so they survive the user editing the
--     worktree file;
--   * region locations come from the conflict markers still present in the
--     worktree (or the live result buffer).
-- Region choices (slice 2) edit only the result buffer, as one undo step
-- each; nothing in this module writes the index or saves the file.
local M = {}

local panes = require("currantgit.panes")

local deps = {}
local namespace = vim.api.nvim_create_namespace("currantgit_conflict")
-- Tracks where each chosen side was inserted; extmarks follow later edits.
local resolved_namespace = vim.api.nvim_create_namespace("currantgit_conflict_resolved")
local registry

-- Ours and theirs get their own tints (lua/currantgit/panes.lua).
local function define_highlights()
  panes.define("CurrantGitConflictColors", function(palette)
    local groups = {
      CurrantGitConflictBase = { fg = palette.comment, italic = true },
      CurrantGitConflictBaseLabel = { fg = palette.comment },
      CurrantGitConflictMarker = { fg = panes.blend(palette.fg, palette.bg, 0.4) },
      CurrantGitConflictFiller = { fg = panes.blend(palette.fg, palette.bg, 0.16) },
      CurrantGitConflictResult = {},
      CurrantGitConflictResolvedLabel = { fg = palette.comment, bold = true },
    }
    panes.side_groups(groups, "CurrantGitConflictOurs", palette.cool, palette)
    return panes.side_groups(groups, "CurrantGitConflictTheirs", palette.warm, palette)
  end)
end

local FILLER = "CurrantGitConflictFiller"
local SIDE_HIGHLIGHT = {
  -- The result pane is colored only by CurrantGit's region marks.
  result = panes.winhighlight("CurrantGitConflictResult", "CurrantGitConflictResult", FILLER),
  ours = panes.winhighlight("CurrantGitConflictOurs", "CurrantGitConflictOursText", FILLER),
  theirs = panes.winhighlight("CurrantGitConflictTheirs", "CurrantGitConflictTheirsText", FILLER),
}

-- `git help merge-file`: markers are 7 characters by default. A marker is
-- the marker run alone or followed by a space and a label; a longer run
-- (`<<<<<<<<`) or trailing text without the space is ordinary content.
local MARKER_SIZE = 7

local function marker(line, char, size)
  local run = string.rep(char, size)
  if line == run then return true, nil end
  if line:sub(1, size + 1) == run .. " " then return true, line:sub(size + 2) end
  return false
end

-- Parses `merge`, `diff3` and `zdiff3` style markers (`git help config`,
-- merge.conflictStyle). Returns regions with 1-based marker line numbers;
-- an unterminated region is dropped rather than guessed at.
-- `size` is the file's `conflict-marker-size` attribute (default 7).
function M.parse_markers(lines, size)
  size = tonumber(size) or MARKER_SIZE
  local regions = {}
  local current
  local part
  for index, line in ipairs(lines) do
    local is_open, open_label = marker(line, "<", size)
    if is_open then
      current = { start = index, ours = {}, theirs = {}, ours_label = open_label }
      part = "ours"
    elseif current then
      local is_base, base_label = marker(line, "|", size)
      local is_close, close_label = marker(line, ">", size)
      if is_base and part == "ours" then
        current.base, current.base_label, current.base_marker, part = {}, base_label, index, "base"
      elseif line == string.rep("=", size) and (part == "ours" or part == "base") then
        current.separator, part = index, "theirs"
      elseif is_close and part == "theirs" then
        current.finish, current.theirs_label = index, close_label
        regions[#regions + 1] = current
        current, part = nil, nil
      else
        local target = current[part]
        target[#target + 1] = line
      end
    end
  end
  return regions
end

local split_content = panes.split_content

-- The live regions of a result buffer, at its file's marker size.
local function live_markers(buffer)
  local item = vim.b[buffer].currantgit_conflict
  return M.parse_markers(vim.api.nvim_buf_get_lines(buffer, 0, -1, false), item and item.marker_size)
end

local function is_prefix(part, whole)
  if #part > #whole then return false end
  for index = 1, #part do
    if part[index] ~= whole[index] then return false end
  end
  return true
end

-- Merge-style markers carry no base. The same merge in diff3 style does,
-- but merge style joins neighbouring conflicts (with the unchanged lines
-- between them) into one region. Rebuild each base-less region from
-- consecutive diff3 regions plus their gaps, accepting a match only when
-- both its ours and its theirs come out identical. Gap lines are then
-- unchanged on both sides, so they are base lines too (`derived_base`;
-- `c0` still needs a real one, so it keeps refusing merge-style regions).
--
-- Matching ours and theirs alone is not enough: merge style also splits a
-- diff3 region at lines both sides share, and a split-off half can look
-- exactly like a later conflict. Taking ours in every region gives the same
-- file in every style, so a region and the part it starts with must also
-- start at the same line of that file.
local function ours_offsets(regions)
  local offsets, dropped = {}, 0
  for index, region in ipairs(regions) do
    offsets[index] = region.start - 1 - dropped
    dropped = dropped + (region.finish - region.start + 1) - #region.ours
  end
  return offsets
end

function M.derive_bases(regions, diff3_lines, size)
  local parts = M.parse_markers(diff3_lines, size)
  local region_offsets, part_offsets = ours_offsets(regions), ours_offsets(parts)
  local next_part = 1
  for index, region in ipairs(regions) do
    local start = next_part
    while start <= #parts and part_offsets[start] < region_offsets[index] do start = start + 1 end
    if not region.base and start <= #parts and part_offsets[start] == region_offsets[index] then
      local ours, theirs, base = {}, {}, {}
      for j = start, #parts do
        local part = parts[j]
        if not part.base then break end
        vim.list_extend(ours, part.ours)
        vim.list_extend(theirs, part.theirs)
        vim.list_extend(base, part.base)
        if not (is_prefix(ours, region.ours) and is_prefix(theirs, region.theirs)) then break end
        if #ours == #region.ours and #theirs == #region.theirs then
          region.derived_base = base
          start = j
          break
        end
        if j == #parts then break end
        local gap = vim.list_slice(diff3_lines, part.finish + 1, parts[j + 1].start - 1)
        vim.list_extend(ours, gap)
        vim.list_extend(theirs, gap)
        vim.list_extend(base, gap)
      end
    end
    next_part = start
  end
  return regions
end

-- Each side's line edits against `base`, as half-open base ranges
-- [lo, hi) with replacement lines; an insertion has lo == hi.
-- vim.diff indices: {start_a, count_a, start_b, count_b}, and a zero
-- count's start is the line before (`:help vim.diff()`).
local function edits(base, side, algorithm)
  local function text(lines) return #lines > 0 and table.concat(lines, "\n") .. "\n" or "" end
  local result = {}
  for _, hunk in ipairs(vim.diff(text(base), text(side), { result_type = "indices", algorithm = algorithm })) do
    local start_a, count_a, start_b, count_b = hunk[1], hunk[2], hunk[3], hunk[4]
    local lo = count_a > 0 and start_a or start_a + 1
    result[#result + 1] = {
      lo = lo,
      hi = lo + count_a,
      lines = count_b > 0 and vim.list_slice(side, start_b, start_b + count_b - 1) or {},
    }
  end
  return result
end

local function collide(a, b)
  if a.lo == a.hi and b.lo == b.hi then return a.lo == b.lo end
  if a.lo == a.hi then return b.lo < a.lo and a.lo < b.hi end
  if b.lo == b.hi then return a.lo < b.lo and b.lo < a.hi end
  return a.lo < b.hi and b.lo < a.hi
end

local function suggest_lines(base, ours_lines, theirs_lines, algorithm)
  local ours, theirs = edits(base, ours_lines, algorithm), edits(base, theirs_lines, algorithm)
  local all = vim.list_extend({}, ours)
  for _, theirs_edit in ipairs(theirs) do
    local duplicate = false
    for _, ours_edit in ipairs(ours) do
      if ours_edit.lo == theirs_edit.lo and ours_edit.hi == theirs_edit.hi
        and vim.deep_equal(ours_edit.lines, theirs_edit.lines) then
        duplicate = true
      elseif collide(ours_edit, theirs_edit) then
        return nil, "both sides change the same lines"
      end
    end
    if not duplicate then all[#all + 1] = theirs_edit end
  end
  -- At one position an insertion goes before a replacement that starts
  -- there; two edits never share a position otherwise.
  table.sort(all, function(a, b)
    if a.lo ~= b.lo then return a.lo < b.lo end
    return (a.hi - a.lo) < (b.hi - b.lo)
  end)
  local result, line = {}, 1
  for _, edit in ipairs(all) do
    for index = line, edit.lo - 1 do result[#result + 1] = base[index] end
    vim.list_extend(result, edit.lines)
    line = math.max(line, edit.hi)
  end
  for index = line, #base do result[#result + 1] = base[index] end
  return result
end

-- A suggested resolution for one region (slice 4), or nil and why. Git
-- conflicts on edits that touch or neighbour each other; this applies
-- both sides' edits when no two of them change the same base lines (or
-- insert at the same place), and an identical edit on both sides once.
-- It is only ever a suggestion: `cm` takes it into the buffer.
--
-- Lines both sides start or end the region with may be one change or two:
-- zdiff3 markers (`git help merge-file`) take them once, outside the
-- region, where a plain diff of each side reads them as two edits, so the
-- same conflict could be suggested with the line once from zdiff3 markers
-- and twice from diff3 ones. When both readings give a merge and the two
-- differ, there is no suggestion.
local function suggest_with(region, base, algorithm)
  local ours, theirs = region.ours, region.theirs
  local merged, why = suggest_lines(base, ours, theirs, algorithm)
  if not merged then return nil, why end
  local head, tail = 0, 0
  while head < #ours and head < #theirs and ours[head + 1] == theirs[head + 1] do head = head + 1 end
  while tail < #ours - head and tail < #theirs - head and ours[#ours - tail] == theirs[#theirs - tail] do
    tail = tail + 1
  end
  if head + tail > 0 then
    local inner = suggest_lines(base, vim.list_slice(ours, head + 1, #ours - tail),
      vim.list_slice(theirs, head + 1, #theirs - tail), algorithm)
    if inner then
      local other = vim.list_extend(vim.list_slice(ours, 1, head), inner)
      vim.list_extend(other, vim.list_slice(ours, #ours - tail + 1, #ours))
      if not vim.deep_equal(other, merged) then
        return nil, "lines both sides add could be one change or two"
      end
    end
  end
  return merged
end

-- With repeated lines, which lines a diff pairs up is a choice, and a
-- different (equally valid) pairing can give a different merge: base
-- {a,c,a}, ours {a,a}, theirs {a,a,c,a1} keeps or drops the `c` ours
-- deleted depending on the algorithm. A suggestion is offered only when
-- every algorithm Git offers (`git help diff`: myers, patience, histogram;
-- histogram is merge-ort's) agrees on it.
local ALGORITHMS = { "histogram", "myers", "patience" }

function M.suggest(region)
  local base = region.base or region.derived_base
  if not base then return nil, "Git gave no base for it" end
  local first, first_why
  for index, algorithm in ipairs(ALGORITHMS) do
    local merged, why = suggest_with(region, base, algorithm)
    if index == 1 then
      first, first_why = merged, why
    elseif (merged == nil) ~= (first == nil) or (merged and not vim.deep_equal(merged, first)) then
      return nil, "the sides' edits line up differently depending on how they are diffed"
    end
  end
  return first, first_why
end

local function same_sides(stage_region, live)
  if not (vim.deep_equal(stage_region.ours, live.ours) and vim.deep_equal(stage_region.theirs, live.theirs)) then
    return false
  end
  -- diff3/zdiff3 markers carry the base, and two conflicts with the same
  -- sides can differ there.
  return not (live.base and stage_region.base) or vim.deep_equal(stage_region.base, live.base)
end

-- Merge-style markers carry no base. Once one of two conflicts with the
-- same sides is resolved, the one left could be either, so a suggestion
-- that differs between them is not offered.
local function ambiguous_suggestion(stage_regions, live_regions, n)
  local region = stage_regions[n]
  local stage_twins, live_twins, differs = 0, 0, false
  for _, other in ipairs(stage_regions) do
    if same_sides(other, { ours = region.ours, theirs = region.theirs }) then
      stage_twins = stage_twins + 1
      if not vim.deep_equal(other.suggestion, region.suggestion) then differs = true end
    end
  end
  for _, live in ipairs(live_regions) do
    if not live.base and same_sides(region, live) then live_twins = live_twins + 1 end
  end
  return differs and live_twins > 0 and live_twins < stage_twins
end

-- Matches live marker regions onto the regions the stages re-merge into, in
-- order. A region whose markers are gone is resolved ("edited" until slice
-- 2 can say which side won); a live region with no stage counterpart is
-- still listed so nothing the user can see is hidden.
function M.match(path, stage_regions, live_regions, choices)
  local items = {}
  local next_stage = 1
  local extra = {}
  local matched = {}
  for _, live in ipairs(live_regions) do
    local found
    for candidate = next_stage, #stage_regions do
      if same_sides(stage_regions[candidate], live) then
        found = candidate
        break
      end
    end
    if found then
      matched[found] = live
      next_stage = found + 1
    else
      extra[#extra + 1] = live
    end
  end
  local function region_item(n, sides, live)
    return {
      id = "conflict:" .. path .. ":" .. n,
      kind = "conflict",
      path = path,
      index = n,
      ours = sides.ours,
      theirs = sides.theirs,
      base = sides.base,
      result_range = live and { live.start, live.finish } or nil,
      suggestion = sides.suggestion,
      no_suggestion = sides.no_suggestion,
      state = live and "unresolved" or (choices and choices[tostring(n)]) or "edited",
    }
  end
  for n, stage_region in ipairs(stage_regions) do
    items[n] = region_item(n, stage_region, matched[n])
    if matched[n] and ambiguous_suggestion(stage_regions, live_regions, n) then
      items[n].suggestion = nil
      items[n].no_suggestion = "another conflict in this file has the same two sides"
    end
  end
  for _, live in ipairs(extra) do
    items[#items + 1] = region_item(#items + 1, live, live)
  end
  return items
end

function M.parse_unmerged(stdout, path)
  local stages = {}
  for _, entry in ipairs(vim.split(stdout or "", "\0", { plain = true })) do
    -- `git help ls-files`: `<mode> SP <object> SP <stage> TAB <file>`.
    local object, stage, file = entry:match("^%d+ (%x+) (%d)\t(.*)$")
    if object and file == path then stages[tonumber(stage)] = object end
  end
  return stages
end

local function read_worktree(root, path)
  local file = io.open(root .. "/" .. path, "rb")
  if not file then return nil end
  local content = file:read("*a")
  file:close()
  return content
end

-- Loads one conflicted file into a `conflict-file:<path>` item. `status` is
-- the status row it came from (for its XY code); `done(item)` always fires.
function M.load(root, status, done)
  local path = status.path
  local item = {
    id = "conflict-file:" .. path,
    kind = "conflict-file",
    change_kind = "conflict",
    path = path,
    status = status.status,
    stages = {},
    regions = {},
  }
  local function finish(stage_regions)
    local content = read_worktree(root, path)
    item.exists = content ~= nil
    if content and content:find("\0", 1, true) then item.binary = true end
    if item.missing or item.binary or not stage_regions then
      item.unresolved = 0
      done(item)
      return
    end
    -- The stage side comes through vim.system's text mode, which turns
    -- CRLF into LF (`:help vim.system()`); read the worktree the same way,
    -- or CRLF markers ("=======\r") are never seen and every region looks
    -- resolved.
    item.regions = M.match(path, stage_regions,
      M.parse_markers(split_content((content:gsub("\r\n", "\n"))), item.marker_size))
    item.total = #item.regions
    item.unresolved = 0
    for _, region in ipairs(item.regions) do
      if region.state == "unresolved" then item.unresolved = item.unresolved + 1 end
    end
    item.resolved = item.total - item.unresolved
    item.suggested = 0
    for _, region in ipairs(item.regions) do
      if region.state == "unresolved" and region.suggestion then item.suggested = item.suggested + 1 end
    end
    done(item)
  end
  local function suggest(stage_regions)
    for _, region in ipairs(stage_regions) do
      region.suggestion, region.no_suggestion = M.suggest(region)
    end
    finish(stage_regions)
  end
  local function merge(base)
    local function merge_file(style, callback)
      local args = { "merge-file", "--object-id", "-p", "-q", "--marker-size=" .. item.marker_size }
      if style then args[#args + 1] = style end
      vim.list_extend(args, { "-L", "ours", "-L", "base", "-L", "theirs", item.stages[2], base, item.stages[3] })
      deps.run(root, args, callback)
    end
    -- merge-file honors merge.conflictStyle, which decides how many
    -- regions there are (`merge` coalesces nearby conflicts that
    -- diff3/zdiff3 keep apart), so this agrees with what `git merge` wrote.
    -- Exit status is the conflict count, or >127 on error (binary files).
    merge_file(nil, function(result)
      if result.code < 0 or result.code > 127 then
        if (result.stderr or ""):lower():find("binary", 1, true) then item.binary = true end
        finish(nil)
        return
      end
      local stage_regions = M.parse_markers(split_content(result.stdout), item.marker_size)
      local needs_base = false
      for _, region in ipairs(stage_regions) do
        if not region.base then needs_base = true end
      end
      if not needs_base then
        suggest(stage_regions)
        return
      end
      merge_file("--diff3", function(diff3)
        if diff3.code >= 0 and diff3.code <= 127 then
          M.derive_bases(stage_regions, split_content(diff3.stdout), item.marker_size)
        end
        suggest(stage_regions)
      end)
    end)
  end
  -- Marker length: the `conflict-marker-size` attribute (`git help
  -- gitattributes`), 7 when unset. merge-file needs it passed explicitly,
  -- and the worktree file was written with it.
  item.marker_size = 7
  deps.run(root, { "check-attr", "-z", "conflict-marker-size", "--", path }, function(attr)
    local fields = vim.split(attr.stdout or "", "\0", { plain = true })
    local size = attr.code == 0 and tonumber(fields[3] or "")
    if size and size >= 1 then item.marker_size = math.floor(size) end
    deps.run(root, { "ls-files", "-u", "-z", "--", ":(literal)" .. path }, function(result)
      if result.code ~= 0 then
        finish(nil)
        return
      end
      item.stages = M.parse_unmerged(result.stdout, path)
      if not item.stages[2] and not item.stages[3] then
        item.missing = "both"
      elseif not item.stages[2] then
        item.missing = "ours"
      elseif not item.stages[3] then
        item.missing = "theirs"
      end
      if item.missing then
        finish(nil)
      elseif item.stages[1] then
        merge(item.stages[1])
      else
        -- add/add: no common ancestor, so merge against the empty blob. Ask
        -- Git for its id rather than hardcoding the SHA-1 one.
        deps.run(root, { "hash-object", "-t", "blob", "--stdin" }, function(hashed)
          if hashed.code ~= 0 then finish(nil) return end
          merge(vim.trim(hashed.stdout or ""))
        end, "")
      end
    end)
  end)
end

-- Marks conflict rows whose resolution rerere replayed (slice 4). Such a
-- file is still unmerged, has no markers left, and is missing from
-- `git rerere remaining`. That lists the conflicted paths rerere recorded
-- in MERGE_RR and did not resolve, hand-edited ones included -- but only
-- recorded ones: with no MERGE_RR (rerere turned on after the merge, or
-- `git rerere clear`) it lists nothing, and a hand resolution would look
-- like rerere's. So rerere must be on -- rerere.enabled, or when unset an
-- rr-cache directory (`git help config`) -- and MERGE_RR must exist; a
-- replay drops its path from MERGE_RR but leaves the file. Output is raw
-- paths, one per line, so a path containing a newline is never credited.
local function mark_rerere(root, items, done)
  local candidates = {}
  for _, item in ipairs(items) do
    if not item.path:find("\n", 1, true) and item.exists and not item.missing and not item.binary
      and (item.total or 0) > 0 and item.unresolved == 0 then
      candidates[#candidates + 1] = item
    end
  end
  if #candidates == 0 then return done() end
  local function remaining()
    deps.run(root, { "rerere", "remaining" }, function(result)
      if result.code == 0 then
        local listed = {}
        for path in (result.stdout or ""):gmatch("[^\n]+") do listed[path] = true end
        for _, item in ipairs(candidates) do
          if not listed[item.path] then item.rerere = true end
        end
      end
      done()
    end)
  end
  local function exists(path, kind)
    if path ~= "" and path:sub(1, 1) ~= "/" then path = vim.fs.joinpath(root, path) end
    local stat = path ~= "" and vim.uv.fs_stat(path)
    return stat and stat.type == kind
  end
  deps.run(root, { "config", "--type=bool", "--get", "rerere.enabled" }, function(config)
    local value = vim.trim(config.stdout or "")
    -- "false", or a value Git cannot read as a boolean: off.
    if value ~= "true" and config.code ~= 1 then return done() end
    deps.run(root, { "rev-parse", "--git-path", "rr-cache", "--git-path", "MERGE_RR" }, function(paths)
      local lines = vim.split(paths.stdout or "", "\n", { plain = true })
      local on = value == "true" or exists(lines[1] or "", "directory")
      if paths.code == 0 and on and exists(lines[2] or "", "file") then remaining() else done() end
    end)
  end)
end

-- Loads every conflict row in place (they are the same tables the status
-- sections hold) and calls `done` once all have settled.
function M.annotate(root, items, done)
  local remaining = #items
  if remaining == 0 then
    done()
    return
  end
  for _, status_item in ipairs(items) do
    M.load(root, status_item, function(loaded)
      for key, value in pairs(loaded) do status_item[key] = value end
      remaining = remaining - 1
      if remaining == 0 then mark_rerere(root, items, done) end
    end)
  end
end

-- Short status-row annotation: `resolved/total`, or why there is no count.
function M.describe(item)
  if item.missing == "both" then return "deleted by both" end
  if item.missing == "ours" then return "deleted by us" end
  if item.missing == "theirs" then return "deleted by them" end
  if item.binary then return "binary" end
  if item.rerere then return "resolved by rerere" end
  if item.total then
    local count = string.format("%d/%d", item.resolved, item.total)
    if (item.suggested or 0) > 0 then count = count .. string.format(", %d suggested", item.suggested) end
    return count
  end
  return nil
end

local function side_buffer(side, path, lines, missing)
  local buffer = panes.side_buffer("conflict", side, path, lines, missing)
  vim.b[buffer].currantgit_conflict_pane = side
  return buffer
end

local function show_stage(root, item, stage, done)
  if not item.stages[stage] then
    done({ "" }, true)
    return
  end
  -- Explicit stage form, never the bare `:<path>` shorthand: see
  -- docs/decisions/0012 for the digit-colon path ambiguity.
  deps.run(root, { "show", ":" .. stage .. ":" .. item.path }, function(result)
    if result.code ~= 0 then
      done({ "" }, true)
      return
    end
    done(split_content(result.stdout))
  end)
end

local function label(side, item, names)
  if item.missing == side then return side .. " (deleted)" end
  local name = names[side]
  return name and (side .. " · " .. name) or side
end

-- Branch/commit names for the winbars: ours is HEAD; theirs is whichever
-- operation head exists. Failures only cost the decoration.
local function side_names(root, done)
  local names = {}
  local function short(revision, callback)
    deps.run(root, { "rev-parse", "--short", "-q", "--verify", revision }, function(result)
      callback(result.code == 0 and vim.trim(result.stdout or "") or nil)
    end)
  end
  deps.run(root, { "symbolic-ref", "--short", "-q", "HEAD" }, function(branch)
    short("HEAD", function(head)
      local ours = vim.trim(branch.code == 0 and branch.stdout or "")
      names.ours = vim.trim(((ours ~= "" and ours) or "HEAD") .. " " .. (head or ""))
      local heads = { "MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD", "REBASE_HEAD" }
      local function try(index)
        if index > #heads then
          done(names)
          return
        end
        short(heads[index], function(theirs)
          if theirs then
            names.theirs_sha = theirs
            done(names)
          else
            try(index + 1)
          end
        end)
      end
      try(1)
    end)
  end)
end

local LABELS = {
  ours = "ours", theirs = "theirs", base = "base",
  both_ours_first = "ours + theirs", both_theirs_first = "theirs + ours",
  suggested = "suggested merge",
}

-- Choices for regions whose markers came back (undo, or retyped by hand)
-- no longer apply; drop them along with their position marks.
local function prune_choices(buffer, item, live)
  local choices = vim.b[buffer].currantgit_conflict_choices or {}
  local marks = vim.b[buffer].currantgit_conflict_marks or {}
  for _, region in ipairs(M.match(item.path, item.regions or {}, live)) do
    local key = tostring(region.index)
    if region.state == "unresolved" and choices[key] then
      choices[key] = nil
      if marks[key] then pcall(vim.api.nvim_buf_del_extmark, buffer, resolved_namespace, marks[key]) end
      marks[key] = nil
    end
  end
  vim.b[buffer].currantgit_conflict_choices = choices
  vim.b[buffer].currantgit_conflict_marks = marks
  return choices, marks
end

-- Colors each live region by side and labels its marker lines at end of
-- line; the region under the cursor gets the stronger tints. The marker
-- text itself stays visible: it is real buffer content. Resolved regions
-- get a "✓ <choice>" label. Also refreshes the "n of m resolved" winbar.
local function decorate(buffer)
  if not vim.api.nvim_buf_is_valid(buffer) then return end
  vim.api.nvim_buf_clear_namespace(buffer, namespace, 0, -1)
  local item = vim.b[buffer].currantgit_conflict
  local live = live_markers(buffer)
  local window = vim.fn.bufwinid(buffer)
  local cursor = window ~= -1 and vim.api.nvim_win_get_cursor(window)[1] or 0
  local function line(row, group, text, label_group)
    vim.api.nvim_buf_set_extmark(buffer, namespace, row - 1, 0, {
      line_hl_group = group,
      virt_text = text and { { text, label_group } } or nil,
      virt_text_pos = text and "eol" or nil,
      priority = 4200,
    })
  end
  local function span(first, last, group)
    for row = first, last do line(row, group) end
  end
  for _, region in ipairs(live) do
    local current = cursor >= region.start and cursor <= region.finish
    local suffix = current and "Text" or ""
    local ours_end = (region.base_marker or region.separator) - 1
    line(region.start, "CurrantGitConflictMarker", "  ours", "CurrantGitConflictOursLabel")
    span(region.start + 1, ours_end, "CurrantGitConflictOurs" .. suffix)
    if region.base_marker then
      line(region.base_marker, "CurrantGitConflictMarker", "  base", "CurrantGitConflictBaseLabel")
      -- A text highlight, not a line one: it has to beat the line colors.
      for row = region.base_marker + 1, region.separator - 1 do
        local text = vim.api.nvim_buf_get_lines(buffer, row - 1, row, false)[1] or ""
        vim.api.nvim_buf_set_extmark(buffer, namespace, row - 1, 0, {
          end_col = #text, hl_group = "CurrantGitConflictBase", priority = 4300,
        })
      end
    end
    line(region.separator, "CurrantGitConflictMarker")
    span(region.separator + 1, region.finish - 1, "CurrantGitConflictTheirs" .. suffix)
    line(region.finish, "CurrantGitConflictMarker", "  theirs", "CurrantGitConflictTheirsLabel")
  end
  if not item then return end
  local choices, marks = prune_choices(buffer, item, live)
  -- The region under the cursor shows its suggested merge (slice 4) as
  -- virtual lines under its closing marker: a preview, never buffer text.
  for _, region in ipairs(M.match(item.path, item.regions or {}, live, choices)) do
    local range = region.result_range
    if range and region.suggestion and region.state == "unresolved"
      and cursor >= range[1] and cursor <= range[2] then
      local preview = { { { "  cm takes the suggested merge:", "CurrantGitConflictResolvedLabel" } } }
      for _, text in ipairs(region.suggestion) do
        preview[#preview + 1] = { { "  │ " .. text, "CurrantGitConflictBase" } }
      end
      if #region.suggestion == 0 then
        preview[#preview + 1] = { { "  │ (nothing: the region goes away)", "CurrantGitConflictBase" } }
      end
      vim.api.nvim_buf_set_extmark(buffer, namespace, range[2] - 1, 0, { virt_lines = preview, priority = 4200 })
    end
  end
  for key, state in pairs(choices) do
    local mark = marks[key] and vim.api.nvim_buf_get_extmark_by_id(buffer, resolved_namespace, marks[key], {})
    if mark and mark[1] then
      local row = math.min(mark[1], vim.api.nvim_buf_line_count(buffer) - 1)
      vim.api.nvim_buf_set_extmark(buffer, namespace, row, 0, {
        virt_text = { { "  ✓ " .. (LABELS[state] or state), "CurrantGitConflictResolvedLabel" } },
        virt_text_pos = "eol",
        priority = 4200,
      })
    end
  end
  if window ~= -1 then
    local unresolved = 0
    for _, region in ipairs(M.match(item.path, item.regions or {}, live, choices)) do
      if region.state == "unresolved" then unresolved = unresolved + 1 end
    end
    local total = math.max(#(item.regions or {}), unresolved)
    local path = item.path:gsub("%%", "%%%%")
    vim.wo[window].winbar = total > 0
      and string.format("%s — %d of %d resolved", path, total - unresolved, total)
      or path
  end
end

-- Region items for a result buffer, with each one's current state.
function M.regions(buffer)
  local item = vim.b[buffer].currantgit_conflict
  if not item then return {} end
  local live = live_markers(buffer)
  return M.match(item.path, item.regions or {}, live, vim.b[buffer].currantgit_conflict_choices)
end

local CHOICES = {
  ours = function(region) return region.ours end,
  theirs = function(region) return region.theirs end,
  both_ours_first = function(region) return vim.list_extend(vim.deepcopy(region.ours), region.theirs) end,
  both_theirs_first = function(region) return vim.list_extend(vim.deepcopy(region.theirs), region.ours) end,
  base = function(region) return region.base end,
  -- A copy: a table read back from vim.b may be an empty dict, not a list.
  suggested = function(region) return region.suggestion and vim.list_slice(region.suggestion, 1) end,
}

-- Replaces the region (markers included) with the chosen side(s): one
-- nvim_buf_set_lines call, so one `u` brings the markers back.
function M.take(buffer, region, state)
  local lines = CHOICES[state](region)
  if not lines and state == "suggested" then
    vim.notify("CurrantGit: no suggested merge for this region: " .. (region.no_suggestion or "none found"),
      vim.log.levels.WARN)
    return false
  end
  if not lines then
    vim.notify("CurrantGit: this region has no base (merge-style markers); gb shows the base file",
      vim.log.levels.WARN)
    return false
  end
  local range = region.result_range
  vim.api.nvim_buf_set_lines(buffer, range[1] - 1, range[2], false, lines)
  local key = tostring(region.index)
  local marks = vim.b[buffer].currantgit_conflict_marks or {}
  if marks[key] then pcall(vim.api.nvim_buf_del_extmark, buffer, resolved_namespace, marks[key]) end
  local row = math.min(range[1] - 1, math.max(vim.api.nvim_buf_line_count(buffer) - 1, 0))
  marks[key] = vim.api.nvim_buf_set_extmark(buffer, resolved_namespace, row, 0, {})
  local choices = vim.b[buffer].currantgit_conflict_choices or {}
  choices[key] = state
  vim.b[buffer].currantgit_conflict_choices = choices
  vim.b[buffer].currantgit_conflict_marks = marks
  local window = vim.fn.bufwinid(buffer)
  if window ~= -1 then vim.api.nvim_win_set_cursor(window, { row + 1, 0 }) end
  decorate(buffer)
  return true
end

local function attach_pane(buffer, run_action)
  local function map(lhs, id)
    vim.keymap.set("n", lhs, function() run_action(buffer, id) end, {
      buffer = buffer, silent = true, desc = "CurrantGit conflict",
    })
  end
  if vim.b[buffer].currantgit_conflict_pane == "result" then
    map("]x", "conflict.next")
    map("[x", "conflict.prev")
    -- Region keys only mean something inside a region. Everywhere else
    -- they are Vim's own `c{motion}`, replayed unmapped with any count.
    for lhs, id in pairs({
      co = "conflict.take_ours", ct = "conflict.take_theirs", cb = "conflict.take_both",
      cB = "conflict.take_both_theirs_first", c0 = "conflict.take_base",
      cm = "conflict.take_suggestion",
    }) do
      vim.keymap.set("n", lhs, function()
        local region = M.current_region(buffer)
        if not region then
          local count = vim.v.count > 0 and tostring(vim.v.count) or ""
          vim.api.nvim_feedkeys(count .. lhs, "in", false)
          return
        end
        local ok, message = registry.dispatch(id, { buffer = buffer }, region)
        if not ok and message then vim.notify("CurrantGit: " .. message, vim.log.levels.WARN) end
      end, { buffer = buffer, silent = true, desc = "CurrantGit conflict" })
    end
  end
  map("gb", "conflict.base_toggle")
  map("gl", "conflict.layout_toggle")
end

-- Adds ours | … | theirs around the result window and turns on native
-- diff mode. The side contents were fetched once, when the view opened.
local function show_sides(view)
  local result_window = vim.fn.bufwinid(view.result)
  if result_window == -1 then return end
  local origin = vim.api.nvim_get_current_win()
  local item = vim.b[view.result].currantgit_conflict
  local ours = side_buffer("ours", item.path, view.lines.ours, view.lines.ours_missing)
  local theirs = side_buffer("theirs", item.path, view.lines.theirs, view.lines.theirs_missing)
  vim.api.nvim_win_call(result_window, function()
    vim.cmd("leftabove vsplit")
    vim.api.nvim_set_current_buf(ours)
    vim.wo.winbar = label("ours", item, view.names)
    vim.wo.winhighlight = SIDE_HIGHLIGHT.ours
  end)
  vim.api.nvim_win_call(result_window, function()
    vim.cmd("rightbelow vsplit")
    vim.api.nvim_set_current_buf(theirs)
    vim.wo.winbar = label("theirs", item, view.names)
    vim.wo.winhighlight = SIDE_HIGHLIGHT.theirs
  end)
  for _, buffer in ipairs({ ours, view.result, theirs }) do
    vim.api.nvim_win_call(vim.fn.bufwinid(buffer), function() vim.cmd("diffthis") end)
    panes.fill_with_hatching(vim.fn.bufwinid(buffer))
  end
  for _, buffer in ipairs({ ours, theirs }) do
    vim.b[buffer].currantgit_root = view.root
    attach_pane(buffer, deps.dispatch)
  end
  panes.map_quit({ ours, theirs }, "currantgit_conflict")
  vim.api.nvim_set_current_win(origin)
  view.ours, view.theirs = ours, theirs
end

local function hide_sides(view)
  for _, side in ipairs({ "ours", "theirs" }) do
    local buffer = view[side]
    local window = buffer and vim.api.nvim_buf_is_valid(buffer) and vim.fn.bufwinid(buffer) or -1
    if window ~= -1 then vim.api.nvim_win_close(window, true) end
    view[side] = nil
  end
  local result_window = vim.fn.bufwinid(view.result)
  if result_window ~= -1 then
    vim.api.nvim_win_call(result_window, function() vim.cmd("diffoff") end)
  end
end

-- Opens the resolver in a new tab: ours | result | theirs in native diff
-- mode, or the result alone (`conflict.layout = "single"`). The result is
-- the real worktree file, so saving and undo are Vim's own.
function M.open(status_item, root)
  M.load(root, status_item, function(item)
    if not item.exists then
      vim.notify("CurrantGit: " .. item.path .. " is not in the worktree", vim.log.levels.WARN)
      return
    end
    side_names(root, function(names)
    show_stage(root, item, 2, function(ours, ours_missing)
      show_stage(root, item, 3, function(theirs, theirs_missing)
        vim.cmd("tabnew " .. vim.fn.fnameescape(root .. "/" .. item.path))
        local result = vim.api.nvim_get_current_buf()
        vim.b[result].currantgit_conflict = item
        vim.b[result].currantgit_conflict_pane = "result"
        vim.b[result].currantgit_conflict_choices = {}
        vim.b[result].currantgit_conflict_marks = {}
        vim.b[result].currantgit_root = root
        local first = live_markers(result)[1]
        names.theirs = vim.trim(((first and first.theirs_label) or "") .. " " .. (names.theirs_sha or ""))
        if names.theirs == "" then names.theirs = nil end
        vim.wo.winhighlight = SIDE_HIGHLIGHT.result
        local view = {
          result = result, root = root, path = item.path, names = names,
          lines = { ours = ours, ours_missing = ours_missing, theirs = theirs, theirs_missing = theirs_missing },
        }
        if (deps.layout and deps.layout() or "three") == "three" then show_sides(view) end
        vim.t.currantgit_conflict = view
        decorate(result)
        local group = vim.api.nvim_create_augroup("CurrantGitConflict" .. result, { clear = true })
        vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI", "CursorMoved" }, {
          group = group, buffer = result, callback = function() decorate(result) end,
        })
        -- The result is the user's real file: drop the decorations once it
        -- leaves the resolver, so it doesn't stay painted elsewhere.
        vim.api.nvim_create_autocmd("BufWinLeave", {
          group = group, buffer = result,
          callback = function()
            vim.api.nvim_buf_clear_namespace(result, namespace, 0, -1)
            vim.api.nvim_buf_clear_namespace(result, resolved_namespace, 0, -1)
            vim.api.nvim_del_augroup_by_id(group)
          end,
        })
        attach_pane(result, deps.dispatch)
        panes.map_quit({ result }, "currantgit_conflict")
      end)
    end)
    end)
  end)
end

-- Switches the open resolver between one pane and three; focus stays on
-- the result.
function M.toggle_layout()
  local view = vim.t.currantgit_conflict
  if not view then return false end
  local result_window = vim.fn.bufwinid(view.result)
  if result_window == -1 then return false end
  if view.ours and vim.api.nvim_buf_is_valid(view.ours) and vim.fn.bufwinid(view.ours) ~= -1 then
    hide_sides(view)
  else
    show_sides(view)
  end
  vim.api.nvim_set_current_win(result_window)
  vim.t.currantgit_conflict = view
  decorate(view.result)
  return true
end

-- Toggles a read-only stage-1 view under the result pane. It stays out of
-- diff mode: a fourth diff buffer would only blur the ours/theirs picture.
function M.toggle_base()
  local view = vim.t.currantgit_conflict
  if not view then return false end
  if view.base and vim.api.nvim_buf_is_valid(view.base) and vim.fn.bufwinid(view.base) ~= -1 then
    vim.api.nvim_win_close(vim.fn.bufwinid(view.base), true)
    view.base = nil
    vim.t.currantgit_conflict = view
    return true
  end
  local item = vim.b[view.result].currantgit_conflict
  show_stage(view.root, item, 1, function(lines, missing)
    local origin = vim.api.nvim_get_current_win()
    local result_window = vim.fn.bufwinid(view.result)
    if result_window == -1 then return end
    local buffer = side_buffer("base", item.path, lines, missing)
    vim.api.nvim_win_call(result_window, function()
      vim.cmd("rightbelow split")
      vim.api.nvim_set_current_buf(buffer)
      vim.wo.diff = false
      vim.wo.winbar = missing and "base (none)" or "base"
    end)
    vim.api.nvim_set_current_win(origin)
    attach_pane(buffer, deps.dispatch)
    local current = vim.t.currantgit_conflict
    current.base = buffer
    vim.t.currantgit_conflict = current
  end)
  return true
end

-- The region item under the cursor in a result buffer, by stable id.
function M.current_region(buffer)
  local item = vim.b[buffer].currantgit_conflict
  if not item or not item.regions then return nil end
  local window = vim.fn.bufwinid(buffer)
  if window == -1 then return nil end
  local line = vim.api.nvim_win_get_cursor(window)[1]
  local live = live_markers(buffer)
  for _, region in ipairs(M.match(item.path, item.regions, live, vim.b[buffer].currantgit_conflict_choices)) do
    local range = region.result_range
    if range and line >= range[1] and line <= range[2] then return region end
  end
end

local function jump_lines(buffer)
  if vim.b[buffer].currantgit_conflict_pane == "result" then
    local starts = {}
    for _, region in ipairs(live_markers(buffer)) do
      starts[#starts + 1] = region.start
    end
    return starts
  end
  local starts = {}
  local line_items = vim.b[buffer].currantgit_line_items or {}
  for line = 1, vim.api.nvim_buf_line_count(buffer) do
    local item = line_items[line]
    if type(item) == "table" and item.kind == "conflict-file" then starts[#starts + 1] = line end
  end
  return starts
end

-- Moves to the next/previous conflict item: conflict-file rows in status,
-- region starts in a result pane. Stops at the ends, like `]c`.
function M.jump(buffer, direction)
  local window = vim.fn.bufwinid(buffer)
  if window == -1 then return false end
  local line = vim.api.nvim_win_get_cursor(window)[1]
  local starts = jump_lines(buffer)
  local target
  if direction > 0 then
    for _, start in ipairs(starts) do
      if start > line then target = start break end
    end
  else
    for index = #starts, 1, -1 do
      if starts[index] < line then target = starts[index] break end
    end
  end
  if target then vim.api.nvim_win_set_cursor(window, { target, 0 }) end
  -- Redraw the current-region tint now rather than on the next CursorMoved.
  if vim.b[buffer].currantgit_conflict_pane == "result" then decorate(buffer) end
  return true
end

local function has_conflicts(context)
  return context and context.buffer and #jump_lines(context.buffer) > 0
end

-- `options.run(root, args, callback, input)` is the one Git executor;
-- `options.dispatch(buffer, id)` routes pane mappings back through actions.
function M.setup(options)
  deps = options
  define_highlights()
end

function M.register(actions, open)
  registry = actions
  local function in_result(context)
    return context and context.buffer and vim.b[context.buffer].currantgit_conflict_pane == "result"
  end
  for _, take in ipairs({
    { "conflict.take_ours", "co", "take ours", "ours" },
    { "conflict.take_theirs", "ct", "take theirs", "theirs" },
    { "conflict.take_both", "cb", "take both (ours first)", "both_ours_first" },
    { "conflict.take_both_theirs_first", "cB", "take both (theirs first)", "both_theirs_first" },
    { "conflict.take_base", "c0", "take base", "base" },
    { "conflict.take_suggestion", "cm", "take the suggested merge", "suggested" },
  }) do
    actions.register({
      id = take[1],
      label = take[3],
      key = take[2],
      applies_to = { "conflict" },
      is_available = function(context, item) return in_result(context) and item.state == "unresolved" end,
      run = function(context, item) return M.take(context.buffer, item, take[4]) end,
    })
  end
  actions.register({
    id = "conflict.layout_toggle",
    label = "toggle layout",
    key = "gl",
    desc = "switch the resolver between one pane and three",
    applies_to = { "*" },
    is_available = function(context)
      return context and context.buffer and vim.b[context.buffer].currantgit_conflict_pane ~= nil
    end,
    run = function() return M.toggle_layout() end,
  })
  actions.register({
    id = "conflict.open",
    label = "resolve",
    key = "<CR>",
    desc = "open the three-pane conflict resolver",
    applies_to = { "conflict-file" },
    run = function(context, item)
      open(item, context.root)
      return true
    end,
  })
  actions.register({
    id = "conflict.next",
    label = "next conflict",
    key = "]x",
    applies_to = { "*" },
    is_available = has_conflicts,
    run = function(context) return M.jump(context.buffer, 1) end,
  })
  actions.register({
    id = "conflict.prev",
    label = "previous conflict",
    key = "[x",
    applies_to = { "*" },
    is_available = has_conflicts,
    run = function(context) return M.jump(context.buffer, -1) end,
  })
  actions.register({
    id = "conflict.base_toggle",
    label = "toggle base",
    key = "gb",
    desc = "show or hide the merge base (stage 1)",
    applies_to = { "*" },
    is_available = function(context)
      return context and context.buffer and vim.b[context.buffer].currantgit_conflict_pane ~= nil
    end,
    run = function() return M.toggle_base() end,
  })
end

return M
