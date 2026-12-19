-- The worktree surface's model: `git worktree list --porcelain -z`, one
-- item per worktree, keyed by its path.
local M = {}

function M.arguments()
  return { "worktree", "list", "--porcelain", "-z" }
end

-- `git help worktree`, porcelain format: one attribute per line (NUL with
-- -z), "label value" or a bare label, records separated by an empty line.
-- The first record is the main worktree. `current` is this worktree's real
-- path, to mark the one CurrantGit was opened from.
function M.parse(stdout, repository, current)
  local items, record = {}, nil
  local function flush()
    if record and record.path then
      record.main = #items == 0
      local real = vim.uv.fs_realpath(record.path)
      record.missing = real == nil
      record.current = (real or record.path) == current
      record.id = "worktree:" .. record.path
      record.kind = "worktree"
      record.repository = repository
      items[#items + 1] = record
    end
    record = nil
  end
  for field in ((stdout or "") .. "\0"):gmatch("([^%z]*)%z") do
    if field == "" then
      flush()
    else
      local label, value = field:match("^(%S+) (.*)$")
      label = label or field
      record = record or {}
      if label == "worktree" then
        record.path = value
      elseif label == "HEAD" then
        record.head = value
      elseif label == "branch" then
        record.branch = value
      elseif label == "detached" or label == "bare" then
        record[label] = true
      elseif label == "locked" or label == "prunable" then
        record[label] = value or true
      end
    end
  end
  flush()
  return items
end

local function display(value)
  return (tostring(value):gsub("%c", " "))
end

function M.display_path(path)
  return display(vim.fn.fnamemodify(path, ":~"))
end

-- Lines, line → item and highlights. A row: marker (* for this worktree),
-- path, short HEAD, [branch] / (detached) / (bare), then its state.
function M.render(items)
  local width = 0
  for _, item in ipairs(items) do width = math.max(width, vim.fn.strdisplaywidth(M.display_path(item.path))) end
  local lines, line_items, highlights = { "Worktrees" }, {}, {}
  local function highlight(start_col, end_col, group)
    highlights[#highlights + 1] = { line = #lines, start_col = start_col, end_col = end_col, group = group }
  end
  highlight(0, #lines[1], "CurrantGitRepository")
  lines[#lines + 1] = ""
  for _, item in ipairs(items) do
    local path = M.display_path(item.path)
    local line = (item.current and "* " or "  ") .. path
      .. string.rep(" ", width - vim.fn.strdisplaywidth(path)) .. "  "
    local head_start = #line
    line = line .. (item.head and item.head:sub(1, 7) or "-------")
    local where
    if item.bare then
      where = "(bare)"
    elseif item.detached then
      where = "(detached)"
    elseif item.branch then
      where = "[" .. display(item.branch:gsub("^refs/heads/", "")) .. "]"
    end
    local where_start = #line + 2
    if where then line = line .. "  " .. where end
    local notes = {}
    if item.main then notes[#notes + 1] = "main worktree" end
    if item.locked then
      notes[#notes + 1] = item.locked == true and "locked" or "locked: " .. display(item.locked)
    end
    if item.prunable then
      notes[#notes + 1] = item.prunable == true and "prunable" or "prunable: " .. display(item.prunable)
    elseif item.missing then
      notes[#notes + 1] = "missing"
    end
    local notes_start = #line + 2
    if #notes > 0 then line = line .. "  " .. table.concat(notes, ", ") end
    lines[#lines + 1] = line
    line_items[#lines] = item
    if item.current then highlight(0, 1, "CurrantGitBranch") end
    highlight(2, 2 + #path, item.current and "CurrantGitBranch" or "CurrantGitPath")
    highlight(head_start, head_start + 7, "CurrantGitBlameHash")
    if where then highlight(where_start, where_start + #where, "CurrantGitCount") end
    if #notes > 0 then
      highlight(notes_start, #line, (item.prunable or item.missing) and "CurrantGitActivityStderr" or "Comment")
    end
  end
  if #items == 0 then lines[#lines + 1] = "  no worktrees" end
  lines[#lines + 1] = ""
  return lines, line_items, highlights
end

return M
