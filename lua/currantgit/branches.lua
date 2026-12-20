-- The branch surface's model: local and remote-tracking branches from one
-- `git for-each-ref` call, as items keyed by full refname.
local M = {}

-- NUL between fields, then a closing NUL before for-each-ref's own
-- newline: subjects are one line (for-each-ref joins the first paragraph),
-- but a NUL terminator does not depend on that. `%(HEAD)` is "*" for the
-- branch HEAD points at; `%(worktreepath)` names the worktree a branch is
-- checked out in, this one included (`git help for-each-ref`).
M.FORMAT = table.concat({
  "%(refname)", "%(objectname)", "%(HEAD)", "%(upstream)",
  "%(upstream:short)", "%(upstream:track,nobracket)", "%(worktreepath)",
  "%(contents:subject)", "%(symref)",
}, "%00") .. "%00"

function M.arguments()
  return { "for-each-ref", "--format=" .. M.FORMAT, "refs/heads", "refs/remotes" }
end

-- `worktree` is this repository's worktree, to tell "checked out here"
-- from "checked out in another worktree".
function M.parse(stdout, repository, worktree)
  local items = {}
  local fields = "([^%z]*)%z"
  local record = "\n?" .. string.rep(fields, 9)
  local consumed = 0
  local text = stdout or ""
  local position = 1
  while position <= #text do
    local start, finish, refname, commit, head, upstream, upstream_short, track, path, subject, symref =
      text:find("^" .. record, position)
    if not start then break end
    position = finish + 1
    consumed = finish
    if not commit:match("^%x+$") or (#commit ~= 40 and #commit ~= 64) then
      return nil, "invalid branch record from git for-each-ref"
    end
    local is_local = refname:sub(1, 11) == "refs/heads/"
    local is_remote = refname:sub(1, 13) == "refs/remotes/"
    -- A symbolic remote ref (refs/remotes/<remote>/HEAD) is the remote's
    -- default-branch pointer, not a branch; a plain ref that happens to end
    -- in /HEAD is a branch.
    if (is_local or is_remote) and not (is_remote and symref ~= "") then
      items[#items + 1] = {
        id = "branch:" .. refname,
        kind = is_local and "local-branch" or "remote-branch",
        repository = repository,
        refname = refname,
        name = refname:sub(is_local and 12 or 14),
        commit = commit,
        head = head == "*",
        upstream = upstream ~= "" and upstream or nil,
        upstream_name = upstream_short ~= "" and upstream_short or nil,
        track = track ~= "" and track or nil,
        elsewhere = path ~= "" and head ~= "*" and path ~= worktree or nil,
        worktree = path ~= "" and path or nil,
        subject = subject,
      }
    end
  end
  if consumed ~= #text and vim.trim(text:sub(consumed + 1)) ~= "" then
    return nil, "incomplete branch record from git for-each-ref"
  end
  return items
end

local function display(value)
  return (value:gsub("%c", " "))
end

-- Lines, line → item, fold levels and highlights. Rows read like
-- `git branch -vv`: marker, name, commit, [upstream: track], subject.
-- `options.show_counts` (default true) puts each section's count on its
-- heading.
function M.render(items, options)
  local show_counts = not (options and options.show_counts == false)
  local sections = {
    { label = "Local", kind = "local-branch", items = {} },
    { label = "Remote", kind = "remote-branch", items = {} },
  }
  local width = 0
  for _, item in ipairs(items) do
    local section = item.kind == "local-branch" and sections[1] or sections[2]
    section.items[#section.items + 1] = item
    width = math.max(width, vim.fn.strdisplaywidth(display(item.name)))
  end
  local lines, line_items, fold_levels, highlights = { "Branches" }, {}, { [1] = 0 }, {}
  local function highlight(start_col, end_col, group)
    highlights[#highlights + 1] = { line = #lines, start_col = start_col, end_col = end_col, group = group }
  end
  highlight(0, #lines[1], "CurrantGitRepository")
  for _, section in ipairs(sections) do
    if #section.items > 0 then
      lines[#lines + 1] = ""
      fold_levels[#lines] = 0
      lines[#lines + 1] = show_counts and string.format("%s (%d)", section.label, #section.items) or section.label
      fold_levels[#lines] = ">1"
      line_items[#lines] = {
        id = "branches:section:" .. section.kind,
        kind = "section",
        section_kind = section.kind,
        count = #section.items,
        capabilities = { "collapse" },
      }
      highlight(0, #section.label, "CurrantGitHeading")
      if show_counts then highlight(#section.label + 1, #lines[#lines], "CurrantGitCount") end
      for _, item in ipairs(section.items) do
        local marker = item.head and "*" or item.elsewhere and "+" or " "
        local name = display(item.name)
        local line = marker .. " " .. name
          .. string.rep(" ", width - vim.fn.strdisplaywidth(name)) .. "  " .. item.commit:sub(1, 7)
        local name_start = 2
        local tracking
        if item.upstream_name then
          tracking = "[" .. display(item.upstream_name) .. (item.track and ": " .. item.track or "") .. "]"
          line = line .. "  " .. tracking
        end
        line = line .. "  " .. display(item.subject)
        lines[#lines + 1] = line
        fold_levels[#lines] = 1
        line_items[#lines] = item
        if item.head then highlight(0, 1, "CurrantGitBranch") end
        highlight(name_start, name_start + #name, item.head and "CurrantGitBranch" or "CurrantGitPath")
        local commit_start = name_start + #name + (width - vim.fn.strdisplaywidth(name)) + 2
        highlight(commit_start, commit_start + 7, "CurrantGitBlameHash")
        if tracking then
          local tracking_start = commit_start + 9
          highlight(tracking_start, tracking_start + #tracking,
            item.track == "gone" and "CurrantGitActivityStderr" or "CurrantGitCount")
        end
      end
    end
  end
  if #items == 0 then
    lines[#lines + 1] = "  no branches"
    fold_levels[#lines] = 0
  end
  lines[#lines + 1] = ""
  fold_levels[#lines] = 0
  return lines, line_items, fold_levels, highlights
end

return M
