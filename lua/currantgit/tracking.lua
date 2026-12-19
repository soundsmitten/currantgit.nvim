-- Fugitive's Unpushed/Unpulled status sections: the commit ranges between
-- HEAD and the refs Git resolves for @{upstream} and @{push}. Pure; the
-- caller runs Git through the executor.

local log = require("currantgit.log")

local M = {}

-- Fugitive's cap per section. One more is asked for, to know it was hit.
M.limit = 256

function M.short(ref)
  local name = ref:gsub("^refs/remotes/", ""):gsub("^refs/heads/", "")
  return name
end

-- `upstream` and `push` are full ref names Git resolved (or nil);
-- `has_remotes` allows Fugitive's "Unpushed to *" when neither resolved.
-- In Fugitive's order: unpushed before unpulled, push target first.
function M.ranges(upstream, push, has_remotes)
  local unique_push = push ~= upstream and push or nil
  local ranges = {}
  local function add(kind, ref, revisions)
    ranges[#ranges + 1] = {
      kind = kind,
      ref = ref,
      label = (kind == "unpushed" and "Unpushed to " or "Unpulled from ") .. (ref and M.short(ref) or "*"),
      revisions = revisions,
    }
  end
  if unique_push then add("unpushed", unique_push, { unique_push .. "..HEAD" }) end
  if upstream then add("unpushed", upstream, { upstream .. "..HEAD" }) end
  if not upstream and not unique_push and has_remotes then
    add("unpushed", nil, { "HEAD", "--not", "--remotes" })
  end
  if unique_push then add("unpulled", unique_push, { "HEAD.." .. unique_push }) end
  if upstream then add("unpulled", upstream, { "HEAD.." .. upstream }) end
  return ranges
end

-- The `git log` arguments (after the git executable) for one range. The
-- revisions are full ref names or HEAD; the `--` keeps them from ever
-- being read as paths.
function M.command(range)
  local command = {
    "log", "-n", tostring(M.limit + 1), "--no-patch", "--no-color", "--no-decorate",
    "--no-show-signature", "--no-notes", "-z",
    "--format=%H%x00%P%x00%an%x00%ae%x00%aI%x00%s",
  }
  vim.list_extend(command, range.revisions)
  command[#command + 1] = "--"
  return command
end

-- A section for status, or nil when the range is empty or unreadable.
function M.section(range, stdout, repository)
  local items = log.parse(stdout, repository)
  if not items or #items == 0 then return nil end
  local overflow = #items > M.limit
  if overflow then items[#items] = nil end
  return {
    id = "status:section:" .. range.kind .. ":" .. (range.ref or "*"),
    kind = range.kind,
    ref = range.ref,
    label = range.label,
    items = items,
    overflow = overflow,
  }
end

return M
