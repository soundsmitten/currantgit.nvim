local M = {}
local config = require("currantgit.config")
local actions = require("currantgit.actions")
local activity = require("currantgit.activity")
local blame = require("currantgit.blame")
local conflict = require("currantgit.conflict")
local diffsplit = require("currantgit.diffsplit")
local diff = require("currantgit.diff")
local diff_syntax = require("currantgit.diff_syntax")
local git_editor = require("currantgit.git_editor")
local git_log = require("currantgit.log")
local git_branches = require("currantgit.branches")
local git_worktrees = require("currantgit.worktrees")
local panes = require("currantgit.panes")
local navigation = require("currantgit.navigation")
local operation = require("currantgit.operation")
local tracking = require("currantgit.tracking")
local rpc = require("currantgit.rpc")

local state = {
  closed_folds = {},
  -- Inline commit diffs on status commit rows, per repository root:
  -- "<section id>\0<commit>" -> parsed diff. A commit's diff never changes.
  commit_expanded = {},
  configured = false,
  opts = {},
  errors = {},
  command_log = {},
  log_request = 0,
  branches_request = 0,
  worktrees_request = 0,
  status_request = 0,
  -- Status freshness (see watch_status_freshness): a counter bumped by each
  -- change event, the last bump per repository root and for all roots, and
  -- the counter value of the status request in flight, if any.
  change_tick = 0,
  changed_at = {},
  changed_everywhere_at = 0,
  status_pending_tick = nil,
  -- `git rev-parse --absolute-git-dir` per repository root.
  git_dirs = {},
}

local open_status
local open_diff
local open_deleted
local open_blame
local open_activity
local open_commit
local open_log
local open_branches
local attach_branches
local open_worktrees
local attach_worktrees
local open_diff_args
local combined_hunk_patch
local set_buffer
local jump_to_commits
local visual_R
local follow_folds
local attach_diff
local attach_log
local attach_activity
local open_help
local mark_changed
local refresh_current_status_if_stale
local with_git_dir
local name_operation

local status_namespace = vim.api.nvim_create_namespace("currantgit_status")
local blame_namespace = vim.api.nvim_create_namespace("currantgit_blame")

local function define_highlights()
  local links = {
    CurrantGitRepository = "Title",
    CurrantGitBranch = "Identifier",
    CurrantGitOperation = "WarningMsg",
    CurrantGitHeading = "Directory",
    CurrantGitCount = "Number",
    CurrantGitStatusAdded = "DiffAdd",
    CurrantGitStatusDeleted = "DiffDelete",
    CurrantGitStatusModified = "DiffChange",
    CurrantGitStatusRenamed = "Special",
    CurrantGitStatusUntracked = "Comment",
    CurrantGitPath = "Normal",
    CurrantGitHelpHeading = "Comment",
    CurrantGitHelpKey = "SpecialKey",
    CurrantGitHelpDescription = "Comment",
    CurrantGitActivitySuccess = "DiagnosticOk",
    CurrantGitActivityFailure = "DiagnosticError",
    CurrantGitActivityTime = "Comment",
    CurrantGitActivityDuration = "Number",
    CurrantGitActivityCommand = "Statement",
    CurrantGitActivityOutput = "Comment",
    CurrantGitActivityStderr = "DiagnosticWarn",
    CurrantGitDiffAdd = "DiffAdd",
    CurrantGitDiffDelete = "DiffDelete",
    CurrantGitDiffAddSign = "Added",
    CurrantGitDiffDeleteSign = "Removed",
    CurrantGitDiffHunk = "Statement",
    CurrantGitDiffHeader = "Comment",
    CurrantGitBlameHash = "Identifier",
    CurrantGitBlameAuthor = "Normal",
    CurrantGitBlameDate = "Comment",
    CurrantGitBlameUncommitted = "Comment",
  }
  for group, target in pairs(links) do
    vim.api.nvim_set_hl(0, group, { default = true, link = target })
  end
end

local function apply_status_highlights(buffer, highlights, start_line)
  start_line = start_line or 0
  vim.api.nvim_buf_clear_namespace(buffer, status_namespace, start_line, -1)
  for _, highlight in ipairs(highlights or {}) do
    if highlight.line - 1 >= start_line then
      vim.api.nvim_buf_set_extmark(buffer, status_namespace, highlight.line - 1, highlight.start_col, {
        end_col = highlight.end_col,
        hl_group = highlight.group,
      })
    end
  end
end

local function schedule(callback)
  vim.schedule(function()
    local ok, error_message = xpcall(callback, debug.traceback)
    if not ok then
      state.errors[#state.errors + 1] = error_message
      vim.notify("CurrantGit: " .. error_message, vim.log.levels.ERROR)
    end
  end)
end

local function record_command(args, cwd, result, started)
  local output = vim.trim((result.stdout or "") .. (result.stderr or ""))
  state.command_log[#state.command_log + 1] = {
    argv = vim.deepcopy(args),
    cwd = cwd,
    code = result.code,
    duration_ms = math.floor((vim.loop.hrtime() - started) / 1000000),
    time = os.time(),
    output = output:sub(1, 2000),
    stdout = (result.stdout or ""):sub(1, 2000),
    stderr = (result.stderr or ""):sub(1, 2000),
  }
end

local function execute(args, opts, callback, input)
  local started = vim.loop.hrtime()
  local process_opts = vim.deepcopy(opts)
  if input then process_opts.stdin = true end
  -- Any Git command that wants an editor (commit, merge, rebase -i ...) gets
  -- one in this Neovim. Only here: this executor never blocks the main loop,
  -- and the editor needs it free (docs/decisions/0015).
  process_opts.env = vim.tbl_extend("force", process_opts.env or {}, git_editor.env())
  -- One command's own todo editor (the R rebase keys), in place of ours.
  if process_opts.sequence_editor then
    process_opts.env.GIT_SEQUENCE_EDITOR = process_opts.sequence_editor
    process_opts.sequence_editor = nil
  end
  local process = vim.system(args, process_opts, function(result)
    record_command(args, opts.cwd, result, started)
    callback(result)
  end)
  if input then
    process:write(input)
    process:write(nil)
  end
end

-- `command.args` (the Lua-callback equivalent of `<args>`, confirmed via
-- `:help nvim_create_user_command()`) is the raw, unprocessed text typed
-- after `:Git` -- Neovim does no quote-aware tokenization on it before this
-- function ever sees it (that's what the *separate* `<q-args>`/`<f-args>`
-- escape sequences are for, and neither is in play here). A naive
-- whitespace-only split therefore breaks any argument containing spaces:
-- `:Git commit -m "two words"` would become
-- `{"commit", "-m", "\"two", "words\""}` instead of
-- `{"commit", "-m", "two words"}`. This performs basic POSIX-shell-like word
-- splitting instead: single quotes are literal, double quotes allow `\"`
-- and `\\` escapes, and a bare backslash outside quotes escapes the next
-- character. An unterminated quote is treated as malformed input and
-- refused outright (Git safety doctrine: failure should be boring) rather
-- than guessed at.
local function split_args(args)
  if args == "" then
    return {}
  end
  local result = {}
  local current
  local quote
  local index = 1
  local length = #args
  while index <= length do
    local char = args:sub(index, index)
    if quote then
      if char == quote then
        quote = nil
      elseif char == "\\" and quote == '"' and index < length
        and (args:sub(index + 1, index + 1) == '"' or args:sub(index + 1, index + 1) == "\\") then
        index = index + 1
        current = (current or "") .. args:sub(index, index)
      else
        current = (current or "") .. char
      end
    elseif char == '"' or char == "'" then
      quote = char
      current = current or ""
    elseif char == "\\" and index < length then
      index = index + 1
      current = (current or "") .. args:sub(index, index)
    elseif char:match("%s") then
      if current then
        result[#result + 1] = current
        current = nil
      end
    else
      current = (current or "") .. char
    end
    index = index + 1
  end
  if quote then
    return nil, "unterminated " .. quote .. " quote in arguments"
  end
  if current then
    result[#result + 1] = current
  end
  return result
end

local function git_command()
  return config.get().git.command
end

local function repository_root()
  local started = vim.loop.hrtime()
  local result = vim.system({ git_command(), "rev-parse", "--show-toplevel" }, {
    text = true,
  }):wait()
  record_command({ git_command(), "rev-parse", "--show-toplevel" }, vim.fn.getcwd(), result, started)

  if result.code ~= 0 then
    return nil, result.stderr or "not a Git repository"
  end

  return vim.trim(result.stdout)
end

local function set_modifiable(buffer, callback)
  local was_modifiable = vim.bo[buffer].modifiable
  local was_readonly = vim.bo[buffer].readonly
  vim.bo[buffer].readonly = false
  vim.bo[buffer].modifiable = true
  callback()
  vim.bo[buffer].modifiable = was_modifiable
  vim.bo[buffer].readonly = was_readonly
end

local function is_currantgit_buffer(buffer)
  return vim.api.nvim_buf_is_valid(buffer) and type(vim.b[buffer].currantgit_line_items) == "table"
end

-- The window whose cursor an action on `buffer` reads: the current one when
-- it shows `buffer` (the same surface can be open in two windows, each with
-- its own cursor and folds), else the first window that does.
local function surface_window(buffer)
  if vim.api.nvim_win_get_buf(0) == buffer then return vim.api.nvim_get_current_win() end
  return vim.fn.bufwinid(buffer)
end

-- The row an action under the cursor means: the visible one. Inside a
-- closed fold the cursor's line can be a hidden row (a refresh shifted
-- lines under it, or `zc` closed a fold around it); the fold's first line
-- is what the user sees there. That line stands for the whole fold only
-- when the fold is its own (a ">N" start: a heading, a file with its inline
-- diff, a hunk) or every row in it is the same item (a hunk's body). A fold
-- Vim makes of a run of sibling rows (`zc` on a file row folds the
-- section's file rows, heading left open) is no one item: nil, no row.
local function same_item(left, right)
  return type(left) == "table" and type(right) == "table" and left.kind == right.kind and left.id == right.id
    and left.mode == right.mode and left.path == right.path
end

local function cursor_row(window, buffer)
  local line = vim.api.nvim_win_get_cursor(window)[1]
  -- nvim_win_call returns one value.
  local start, finish = unpack(vim.api.nvim_win_call(window, function()
    return { vim.fn.foldclosed(line), vim.fn.foldclosedend(line) }
  end))
  if start == -1 then return line end
  local level = (vim.b[buffer].currantgit_fold_levels or {})[start]
  if type(level) == "string" and level:sub(1, 1) == ">" then return start end
  local line_items = vim.b[buffer].currantgit_line_items or {}
  for row = start + 1, finish do
    if not same_item(line_items[start], line_items[row]) then return nil end
  end
  return start
end

local function current_item(buffer)
  if not is_currantgit_buffer(buffer) then
    return nil
  end
  -- Read the cursor from a window actually showing `buffer`, not window 0:
  -- callers (M.discovery/M.which_key) accept an explicit buffer argument,
  -- and window 0's cursor belongs to whatever buffer is currently focused,
  -- which need not be `buffer` when it's shown in a background split or not
  -- shown at all.
  local window = surface_window(buffer)
  if window == -1 then
    return nil
  end
  local line = cursor_row(window, buffer)
  local item = line and vim.b[buffer].currantgit_line_items[line]
  return type(item) == "table" and item or nil
end

local function update_discovery(buffer)
  if not vim.api.nvim_buf_is_valid(buffer) or vim.bo[buffer].filetype ~= "currantgit" then
    return
  end
  local item = current_item(buffer)
  local available = actions.discovery(item, { buffer = buffer })
  local footer_start = vim.b[buffer].currantgit_footer_start
  if type(footer_start) ~= "number" then
    footer_start = vim.api.nvim_buf_line_count(buffer)
    vim.b[buffer].currantgit_footer_start = footer_start
  end
  local key_width = 0
  for _, action in ipairs(available) do
    key_width = math.max(key_width, vim.fn.strdisplaywidth(action.key))
  end
  local lines = { "Available actions" }
  local highlights = {
    { line = footer_start, start_col = 0, end_col = #lines[1], group = "CurrantGitHelpHeading" },
  }
  for _, action in ipairs(available) do
    local padding = string.rep(" ", key_width - vim.fn.strdisplaywidth(action.key) + 3)
    local help_line = action.key .. padding .. action.desc
    lines[#lines + 1] = help_line
    local line = footer_start + #lines - 1
    highlights[#highlights + 1] = { line = line, start_col = 0, end_col = #action.key, group = "CurrantGitHelpKey" }
    highlights[#highlights + 1] = {
      line = line,
      start_col = #action.key + #padding,
      end_col = #help_line,
      group = "CurrantGitHelpDescription",
    }
  end
  local line_count = vim.api.nvim_buf_line_count(buffer)
  set_modifiable(buffer, function()
    vim.api.nvim_buf_set_lines(buffer, footer_start - 1, line_count, false, lines)
  end)
  -- vim.b[buffer].x returns a fresh copy on each index, so mutating the
  -- table in place would silently discard the changes; copy, mutate, then
  -- write the whole table back with a direct assignment.
  local fold_levels = vim.deepcopy(vim.b[buffer].currantgit_fold_levels or {})
  for line = footer_start, line_count + #lines do fold_levels[line] = nil end
  for offset = 0, #lines - 1 do fold_levels[footer_start + offset] = 0 end
  vim.b[buffer].currantgit_fold_levels = fold_levels
  apply_status_highlights(buffer, highlights, footer_start - 1)
end

local HELP_TAGS = {
  status = "currantgit-status",
  log = "currantgit-log",
  branches = "currantgit-branches",
  worktrees = "currantgit-worktrees",
  activity = "currantgit-activity",
}

-- Opens this surface's section of doc/currantgit.txt. Plugin managers
-- normally generate doc/tags; when nothing has (a bare `rtp` checkout),
-- generate them once for CurrantGit's own doc directory and retry rather
-- than failing with E149.
open_help = function(buffer)
  local tag = HELP_TAGS[vim.b[buffer].currantgit_title] or "currantgit.txt"
  if pcall(vim.cmd.help, tag) then return end
  local doc = vim.api.nvim_get_runtime_file("doc/currantgit.txt", false)[1]
  if doc then
    pcall(vim.cmd.helptags, vim.fn.fnameescape(vim.fn.fnamemodify(doc, ":h")))
  end
  local ok, error_message = pcall(vim.cmd.help, tag)
  if not ok then
    vim.notify("CurrantGit: " .. tostring(error_message), vim.log.levels.ERROR)
  end
end

local function literal_pathspecs(paths)
  local pathspecs = {}
  for index, path in ipairs(paths) do pathspecs[index] = ":(literal)" .. path end
  return pathspecs
end

-- Joins hunks into one patch with each file's header emitted once and its
-- hunks in ascending pre-image order -- exactly the shape `git diff` itself
-- emits, so every hunk's line numbers refer to the same pre-image. Repeating
-- the header per hunk also applied correctly in testing (Git re-anchors each
-- section against the already-patched file), but that is not the shape the
-- hunks were generated in, so it isn't relied on.
combined_hunk_patch = function(hunks)
  local by_header, header_order = {}, {}
  for _, hunk in ipairs(hunks) do
    if type(hunk.patch) ~= "string" or hunk.patch == "" or type(hunk.header_lines) ~= "table" then
      return nil, "hunk has no applyable patch"
    end
    local header = table.concat(hunk.header_lines, "\n")
    if not by_header[header] then
      by_header[header] = {}
      header_order[#header_order + 1] = header
    end
    table.insert(by_header[header], hunk)
  end
  local lines = {}
  for _, header in ipairs(header_order) do
    lines[#lines + 1] = header
    table.sort(by_header[header], function(a, b) return a.old_start < b.old_start end)
    for _, hunk in ipairs(by_header[header]) do
      local body = vim.split(hunk.patch, "\n", { plain = true })
      -- A hunk's patch is its counted rows and a final newline: drop only
      -- the empty string that newline leaves. An empty row before it is a
      -- blank context line (diff.suppressBlankEmpty), part of the hunk.
      local last = #body
      if last > #hunk.header_lines and body[last] == "" then last = last - 1 end
      for index = #hunk.header_lines + 1, last do lines[#lines + 1] = body[index] end
    end
  end
  return table.concat(lines, "\n") .. "\n"
end

-- The loaded buffer showing <root>/<path>, if any.
local function buffer_for(root, path)
  local target = vim.uv.fs_realpath(vim.fs.joinpath(root, path))
  if not target then return nil end
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_is_loaded(buffer) and vim.api.nvim_buf_get_name(buffer) or ""
    if name ~= "" and vim.uv.fs_realpath(name) == target then return buffer end
  end
end

-- Each path's conflict marker length: the `conflict-marker-size` attribute
-- (`git help gitattributes`), 7 when unspecified. `callback(nil)` if Git
-- could not say. Paths here are literal, not pathspecs (`git help check-attr`).
local function marker_sizes(root, paths, callback)
  if #paths == 0 then
    callback({})
    return
  end
  execute(vim.list_extend({ git_command(), "check-attr", "-z", "conflict-marker-size", "--" }, vim.deepcopy(paths)),
    { cwd = root, text = true }, function(result)
      schedule(function()
        if result.code ~= 0 then
          callback(nil)
          return
        end
        local sizes = {}
        local fields = vim.split(result.stdout or "", "\0", { plain = true })
        for index = 1, #fields - 2, 3 do
          sizes[fields[index]] = tonumber(fields[index + 2]) or 7
        end
        callback(sizes)
      end)
    end)
end

-- Why a conflicted file must not be marked resolved (`git add`) yet, or nil.
-- Reads the file on disk at the moment of the key press, since that is what
-- Git would stage. Any line that opens or closes a conflict region at the
-- file's marker size blocks it, even one whose partner was deleted; bare
-- "=======" lines do not (Markdown headings). Binary and deleted sides have
-- no markers: Git decides.
local function conflict_blocker(root, path, size)
  local buffer = buffer_for(root, path)
  if buffer and vim.bo[buffer].modified then
    return path .. " has unsaved changes; write it first (Git stages the file on disk)"
  end
  if not size then
    return "could not read the conflict-marker-size attribute for " .. path
  end
  local file = io.open(vim.fs.joinpath(root, path), "rb")
  if not file then return nil end
  local content = file:read("*a")
  file:close()
  if content:find("\0", 1, true) then return nil end
  local open, close = string.rep("<", size), string.rep(">", size)
  local number = 0
  for line in (content .. "\n"):gmatch("(.-)\r?\n") do
    number = number + 1
    local run = line:sub(1, size)
    local rest = line:sub(size + 1, size + 1)
    if (run == open or run == close) and (rest == "" or rest == " ") then
      return ("%s still has conflict markers (line %d); resolve them, or :Git add to stage it anyway"):format(path, number)
    end
  end
end

-- Why `path` must not be unlinked directly, or nil. Git never writes
-- through a symlinked leading directory (it refuses "beyond a symbolic
-- link"), but a raw unlink follows one, out of the repository if it points
-- there. So every directory between the root and the file must be a real
-- directory (lstat, not stat), and the file itself must not be one. A
-- symlink as the last component is fine: unlink removes the link.
local function unsafe_to_unlink(root, path)
  local parts = vim.split(path, "/", { plain = true })
  local current = root
  for index = 1, #parts - 1 do
    current = vim.fs.joinpath(current, parts[index])
    local stat = vim.uv.fs_lstat(current)
    if not stat then return nil end -- nothing below a missing directory to delete
    if stat.type == "link" then return parts[index] .. " is a symbolic link" end
    if stat.type ~= "directory" then return parts[index] .. " is not a directory" end
  end
  local stat = vim.uv.fs_lstat(vim.fs.joinpath(root, path))
  if stat and stat.type == "directory" then return "it is a directory" end
  return nil
end

-- Re-reads unmodified buffers of a file Git just rewrote, without the
-- W11 "file changed" prompt :checktime would raise.
-- Loaded file buffers under `root` (Git's own directory excluded), as
-- { buffer, path } pairs. Paths are compared after resolving symlinks.
local function repository_buffers(root)
  local real_root = vim.uv.fs_realpath(root)
  local git_dir = real_root and vim.uv.fs_realpath(vim.fs.joinpath(root, ".git"))
  local result = {}
  if not real_root then return result end
  for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_is_loaded(buffer) and vim.bo[buffer].buftype == ""
      and vim.api.nvim_buf_get_name(buffer) or ""
    -- A buffer for a file not on disk (new, or deleted underneath it) still
    -- belongs here: resolve its nearest existing ancestor instead.
    local real = name ~= "" and vim.uv.fs_realpath(name)
    if name ~= "" and not real then
      local rest, parent = {}, name
      repeat
        table.insert(rest, 1, vim.fs.basename(parent))
        parent = vim.fs.dirname(parent)
        real = vim.uv.fs_realpath(parent)
      until real or parent == vim.fs.dirname(parent)
      real = real and vim.fs.joinpath(real, unpack(rest))
    end
    if real and (real .. "/"):sub(1, #real_root + 1) == real_root .. "/"
      and not (git_dir and (real .. "/"):sub(1, #git_dir + 1) == git_dir .. "/") then
      result[#result + 1] = { buffer = buffer, path = real:sub(#real_root + 2) }
    end
  end
  return result
end

local function reload_unmodified(root, path)
  local buffer = buffer_for(root, path)
  if buffer and not vim.bo[buffer].modified then
    vim.api.nvim_buf_call(buffer, function() vim.cmd("silent edit!") end)
  end
end

local function action_context(buffer)
  local root = vim.b[buffer].currantgit_root
  local function action(args, callback, input)
    -- Deliberately reuse the repository root captured when this buffer was
    -- populated, rather than re-deriving it from the live editor cwd. If we
    -- re-resolved here, a `:cd` to a different repository between issuing
    -- and confirming/completing a destructive action (e.g. the async gap
    -- while `vim.ui.select` is awaiting a discard confirmation) would run
    -- the mutation against the WRONG repository. See docs/audit for details.
    if not root then
      vim.notify("CurrantGit: unknown repository root for this buffer", vim.log.levels.ERROR)
      return
    end
    execute(vim.list_extend({ git_command() }, args), {
      cwd = root,
      text = true,
    }, function(result)
      schedule(function()
        if result.code ~= 0 then
          -- Some refusals ("nothing to commit") go to stdout, not stderr.
          local message = vim.trim(result.stderr or "")
          if message == "" then message = vim.trim(result.stdout or "") end
          vim.notify("CurrantGit: " .. (message ~= "" and message or "git action failed"), vim.log.levels.ERROR)
          return
        end
        callback(result)
      end)
    end, input)
  end
  local function apply_hunk(item, args, callback)
    if type(item.patch) ~= "string" or item.patch == "" then
      vim.notify("CurrantGit: hunk has no applyable patch", vim.log.levels.ERROR)
      return
    end
    action(args, callback, item.patch)
  end
  -- Hunks live in a diff surface or in a status buffer's inline `=` diffs;
  -- re-render whichever surface the hunk came from.
  local function refresh_hunk_surface()
    if vim.b[buffer].currantgit_title == "diff" then
      open_diff_args(vim.b[buffer].currantgit_diff_args, root)
    else
      open_status(root)
    end
  end
  local function refresh()
    if vim.b[buffer].currantgit_title == "log" then
      open_log(vim.b[buffer].currantgit_log_args, root)
    elseif vim.b[buffer].currantgit_title == "branches" then
      open_branches(root)
    elseif vim.b[buffer].currantgit_title == "worktrees" then
      open_worktrees(root)
    elseif vim.b[buffer].currantgit_title == "activity" then
      open_activity()
    else
      open_status(root)
    end
  end
  local context
  context = {
    buffer = buffer,
    root = root,
    refresh = refresh,
    help = function()
      open_help(buffer)
    end,
    open = function(item)
      navigation.update(0)
      if item.change_kind == "deleted" then
        open_deleted(item, root)
      else
        panes.edit("edit", root .. "/" .. item.path)
        navigation.visit(0)
      end
    end,
    diff = function(item)
      open_diff(item, root)
    end,
    blame = function(item)
      open_blame(item.path, root)
    end,
    stage = function(item)
      -- The `:(literal)` pathspec magic prefix disables Git's default
      -- wildcard/glob pathspec interpretation (see gitglossary(7),
      -- PATHSPECS). Without it, a real filename containing `*`, `?`, or `[`
      -- is treated as a glob and can silently apply this action to a
      -- completely different, unrelated file.
      local function add()
        action({ "add", "--", ":(literal)" .. item.path }, function() open_status(root) end)
      end
      if item.kind ~= "conflict-file" then
        add()
        return
      end
      marker_sizes(root, { item.path }, function(sizes)
        local reason = conflict_blocker(root, item.path, sizes and sizes[item.path])
        if reason then
          vim.notify("CurrantGit: " .. reason, vim.log.levels.WARN)
          return
        end
        add()
      end)
    end,
    unstage = function(item)
      action({ "restore", "--staged", "--", ":(literal)" .. item.path }, function() open_status(root) end)
    end,
    stage_hunk = function(item)
      apply_hunk(item, { "apply", "--cached", "--unidiff-zero" }, refresh_hunk_surface)
    end,
    unstage_hunk = function(item)
      apply_hunk(item, { "apply", "--cached", "--unidiff-zero", "--reverse" }, refresh_hunk_surface)
    end,
    -- Batch variants for visual selections: one Git call per batch, one
    -- `:(literal)` pathspec per path.
    stage_paths = function(paths, callback)
      action(vim.list_extend({ "add", "--" }, literal_pathspecs(paths)), callback or function() open_status(root) end)
    end,
    unstage_paths = function(paths, callback)
      action(vim.list_extend({ "restore", "--staged", "--" }, literal_pathspecs(paths)),
        callback or function() open_status(root) end)
    end,
    discard_paths = function(paths)
      vim.ui.select({ "Discard", "Cancel" }, {
        prompt = "Discard working-tree changes to " .. #paths .. " file(s)?\n  " .. table.concat(paths, "\n  ") .. "\n",
      }, function(choice)
        if choice ~= "Discard" then
          return
        end
        action(vim.list_extend({ "restore", "--worktree", "--" }, literal_pathspecs(paths)), function() open_status(root) end)
      end)
    end,
    -- All selected hunks go to Git as ONE patch, so `git apply` either
    -- applies every one of them or none (`git help apply`: it "fails the
    -- whole patch" when any hunk does not apply).
    apply_hunks = function(hunks, reverse)
      local patch, error_message = combined_hunk_patch(hunks)
      if not patch then
        vim.notify("CurrantGit: " .. error_message, vim.log.levels.ERROR)
        return
      end
      local args = { "apply", "--cached", "--unidiff-zero" }
      if reverse then args[#args + 1] = "--reverse" end
      action(args, refresh_hunk_surface, patch)
    end,
    commit = function(item)
      open_commit(item.commit, root)
    end,
    -- `git <operation> --<verb>` for the operation status shows. Re-read at
    -- the key press: if it is no longer the one on screen, refuse.
    operation = function(verb)
      local shown = vim.b[buffer].currantgit_operation
      with_git_dir(root, function(git_dir)
        local current = operation.read(git_dir)
        if not current or not operation.same(current, shown) then
          vim.notify("CurrantGit: the operation in progress changed since status was drawn; press r and try again",
            vim.log.levels.WARN)
          return
        end
        local function run()
          action({ current.kind, "--" .. verb }, function()
            mark_changed(root)
            refresh_current_status_if_stale()
          end)
        end
        if verb ~= "abort" then
          run()
          return
        end
        local confirm = "Abort " .. current.kind
        vim.ui.select({ confirm, "Cancel" }, {
          prompt = operation.describe(current) .. ". Abort it? Its resolutions and staged changes are lost.",
        }, function(choice)
          if choice == confirm then run() end
        end)
      end)
    end,
    -- Recreates the file's original conflict (`git checkout -m`), dropping
    -- edits to it, after confirmation.
    restore_conflict = function(item)
      local open = buffer_for(root, item.path)
      if open and vim.bo[open].modified then
        vim.notify("CurrantGit: " .. item.path .. " has unsaved changes; write or discard them first",
          vim.log.levels.WARN)
        return
      end
      vim.ui.select({ "Restore conflict", "Cancel" }, {
        prompt = "Recreate the conflict in " .. item.path .. "? Your edits to it are lost.",
      }, function(choice)
        if choice ~= "Restore conflict" then return end
        action({ "checkout", "-m", "--", ":(literal)" .. item.path }, function()
          reload_unmodified(root, item.path)
          open_status(root)
        end)
      end)
    end,
    -- Fugitive's 2X/3X: replace each conflicted file in the worktree with
    -- one side (`git checkout --ours|--theirs`, stage 2 or 3), after
    -- confirming. A side that deleted the file has no stage to check out
    -- (Git refuses: "does not have our version"), so taking it deletes the
    -- worktree file, as fugitive does. The index is not touched: the file
    -- stays unmerged until `s`, `R` can still recreate the conflict, and the
    -- other count takes the other side. Refuses if the stages changed
    -- since status was drawn.
    take_side = function(items, side)
      for _, item in ipairs(items) do
        local open = buffer_for(root, item.path)
        if open and vim.bo[open].modified then
          vim.notify("CurrantGit: " .. item.path .. " has unsaved changes; write or discard them first",
            vim.log.levels.WARN)
          return
        end
      end
      local paths = {}
      for _, item in ipairs(items) do paths[#paths + 1] = item.path end
      local function describe(item)
        return item.missing == side and (item.path .. " (" .. side .. " deleted it: delete the file)") or item.path
      end
      local prompt
      if #items == 1 then
        prompt = ("Take %s for %s? Your edits to it are lost."):format(side, describe(items[1]))
      else
        local listed = {}
        for _, item in ipairs(items) do listed[#listed + 1] = describe(item) end
        prompt = ("Take %s for %d conflicted files? Your edits to them are lost.\n  %s\n"):format(side, #items,
          table.concat(listed, "\n  "))
      end
      local confirm = "Take " .. side
      vim.ui.select({ confirm, "Cancel" }, { prompt = prompt }, function(choice)
        if choice ~= confirm then return end
        action(vim.list_extend({ "ls-files", "-u", "-z", "--" }, literal_pathspecs(paths)), function(result)
          local checkout, delete = {}, {}
          for _, item in ipairs(items) do
            -- Stage by stage: a sparse stages table (DU has 1 and 3) comes
            -- back from vim.b as { a, vim.NIL, c }.
            local now, shown, same = conflict.parse_unmerged(result.stdout, item.path), item.stages or {}, true
            for stage = 1, 3 do
              local was = shown[stage]
              if was == vim.NIL then was = nil end
              if now[stage] ~= was then same = false end
            end
            if not same then
              vim.notify("CurrantGit: " .. item.path .. " changed since status was drawn; press r and try again",
                vim.log.levels.WARN)
              return
            end
            if item.missing == side then
              local unsafe = unsafe_to_unlink(root, item.path)
              if unsafe then
                vim.notify("CurrantGit: not deleting " .. item.path .. ": " .. unsafe, vim.log.levels.WARN)
                return
              end
              delete[#delete + 1] = item.path
            else
              checkout[#checkout + 1] = item.path
            end
          end
          local function remove()
            for _, path in ipairs(delete) do
              local ok, err = vim.uv.fs_unlink(vim.fs.joinpath(root, path))
              if not ok and not (err or ""):match("^ENOENT") then
                vim.notify("CurrantGit: could not delete " .. path .. ": " .. tostring(err), vim.log.levels.ERROR)
              end
            end
            open_status(root)
          end
          if #checkout == 0 then
            remove()
            return
          end
          action(vim.list_extend({ "checkout", "--" .. side, "--" }, literal_pathspecs(checkout)), function()
            for _, path in ipairs(checkout) do reload_unmodified(root, path) end
            remove()
          end)
        end)
      end)
    end,
    -- Fugitive's `re`: `git rebase --edit-todo`, the todo opened in a split
    -- through git_editor. Refuses if the rebase is no longer the one shown.
    edit_todo = function()
      local shown = vim.b[buffer].currantgit_operation
      with_git_dir(root, function(git_dir)
        local current = operation.read(git_dir)
        if not current or not operation.same(current, shown) then
          vim.notify("CurrantGit: the operation in progress changed since status was drawn; press r and try again",
            vim.log.levels.WARN)
          return
        end
        action({ "rebase", "--edit-todo" }, function()
          mark_changed(root)
          refresh_current_status_if_stale()
        end)
      end)
    end,
    -- `git commit` with the given options. The message, if Git wants one, is
    -- edited in a split through git_editor; Git decides everything else.
    run_commit = function(args)
      action(vim.list_extend({ "commit" }, args), function(result)
        local summary = vim.split(vim.trim(result.stdout or ""), "\n", { plain = true })[1]
        if summary and summary ~= "" then vim.notify(summary) end
        mark_changed(root)
        refresh_current_status_if_stale()
      end)
    end,
    -- Runs `callback` only if the row's ref still points at the commit the
    -- row shows (docs/decisions/0016).
    ref_unchanged = function(item, doing, callback)
      execute({ git_command(), "rev-parse", "--verify", "-q", item.refname }, { cwd = root, text = true },
        function(result)
          schedule(function()
            if result.code ~= 0 or vim.trim(result.stdout or "") ~= item.commit then
              vim.notify("CurrantGit: not " .. doing .. ": " .. item.name
                .. " changed since the list was drawn; press r and try again", vim.log.levels.WARN)
              return
            end
            callback()
          end)
        end)
    end,
    branch_log = function(item)
      open_log({ "log", item.refname, "--" }, root)
    end,
    -- Git keeps local changes across a switch, or refuses; it cannot see
    -- unsaved buffers, whose later :w would undo the switch for that file.
    switch_branch = function(item)
      local unsaved = {}
      for _, entry in ipairs(repository_buffers(root)) do
        if vim.bo[entry.buffer].modified then unsaved[#unsaved + 1] = entry.path end
      end
      if #unsaved > 0 then
        vim.notify("CurrantGit: not switching to " .. item.name .. ": unsaved changes in "
          .. table.concat(unsaved, ", ") .. "; write or discard them first", vim.log.levels.WARN)
        return
      end
      -- `git branch` never creates a name starting with "-", but one can
      -- exist (update-ref, fetch); switch would read it as an option
      -- (`--orphan=x` empties the work tree) or "-" as @{-1}, even after --.
      if item.kind == "local-branch" and item.name:sub(1, 1) == "-" then
        vim.notify("CurrantGit: not switching to " .. vim.inspect(item.name)
          .. ": git switch would read a name starting with - as an option", vim.log.levels.WARN)
        return
      end
      local function switch(args)
        action(args, function(result)
          local summary = vim.split(vim.trim(result.stderr or ""), "\n", { plain = true })[1]
          if summary and summary ~= "" then vim.notify(summary) end
          for _, entry in ipairs(repository_buffers(root)) do
            if not vim.bo[entry.buffer].modified and vim.uv.fs_stat(vim.api.nvim_buf_get_name(entry.buffer)) then
              vim.api.nvim_buf_call(entry.buffer, function() vim.cmd("silent edit!") end)
            end
          end
          mark_changed(root)
          open_branches(root)
        end)
      end
      if item.kind == "local-branch" then
        -- --no-guess: a local row never turns into a new tracking branch.
        switch({ "switch", "--no-guess", item.name })
        return
      end
      -- A remote row creates a local branch named for the remote's branch.
      -- `git switch --track` is documented to derive that name from the
      -- refspec, but for a remote named "a/b" Git 2.50.1 names
      -- refs/remotes/a/b/feat "b/feat" (docs/gotchas.md). Strip the longest
      -- remote name instead and pass the name with -c.
      execute({ git_command(), "remote" }, { cwd = root, text = true }, function(result)
        schedule(function()
          local local_name
          for remote in (result.stdout or ""):gmatch("[^\n]+") do
            local prefix = "refs/remotes/" .. remote .. "/"
            if item.refname:sub(1, #prefix) == prefix and #item.refname > #prefix
              and (not local_name or #prefix > local_name.prefix) then
              local_name = { prefix = #prefix, name = item.refname:sub(#prefix + 1) }
            end
          end
          if not local_name then
            vim.notify("CurrantGit: not switching: no remote owns " .. item.refname, vim.log.levels.WARN)
            return
          end
          switch({ "switch", "--track", "-c", local_name.name, item.refname })
        end)
      end)
    end,
    delete_branch = function(item)
      local short = item.commit:sub(1, 7)
      local function still_there(callback) context.ref_unchanged(item, "deleting " .. item.name, callback) end
      local function deleted(result)
        local summary = vim.split(vim.trim(result.stdout or ""), "\n", { plain = true })[1]
        if summary and summary ~= "" then vim.notify(summary) end
        mark_changed(root)
        open_branches(root)
      end
      vim.ui.select({ "Delete " .. item.name, "Cancel" }, {
        prompt = "Delete branch " .. item.name .. " (" .. short .. ")?",
      }, function(_, choice)
        if choice ~= 1 then return end
        still_there(function()
          execute({ git_command(), "branch", "-d", "--", item.name }, { cwd = root, text = true }, function(result)
            schedule(function()
              if result.code == 0 then
                deleted(result)
                return
              end
              local message = vim.trim(result.stderr or "")
              if not message:find("not fully merged", 1, true) then
                vim.notify("CurrantGit: " .. (message ~= "" and message or "git branch -d failed"),
                  vim.log.levels.ERROR)
                return
              end
              vim.ui.select({ "Force delete " .. item.name, "Cancel" }, {
                prompt = item.name .. " is not fully merged; commits only it reaches will be"
                  .. " unreachable (it was " .. short .. "). Force delete?",
              }, function(_, force)
                if force ~= 1 then return end
                still_there(function() action({ "branch", "-D", "--", item.name }, deleted) end)
              end)
            end)
          end)
        end)
      end)
    end,
    create_branch = function(item)
      vim.ui.input({ prompt = "New branch at " .. item.name .. ": " }, function(name)
        if not name or name == "" then return end
        -- A mistyped name is the user's to fix, not a Git failure: ask
        -- check-ref-format (the rule `git branch` applies) first. It also
        -- prints the name Git would really create: `git branch` expands
        -- `@{-N}` (`@{-1}x` makes "mainx"), and the row must get the name
        -- that was typed.
        execute({ git_command(), "check-ref-format", "--branch", name }, { cwd = root, text = true }, function(check)
          schedule(function()
            if check.code ~= 0 then
              vim.notify("CurrantGit: " .. vim.inspect(name) .. " is not a valid branch name", vim.log.levels.WARN)
              return
            end
            local expanded = vim.trim(check.stdout or "")
            if expanded ~= name then
              vim.notify("CurrantGit: not creating " .. vim.inspect(name) .. ": Git would name it "
                .. vim.inspect(expanded) .. "; type the branch name itself", vim.log.levels.WARN)
              return
            end
            -- `--` keeps the name a name even if it starts like an option.
            -- The start is the refname (so a remote row sets up tracking),
            -- after checking it is still the commit the row shows.
            context.ref_unchanged(item, "creating " .. name, function()
              action({ "branch", "--", name, item.refname }, function()
                vim.notify("CurrantGit: created branch " .. name .. " at " .. item.name)
                mark_changed(root)
                open_branches(root)
              end)
            end)
          end)
        end)
      end)
    end,
    -- The R keys on a log row (docs/decisions/0018). `mode` is one of
    -- interactive, autosquash, upstream, push, reword, edit, drop. Every
    -- commit-specific mode rebases from the row's exact parent (or --root),
    -- and only when the commit is on HEAD and no merge would be flattened.
    rebase_from = function(item, mode)
      local unsaved = {}
      for _, entry in ipairs(repository_buffers(root)) do
        if vim.bo[entry.buffer].modified then unsaved[#unsaved + 1] = entry.path end
      end
      local function refuse(message)
        vim.notify("CurrantGit: not rebasing: " .. message, vim.log.levels.WARN)
      end
      if #unsaved > 0 then
        refuse("unsaved changes in " .. table.concat(unsaved, ", ") .. "; write or discard them first")
        return
      end
      -- Without a server Git's editor is `false` (git_editor.env): a reword,
      -- a squash! or a later --continue would stop the rebase halfway.
      if (vim.v.servername or "") == "" then
        refuse("no Neovim server (v:servername is empty) to open Git's editor in")
        return
      end
      local function git(args, callback)
        execute(vim.list_extend({ git_command() }, args), { cwd = root, text = true }, function(result)
          schedule(function() callback(result) end)
        end)
      end
      local function run(args, sequence_editor)
        -- A todo nobody reads gets full SHAs: Git resolves a todo word like
        -- rev-parse, so a short SHA that is also a branch name would pick
        -- the branch (docs/gotchas.md).
        local prefix = sequence_editor and { git_command(), "-c", "core.abbrev=no" } or { git_command() }
        execute(vim.list_extend(prefix, args),
          { cwd = root, text = true, sequence_editor = sequence_editor }, function(result)
            schedule(function()
              if result.code ~= 0 then
                local text = vim.trim((result.stderr or "") .. "\n" .. (result.stdout or ""))
                text = text:gsub("CurrantGit: ", "")
                vim.notify("CurrantGit: " .. (text ~= "" and text or "git rebase failed"), vim.log.levels.WARN)
              else
                -- Git's own result line; with rebase.updateRefs the last
                -- line is a ref name, so look for it.
                local text = (result.stderr or "") .. "\n" .. (result.stdout or "")
                local summary = text:match("(Successfully rebased[^\n]*)") or text:match("(Stopped at[^\n]*)")
                if summary then vim.notify("CurrantGit: " .. vim.trim(summary)) end
              end
              for _, entry in ipairs(repository_buffers(root)) do
                if not vim.bo[entry.buffer].modified and vim.uv.fs_stat(vim.api.nvim_buf_get_name(entry.buffer)) then
                  vim.api.nvim_buf_call(entry.buffer, function() vim.cmd("silent edit!") end)
                end
              end
              mark_changed(root)
              if vim.api.nvim_buf_is_valid(buffer) and vim.api.nvim_get_current_buf() == buffer then
                if vim.b[buffer].currantgit_title == "status" then
                  open_status(root)
                else
                  open_log(vim.b[buffer].currantgit_log_args, root)
                end
              end
            end)
          end)
      end
      -- Rebasing replays commits one by one; a merge in the range would be
      -- flattened. --rebase-merges is left to `:Git rebase`.
      local function no_merges(range, after)
        git({ "rev-list", "--merges", "-n", "1", range }, function(result)
          if result.code ~= 0 then
            refuse(vim.trim(result.stderr or "git rev-list failed"))
          elseif vim.trim(result.stdout or "") ~= "" then
            refuse("a merge commit (" .. vim.trim(result.stdout):sub(1, 7) .. ") is in the way and would be flattened; use :Git rebase -i --rebase-merges")
          else
            after()
          end
        end)
      end
      local function start(args, sequence_editor)
        if mode ~= "drop" then
          run(args, sequence_editor)
          return
        end
        vim.ui.select({ "Drop commit", "Cancel" }, {
          prompt = "Drop " .. item.commit:sub(1, 7) .. " " .. item.subject
            .. "? Its changes leave the branch; the reflog keeps it.",
        }, function(_, choice)
          if choice ~= 1 then return end
          -- Still on HEAD after the prompt (docs/decisions/0016).
          git({ "merge-base", "--is-ancestor", item.commit, "HEAD" }, function(result)
            if result.code ~= 0 then
              refuse(item.commit:sub(1, 7) .. " is no longer in the current branch; press r")
              return
            end
            run(args, sequence_editor)
          end)
        end)
      end
      local function from_commit()
        if #item.parents > 1 then
          refuse(item.commit:sub(1, 7) .. " is a merge commit")
          return
        end
        git({ "merge-base", "--is-ancestor", item.commit, "HEAD" }, function(result)
          if result.code ~= 0 then
            refuse(item.commit:sub(1, 7) .. " is not in the current branch")
            return
          end
          local base = item.parents[1]
          local args = { "rebase", "-i" }
          if mode == "autosquash" then
            args[#args + 1] = "--autosquash"
          elseif mode ~= "interactive" then
            -- The first step must be this commit (git_sequence_shim).
            args[#args + 1] = "--no-autosquash"
          end
          args[#args + 1] = base or "--root"
          local sequence_editor
          if mode == "autosquash" then
            sequence_editor = git_editor.sequence("keep", item.commit)
          elseif mode ~= "interactive" then
            sequence_editor = git_editor.sequence(mode, item.commit)
          end
          if base then
            no_merges(base .. "..HEAD", function() start(args, sequence_editor) end)
            return
          end
          -- No parents: a real root, or a shallow clone's boundary, whose
          -- parents are only missing here; --root would cut it loose.
          git({ "rev-parse", "--is-shallow-repository", "HEAD" }, function(check)
            local shallow, head = (check.stdout or ""):match("^(%S+)\n(%x+)")
            if check.code ~= 0 or not shallow then
              refuse(vim.trim(check.stderr or "git rev-parse failed"))
            elseif shallow == "true" then
              refuse(item.commit:sub(1, 7) .. " has no parents in this shallow clone; its history is incomplete")
            elseif mode == "drop" and head == item.commit then
              -- Git would leave an empty commit with no message behind.
              refuse(item.commit:sub(1, 7) .. " is the only commit")
            else
              no_merges("HEAD", function() start(args, sequence_editor) end)
            end
          end)
        end)
      end
      -- Git's own checks miss a merge with a clean index: rebase ran and
      -- deleted MERGE_HEAD. Refuse any operation in progress.
      with_git_dir(root, function(git_dir)
        local current = git_dir and operation.read(git_dir)
        if not git_dir then
          refuse("could not find the repository's Git directory")
        elseif current then
          refuse(operation.describe(current) .. " is in progress; finish or abort it first")
        elseif mode == "upstream" or mode == "push" then
          -- Git resolves @{upstream}/@{push}; its reason is the refusal
          -- (detached HEAD, push.default=nothing, a 'simple' push it cannot
          -- name; docs/gotchas.md). The full ID it names now is what the
          -- merge check and the rebase both use.
          local expression = mode == "upstream" and "@{upstream}" or "@{push}"
          git({ "rev-parse", "--symbolic-full-name", expression }, function(named)
            local ref = vim.trim(named.stdout or "")
            if named.code ~= 0 or not ref:match("^refs/") then
              local reason = (named.stderr or ""):match("fatal: ([^\n]+)") or ("Git cannot resolve " .. expression)
              if reason:find("ambiguous argument", 1, true) then
                reason = expression .. " names a remote-tracking branch that does not exist here (never fetched, or pruned)"
              end
              refuse(reason)
              return
            end
            git({ "rev-parse", "--verify", "-q", "--end-of-options", ref .. "^{commit}" }, function(resolved)
              local target = vim.trim(resolved.stdout or "")
              if resolved.code ~= 0 or not target:match("^%x+$") then
                refuse(ref .. " is not a commit")
                return
              end
              no_merges(target .. "..HEAD", function() run({ "rebase", "-i", target }) end)
            end)
          end)
        else
          from_commit()
        end
      end)
    end,
    worktree_status = function(item)
      open_status(item.path)
    end,
    remove_worktree = function(item)
      local unsaved = {}
      for _, entry in ipairs(repository_buffers(item.path)) do
        if vim.bo[entry.buffer].modified then unsaved[#unsaved + 1] = entry.path end
      end
      if #unsaved > 0 then
        vim.notify("CurrantGit: not removing " .. item.path .. ": unsaved changes in "
          .. table.concat(unsaved, ", ") .. "; write or discard them first", vim.log.levels.WARN)
        return
      end
      local where = item.branch and item.branch:gsub("^refs/heads/", "") or "detached"
      vim.ui.select({ "Remove worktree", "Cancel" }, {
        prompt = "Remove worktree " .. git_worktrees.display_path(item.path) .. " (" .. where
          .. ")? Its directory is deleted, ignored files included; branches are kept.",
      }, function(_, choice)
        if choice ~= 1 then return end
        -- Still the worktree the row shows, at the same HEAD and branch.
        execute(vim.list_extend({ git_command() }, git_worktrees.arguments()), { cwd = root, text = true },
          function(listing)
            schedule(function()
              local now
              for _, other in ipairs(git_worktrees.parse(listing.stdout or "", root, "")) do
                if other.path == item.path then now = other end
              end
              if listing.code ~= 0 or not now or now.head ~= item.head or now.branch ~= item.branch
                or (now.locked ~= nil) ~= (item.locked ~= nil) then
                vim.notify("CurrantGit: not removing " .. item.path
                  .. ": it changed since the list was drawn; press r and try again", vim.log.levels.WARN)
                return
              end
              -- Git deletes the directory recursively once `git status` in
              -- it is clean, and a worktree inside an ignored directory is
              -- not untracked there: it would go too, uncommitted work and
              -- all (git 2.50.1, docs/gotchas.md).
              local inside = (vim.uv.fs_realpath(item.path) or item.path) .. "/"
              for _, other in ipairs(git_worktrees.parse(listing.stdout or "", root, "")) do
                local where_other = vim.uv.fs_realpath(other.path) or other.path
                if other.path ~= item.path and ((where_other .. "/"):sub(1, #inside) == inside
                  or (other.path .. "/"):sub(1, #item.path + 1) == item.path .. "/") then
                  vim.notify("CurrantGit: not removing " .. item.path .. ": worktree " .. other.path
                    .. " is at or inside it", vim.log.levels.WARN)
                  return
                end
              end
              -- Git refuses a worktree with changes or a lock; that is the
              -- user's to settle, so it is a warning, not a failure.
              execute({ git_command(), "worktree", "remove", "--", item.path }, { cwd = root, text = true },
                function(result)
                  schedule(function()
                    if result.code ~= 0 then
                      vim.notify("CurrantGit: " .. vim.trim(result.stderr or "git worktree remove failed"),
                        vim.log.levels.WARN)
                      return
                    end
                    vim.notify("CurrantGit: removed worktree " .. item.path)
                    mark_changed(root)
                    open_worktrees(root)
                  end)
                end)
            end)
          end)
      end)
    end,
    -- `git worktree add -- <path> [<branch>]`, the path relative to the
    -- repository root as Git resolves it. Without a branch Git creates one
    -- named after the directory.
    --
    -- `branch_item` is a local-branch row. `git worktree add` does not take
    -- its <commit-ish> literally ("-" is @{-1}; a branch named HEAD is the
    -- commit HEAD, detached; a deleted branch falls through to a tag of the
    -- same name), so the name must pass check-ref-format unchanged and the
    -- ref must still be the row's commit.
    add_worktree = function(branch_item, after)
      local branch = branch_item and branch_item.name
      local default = "../" .. vim.fs.basename(root) .. "-" .. (branch and branch:gsub("/", "-") or "")
      vim.ui.input({
        prompt = branch and ("Worktree for " .. branch .. " at: ") or "New worktree at: ",
        default = default,
      }, function(path)
        if not path or vim.trim(path) == "" then return end
        -- Git gets no shell, so expand `~` here; `~user` is not expanded
        -- and would become a directory literally named that.
        if path == "~" or path:sub(1, 2) == "~/" then
          path = vim.fs.normalize(path)
        elseif path:sub(1, 1) == "~" then
          vim.notify("CurrantGit: not adding " .. vim.inspect(path) .. ": only ~/ is expanded; give the full path",
            vim.log.levels.WARN)
          return
        end
        -- Without a branch Git runs `git branch <directory name> HEAD`, no
        -- `--`: a directory "-D" ran `git branch -D HEAD` (git 2.50.1).
        if not branch and vim.fs.basename((path:gsub("/+$", ""))):sub(1, 1) == "-" then
          vim.notify("CurrantGit: not adding " .. path .. ": its directory name starts with \"-\","
            .. " which Git would pass to git branch as an option", vim.log.levels.WARN)
          return
        end
        local args = { git_command(), "worktree", "add", "--", path }
        if branch then args[#args + 1] = branch end
        local function add() execute(args, { cwd = root, text = true }, function(result)
          schedule(function()
            if result.code ~= 0 then
              vim.notify("CurrantGit: " .. vim.trim(result.stderr or "git worktree add failed"), vim.log.levels.WARN)
              return
            end
            local summary = vim.split(vim.trim(result.stderr or ""), "\n", { plain = true })[1]
            vim.notify("CurrantGit: added worktree " .. path .. (summary and summary ~= "" and " (" .. summary .. ")" or ""))
            mark_changed(root)
            after()
          end)
        end) end
        if not branch then
          add()
          return
        end
        execute({ git_command(), "check-ref-format", "--branch", branch }, { cwd = root, text = true }, function(check)
          schedule(function()
            if check.code ~= 0 or vim.trim(check.stdout or "") ~= branch then
              vim.notify("CurrantGit: not adding a worktree for " .. vim.inspect(branch)
                .. ": not a valid branch name for git worktree add", vim.log.levels.WARN)
              return
            end
            context.ref_unchanged(branch_item, "adding a worktree for " .. branch, add)
          end)
        end)
      end)
    end,
    discard = function(item)
      vim.ui.select({ "Discard", "Cancel" }, {
        prompt = "Discard working-tree changes to " .. item.path .. "?",
      }, function(choice)
        if choice ~= "Discard" then
          return
        end
        action({ "restore", "--worktree", "--", ":(literal)" .. item.path }, function() open_status(root) end)
      end)
    end,
  }
  return context
end

-- `gq` quits any surface (docs: currantgit-quit). A surface that opened
-- its own split closes it; otherwise the window goes back to the non-
-- CurrantGit buffer the first surface replaced in it.
local function remember_origin()
  local current = vim.api.nvim_get_current_buf()
  if vim.b[current].currantgit_title == nil then
    vim.w.currantgit_origin = current
  end
end

local function quit_surface()
  local window = vim.api.nvim_get_current_win()
  local others = #vim.api.nvim_tabpage_list_wins(0) > 1
  local origin = vim.w.currantgit_origin
  if vim.w.currantgit_split and others then
    vim.api.nvim_win_close(window, false)
  elseif origin and vim.api.nvim_buf_is_valid(origin) then
    vim.api.nvim_set_current_buf(origin)
  elseif others then
    vim.api.nvim_win_close(window, false)
  else
    vim.cmd("enew")
  end
end

local function map_quit(buffer)
  vim.keymap.set("n", "gq", quit_surface, { buffer = buffer, silent = true, desc = "CurrantGit: quit" })
end

open_deleted = function(item, root)
  local error_message
  if not root then root, error_message = repository_root() end
  if not root then
    vim.notify("CurrantGit: " .. error_message, vim.log.levels.ERROR)
    return
  end
  -- `git help gitrevisions`: `:[<n>:]<path>` optionally reads a leading
  -- stage number (0-3) followed by a colon before the path. The shorthand
  -- with no stage number (bare `:<path>`) is ambiguous for a real filename
  -- that itself starts with a digit 0-3 followed by a colon (e.g.
  -- `2:file.txt`): Git parses `:2:file.txt` as "stage 2, path file.txt",
  -- not "stage 0, path 2:file.txt". The explicit `:0:<path>` form has no
  -- such ambiguity -- Git only strips one stage-number prefix, not a
  -- repeated one, so it still resolves correctly even when the path itself
  -- starts with a digit-colon sequence.
  local is_staged_delete = item.status:sub(1, 1) == "D"
  local target = is_staged_delete and ("HEAD:" .. item.path) or (":0:" .. item.path)
  execute({ git_command(), "show", target }, {
    cwd = root,
    text = true,
  }, function(result)
    schedule(function()
      if result.code ~= 0 then
        vim.notify("CurrantGit: " .. (result.stderr or "could not read deleted file"), vim.log.levels.ERROR)
        return
      end
      local name = "currantgit://deleted/" .. item.path
      local buffer = vim.fn.bufnr(name)
      if buffer < 0 or not vim.api.nvim_buf_is_valid(buffer) then
        buffer = vim.api.nvim_create_buf(false, true)
        vim.api.nvim_buf_set_name(buffer, name)
      end
      remember_origin()
      vim.api.nvim_set_current_buf(buffer)
      map_quit(buffer)
      set_modifiable(buffer, function()
        vim.api.nvim_buf_set_lines(buffer, 0, -1, false, vim.split(result.stdout or "", "\n", { plain = true }))
      end)
      vim.bo[buffer].buftype = "nofile"
      vim.bo[buffer].bufhidden = "hide"
      vim.bo[buffer].modifiable = false
      vim.bo[buffer].readonly = true
      vim.bo[buffer].filetype = vim.filetype.match({ filename = item.path }) or ""
      vim.b[buffer].currantgit_title = "deleted"
      vim.b[buffer].currantgit_item = item
      navigation.visit(0)
    end)
  end)
end

-- Window options that must hold on the source while blame is bound to it:
-- wrapped or folded source lines would no longer map 1:1 onto blame rows.
local BLAME_SOURCE_OPTIONS = { "scrollbind", "cursorbind", "wrap", "foldenable" }

open_blame = function(path, root)
  local error_message
  if not root then root, error_message = repository_root() end
  if not root then
    vim.notify("CurrantGit: " .. error_message, vim.log.levels.ERROR)
    return
  end
  local source_buffer = vim.api.nvim_get_current_buf()
  -- Blaming from a blame window means "re-blame its source": work from the
  -- source window, or `:edit` below would replace the annotations instead.
  local blamed_source = vim.b[source_buffer].currantgit_blame_source
  if blamed_source and vim.fn.bufwinid(blamed_source) ~= -1 then
    vim.api.nvim_set_current_win(vim.fn.bufwinid(blamed_source))
    source_buffer = blamed_source
  end
  if vim.fn.fnamemodify(vim.api.nvim_buf_get_name(source_buffer), ":.") ~= path then
    panes.edit("edit", root .. "/" .. path)
    source_buffer = vim.api.nvim_get_current_buf()
  end
  execute({ git_command(), "blame", "--line-porcelain", "--", path }, {
    cwd = root,
    text = true,
  }, function(result)
    schedule(function()
      if result.code ~= 0 then
        vim.notify("CurrantGit: " .. (result.stderr or "git blame failed"), vim.log.levels.ERROR)
        return
      end
      local rows = blame.parse(result.stdout or "")
      local lines, highlights = blame.render(rows)
      -- Mirrors fugitive: re-blaming replaces the old annotation window
      -- rather than stacking another one (and the old buffer's name would
      -- otherwise make nvim_buf_set_name fail with E95).
      local name = "currantgit://blame/" .. path
      local existing = vim.fn.bufnr(name)
      if existing > 0 and vim.api.nvim_buf_is_valid(existing) then
        vim.api.nvim_buf_delete(existing, { force = true })
      end
      local source_window = vim.fn.bufwinid(source_buffer)
      if source_window == -1 then
        vim.notify("CurrantGit: blame source is no longer shown in a window", vim.log.levels.WARN)
        return
      end
      vim.api.nvim_set_current_win(source_window)
      vim.cmd("leftabove vsplit")
      local buffer = vim.api.nvim_create_buf(false, true)
      vim.api.nvim_set_current_buf(buffer)
      vim.api.nvim_buf_set_name(buffer, name)
      vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
      for _, highlight in ipairs(highlights) do
        vim.api.nvim_buf_set_extmark(buffer, blame_namespace, highlight.line - 1, highlight.start_col, {
          end_col = highlight.end_col,
          hl_group = highlight.group,
        })
      end
      vim.bo[buffer].buftype = "nofile"
      vim.bo[buffer].bufhidden = "hide"
      vim.bo[buffer].modifiable = false
      vim.bo[buffer].readonly = true
      vim.bo[buffer].filetype = "git"
      vim.b[buffer].currantgit_title = "blame"
      vim.b[buffer].currantgit_blame_rows = rows
      vim.b[buffer].currantgit_blame_source = source_buffer
      vim.b[buffer].currantgit_root = root
      local width = 1
      for _, line in ipairs(lines) do width = math.max(width, vim.fn.strdisplaywidth(line)) end

      local saved_source
      local function bind()
        local blame_window = vim.fn.bufwinid(buffer)
        local bound_source = vim.fn.bufwinid(source_buffer)
        -- Already bound (the BufWinEnter from creating this window lands
        -- after the initial bind): re-saving now would capture our own
        -- overrides as the source's "original" options.
        if saved_source or blame_window == -1 or bound_source == -1 then return end
        saved_source = { window = bound_source }
        for _, option in ipairs(BLAME_SOURCE_OPTIONS) do
          saved_source[option] = vim.wo[bound_source][option]
        end
        vim.wo[bound_source].wrap = false
        vim.wo[bound_source].foldenable = false
        local wo = vim.wo[blame_window]
        wo.number = false
        wo.relativenumber = false
        wo.wrap = false
        wo.list = false
        wo.foldenable = false
        wo.foldcolumn = "0"
        wo.signcolumn = "no"
        wo.cursorline = true
        wo.winfixwidth = true
        vim.api.nvim_win_set_width(blame_window, width + 1)
        -- Align before binding: scrollbind preserves whatever offset the
        -- windows had when it was turned on.
        local view = vim.api.nvim_win_call(bound_source, vim.fn.winsaveview)
        vim.api.nvim_win_call(blame_window, function()
          vim.fn.winrestview({ topline = view.topline, lnum = view.lnum, col = 0 })
        end)
        for _, window in ipairs({ blame_window, bound_source }) do
          vim.wo[window].scrollbind = true
          vim.wo[window].cursorbind = true
        end
        vim.api.nvim_win_call(bound_source, function() vim.cmd("syncbind") end)
      end
      local function unbind()
        local blame_window = vim.fn.bufwinid(buffer)
        if blame_window ~= -1 then
          vim.wo[blame_window].scrollbind = false
          vim.wo[blame_window].cursorbind = false
          vim.wo[blame_window].winfixwidth = false
        end
        if saved_source and vim.api.nvim_win_is_valid(saved_source.window) then
          for _, option in ipairs(BLAME_SOURCE_OPTIONS) do
            vim.wo[saved_source.window][option] = saved_source[option]
          end
        end
        saved_source = nil
      end

      vim.keymap.set("n", "<CR>", function()
        local row = vim.b[buffer].currantgit_blame_rows[vim.api.nvim_win_get_cursor(0)[1]]
        if row then open_commit(row.commit, vim.b[buffer].currantgit_root) end
      end, { buffer = buffer, silent = true, desc = "Open blamed commit" })
      vim.keymap.set("n", "gq", function() vim.cmd("close") end, {
        buffer = buffer,
        silent = true,
        desc = "Close blame and return",
      })
      -- The blame window can show other buffers (<CR> opens a commit in
      -- it; CTRL-O comes back), so binding follows the blame buffer in and
      -- out of its window instead of being set once.
      local group = vim.api.nvim_create_augroup("CurrantGitBlame" .. buffer, { clear = true })
      vim.api.nvim_create_autocmd("BufWinLeave", {
        group = group,
        buffer = buffer,
        callback = function()
          unbind()
          -- Opening a commit in the annotation-width window would be
          -- unreadable; give it a normal share of the screen back.
          local blame_window = vim.fn.bufwinid(buffer)
          if blame_window ~= -1 and #vim.api.nvim_tabpage_list_wins(0) > 1 then
            vim.api.nvim_win_set_width(blame_window, math.floor(vim.o.columns / 2))
          end
        end,
      })
      vim.api.nvim_create_autocmd("BufWinEnter", {
        group = group,
        buffer = buffer,
        callback = function() vim.schedule(bind) end,
      })
      vim.api.nvim_create_autocmd("BufWipeout", {
        group = group,
        buffer = buffer,
        callback = function()
          unbind()
          pcall(vim.api.nvim_del_augroup_by_id, group)
        end,
      })
      bind()
      navigation.visit(0)
    end)
  end)
end

open_commit = function(commit, root)
  local error_message
  if not root then root, error_message = repository_root() end
  if not root then
    vim.notify("CurrantGit: " .. error_message, vim.log.levels.ERROR)
    return
  end
  -- "--": a revision that is also a file name in the worktree is still a
  -- revision, not "ambiguous argument: both revision and filename".
  execute({ git_command(), "show", "--stat", "--patch", "--decorate", commit, "--" }, {
    cwd = root,
    text = true,
  }, function(result)
    schedule(function()
      if result.code ~= 0 then
        vim.notify("CurrantGit: " .. (result.stderr or "git show failed"), vim.log.levels.ERROR)
        return
      end
      navigation.update(0)
      local lines = vim.split(vim.trim(result.stdout or ""), "\n", { plain = true })
      local buffer = set_buffer(lines, {}, "commit/" .. commit:sub(1, 8), {}, root)
      diff_syntax.clear(buffer)
      diff_syntax.apply(buffer, 0, lines)
      navigation.visit(0)
    end)
  end)
end

local function dispatch_current(buffer, id)
  local item = current_item(buffer)
  local ok, error_message = actions.dispatch(id, action_context(buffer), item)
  if not ok and error_message then
    vim.notify("CurrantGit: " .. error_message, vim.log.levels.WARN)
  end
end

-- Some physical keys resolve to a different action depending on the kind of
-- item under the cursor (e.g. `=` toggles a section's native fold on a
-- heading, but toggles a change item's inline diff on a file row). Resolve
-- through the same which_key() projection the discovery bar and WhichKey
-- integration already use, instead of hardcoding one action id per key.
local function dispatch_current_key(buffer, key)
  local item = current_item(buffer)
  local binding = actions.which_key(item, action_context(buffer))[key]
  if binding then
    binding.action()
  end
end

-- Every unique item on the visual selection's lines, in buffer order. File
-- rows dedupe by path (a mixed file's staged and unstaged rows are one
-- pathspec); hunks by mode and patch text, since inline diffs of
-- different files each number their hunks from 1.
local function selected_items(buffer)
  local first, last = vim.fn.line("v"), vim.fn.line(".")
  if first > last then first, last = last, first end
  vim.cmd("normal! " .. vim.api.nvim_replace_termcodes("<Esc>", true, false, true))
  local line_items = vim.b[buffer].currantgit_line_items or {}
  local seen, items = {}, {}
  for line = first, last do
    local item = line_items[line]
    if type(item) == "table" and (item.kind == "change" or item.kind == "conflict-file" or item.kind == "hunk") then
      local key = item.kind ~= "hunk" and (item.kind .. "\0" .. item.path)
        or ("hunk\0" .. tostring(item.mode) .. "\0" .. tostring(item.patch))
      if not seen[key] then
        seen[key] = true
        items[#items + 1] = item
      end
    end
  end
  return items
end

local function is_available(id, context, item)
  for _, action in ipairs(actions.available(item, context)) do
    if action.id == id then return true end
  end
  return false
end

local function report_skipped(skipped, reason)
  if #skipped > 0 then
    vim.notify("CurrantGit: skipped " .. table.concat(skipped, ", ") .. " (" .. reason .. ")", vim.log.levels.WARN)
  end
end

-- Visual `s`/`u`/`-`/`X`. `key` names the action family; each selected
-- item is checked against the same registry predicate its normal-mode
-- action uses, and anything that does not qualify is skipped and reported.
local function dispatch_selection(buffer, key, count)
  local items = selected_items(buffer)
  local context = action_context(buffer)
  local files, hunks = {}, {}
  for _, item in ipairs(items) do
    if item.kind == "change" or item.kind == "conflict-file" then files[#files + 1] = item else hunks[#hunks + 1] = item end
  end
  if #files > 0 and #hunks > 0 then
    vim.notify("CurrantGit: selection mixes files and hunks; select one or the other", vim.log.levels.WARN)
    return
  end
  if #files == 0 and #hunks == 0 then
    return
  end
  if #hunks > 0 then
    local id = ({ s = "hunk.stage", u = "hunk.unstage" })[key]
    if not id then
      vim.notify("CurrantGit: " .. key .. " does not apply to hunks", vim.log.levels.WARN)
      return
    end
    local chosen, skipped = {}, {}
    for _, hunk in ipairs(hunks) do
      if is_available(id, context, hunk) then
        chosen[#chosen + 1] = hunk
      else
        skipped[#skipped + 1] = tostring(hunk.path) .. " " .. tostring(hunk.header)
      end
    end
    report_skipped(skipped, id .. " unavailable")
    if #chosen > 0 then context.apply_hunks(chosen, key == "u") end
    return
  end
  -- Visual 2X/3X: take a side for every selected conflict; plain changes
  -- are skipped and named, never discarded.
  if key == "X" and (count == 2 or count == 3) then
    local id = count == 2 and "conflict-file.take_ours" or "conflict-file.take_theirs"
    local chosen, skipped = {}, {}
    for _, item in ipairs(files) do
      if is_available(id, context, item) then chosen[#chosen + 1] = item else skipped[#skipped + 1] = item.path end
    end
    report_skipped(skipped, id .. " unavailable")
    if #chosen > 0 then context.take_side(chosen, count == 2 and "ours" or "theirs") end
    return
  end
  local root = vim.b[buffer].currantgit_root
  local conflicted = {}
  for _, item in ipairs(files) do
    if item.kind == "conflict-file" then conflicted[#conflicted + 1] = item.path end
  end
  marker_sizes(root, conflicted, function(sizes)
  -- Conflicted files with markers left (or unsaved) are never staged.
  local function blocked(item)
    local reason = item.kind == "conflict-file" and conflict_blocker(root, item.path, sizes and sizes[item.path])
    if reason then vim.notify("CurrantGit: skipped " .. reason, vim.log.levels.WARN) end
    return reason
  end
  local function partition(id)
    local chosen, skipped = {}, {}
    for _, item in ipairs(files) do
      if not is_available(id, context, item) then
        skipped[#skipped + 1] = item.path
      elseif not (id == "item.stage" and blocked(item)) then
        chosen[#chosen + 1] = item.path
      end
    end
    report_skipped(skipped, id .. " unavailable")
    return chosen
  end
  if key == "s" then
    local paths = partition("item.stage")
    if #paths > 0 then context.stage_paths(paths) end
  elseif key == "u" then
    local paths = partition("item.unstage")
    if #paths > 0 then context.unstage_paths(paths) end
  elseif key == "X" then
    local paths = partition("item.discard")
    if #paths > 0 then context.discard_paths(paths) end
  elseif key == "-" then
    -- Same per-item rule as item.toggle: anything with staged content
    -- unstages, everything else stages. At most two Git calls.
    local to_stage, to_unstage = {}, {}
    for _, item in ipairs(files) do
      if item.kind ~= "conflict-file" and item.status ~= "??" and item.status:sub(1, 1) ~= " " then
        to_unstage[#to_unstage + 1] = item.path
      elseif not blocked(item) then
        to_stage[#to_stage + 1] = item.path
      end
    end
    local function stage()
      if #to_stage > 0 then context.stage_paths(to_stage) else context.refresh() end
    end
    if #to_unstage > 0 then context.unstage_paths(to_unstage, stage) else stage() end
  end
  end)
end

-- The log's R rebase keys, on status commit rows only (docs/decisions/0019).
-- Elsewhere in status `R` is restore-conflict, and a buffer mapping that
-- starts with R would make it wait out 'timeoutlen'; so the R keys are
-- mapped while the cursor is on a commit row, and `R` itself is restore
-- again everywhere else.
local STATUS_REBASE_KEYS = { "Ri", "Rf", "Ru", "Rp", "Rw", "Rm", "Rd" }

-- Opening or closing a fold changes the row shown without moving the
-- cursor or firing CursorMoved (`zc` over a commit's hunk lines shows the
-- commit row), so `R` checks the row again when pressed: stale keys are
-- re-synced and the R read again (cursor_row; docs/gotchas.md).
local sync_status_rebase_keys

local function status_R(buffer)
  local on_commit = vim.b[buffer].currantgit_rebase_keys
  if sync_status_rebase_keys(buffer) ~= on_commit and not on_commit then
    -- Now on a commit row: read this R again, ahead of what was typed
    -- after it, with the R keys mapped.
    vim.api.nvim_feedkeys("R", "mi", false)
  elseif not vim.b[buffer].currantgit_rebase_keys then
    dispatch_current(buffer, "conflict.restore")
  end
  -- On a commit row, R alone does nothing: as on the log, an unfinished R
  -- must not fall back to Replace mode.
end

sync_status_rebase_keys = function(buffer)
  local item = current_item(buffer)
  local on_commit = type(item) == "table" and item.kind == "commit"
  if vim.b[buffer].currantgit_rebase_keys == on_commit then return on_commit end
  vim.b[buffer].currantgit_rebase_keys = on_commit
  if on_commit then
    for _, key in ipairs(STATUS_REBASE_KEYS) do
      vim.keymap.set("n", key, function() dispatch_current_key(buffer, key) end, {
        buffer = buffer, silent = true, desc = "CurrantGit rebase",
      })
    end
  else
    for _, key in ipairs(STATUS_REBASE_KEYS) do pcall(vim.keymap.del, "n", key, { buffer = buffer }) end
  end
  vim.keymap.set("n", "R", function() status_R(buffer) end, {
    buffer = buffer, silent = true,
    desc = on_commit and "CurrantGit rebase keys (Ri Rf Ru Rp Rw Rm Rd)" or "CurrantGit",
  })
  return on_commit
end

-- Vim's Visual `R` replaces the selected lines, which a read-only surface
-- refuses with E21. CurrantGit's R keys act on one row, so say that.
-- Select mode's `R` would replace the selection the same way.
visual_R = function(buffer)
  vim.keymap.set({ "x", "s" }, "R", function()
    vim.cmd("normal! \27")
    vim.notify("CurrantGit: R acts on one row: Ri Rf Ru Rp Rw Rm Rd on a commit, R on a conflict")
  end, { buffer = buffer, silent = true, desc = "CurrantGit" })
end

-- zc/zo/za and friends change the row shown under the cursor without
-- moving it, so no CursorMoved fires (docs/gotchas.md). SafeState runs
-- once Neovim is idle again; when the row shown has changed, run the
-- surface's CursorMoved work for it.
follow_folds = function(buffer, group, callback)
  local last
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group, buffer = buffer,
    callback = function()
      last = vim.api.nvim_get_current_win() .. ":" .. tostring(cursor_row(0, buffer))
    end,
  })
  vim.api.nvim_create_autocmd("SafeState", {
    group = group,
    callback = function()
      -- Not buffer-local, so not removed with the buffer: a wiped status
      -- would leave one behind per :Git. Returning true deletes it.
      if not vim.api.nvim_buf_is_valid(buffer) then return true end
      if vim.api.nvim_get_current_buf() ~= buffer or vim.api.nvim_get_mode().mode ~= "n" then return end
      local now = vim.api.nvim_get_current_win() .. ":" .. tostring(cursor_row(0, buffer))
      if now == last then return end
      last = now
      callback()
    end,
  })
end

local function attach_status(buffer)
  navigation.visit(0)
  local map = function(mode, lhs, rhs)
    vim.keymap.set(mode, lhs, rhs, { buffer = buffer, silent = true, desc = "CurrantGit" })
  end
  map("n", "<CR>", function() dispatch_current_key(buffer, "<CR>") end)
  map("n", "]x", function() dispatch_current(buffer, "conflict.next") end)
  map("n", "[x", function() dispatch_current(buffer, "conflict.prev") end)
  map("n", "d", function() dispatch_current(buffer, "item.diff") end)
  map("n", "D", function() dispatch_current(buffer, "item.diff_split") end)
  map("n", "b", function() dispatch_current(buffer, "item.blame") end)
  -- `s`/`u` resolve per item kind: a file row stages the file, a hunk in
  -- an inline `=` diff stages just that hunk.
  map("n", "s", function() dispatch_current_key(buffer, "s") end)
  map("n", "u", function() dispatch_current_key(buffer, "u") end)
  map("n", "-", function() dispatch_current(buffer, "item.toggle") end)
  -- Fugitive's X: a count of 2 or 3 takes ours or theirs for a conflict;
  -- a plain X never touches a conflicted file.
  map("n", "X", function()
    local count = vim.v.count
    if count == 2 or count == 3 then
      dispatch_current(buffer, count == 2 and "conflict-file.take_ours" or "conflict-file.take_theirs")
      return
    end
    local item = current_item(buffer)
    if type(item) == "table" and item.kind == "conflict-file" then
      vim.notify("CurrantGit: use 2X to take ours or 3X to take theirs for " .. item.path, vim.log.levels.WARN)
      return
    end
    dispatch_current(buffer, "item.discard")
  end)
  map("n", "r", function() dispatch_current(buffer, "surface.refresh") end)
  map("n", "g?", function() dispatch_current(buffer, "surface.help") end)
  map("n", "=", function() dispatch_current_key(buffer, "=") end)
  map("n", "gp", function() jump_to_commits(buffer, "unpushed", vim.v.count) end)
  map("n", "gP", function() jump_to_commits(buffer, "unpulled", vim.v.count) end)
  for _, key in ipairs({ "cc", "ca", "ce", "cw", "cvc", "cva" }) do
    map("n", key, function() dispatch_current_key(buffer, key) end)
  end
  vim.b[buffer].currantgit_rebase_keys = nil
  sync_status_rebase_keys(buffer)
  -- Only while an operation is in progress: a permanent `rr` would make
  -- every plain `r` (refresh) wait out 'timeoutlen'.
  local op = vim.b[buffer].currantgit_operation
  for key, id in pairs({ rr = "operation.continue", rs = "operation.skip", ra = "operation.abort",
    re = "operation.edit_todo" }) do
    if op and is_available(id, action_context(buffer), nil) then
      map("n", key, function() dispatch_current(buffer, id) end)
    else
      pcall(vim.keymap.del, "n", key, { buffer = buffer })
    end
  end
  for _, key in ipairs({ "s", "u", "-", "X" }) do
    map("x", key, function() dispatch_selection(buffer, key, vim.v.count) end)
  end
  visual_R(buffer)
  local group = vim.api.nvim_create_augroup("CurrantGitStatus" .. buffer, { clear = true })
  local function follow()
    sync_status_rebase_keys(buffer)
    -- Skip while the cursor is inside the action list itself: it has no
    -- line item, so recomputing there would shrink the list to the
    -- item-less actions out from under the cursor while the user is
    -- reading or yanking it.
    local footer_start = vim.b[buffer].currantgit_footer_start
    local cursor_line = vim.api.nvim_win_get_cursor(0)[1]
    if type(footer_start) == "number" and cursor_line >= footer_start then
      return
    end
    update_discovery(buffer)
  end
  vim.api.nvim_create_autocmd("CursorMoved", { group = group, buffer = buffer, callback = follow })
  follow_folds(buffer, group, follow)
  update_discovery(buffer)
end

attach_diff = function(buffer)
  vim.keymap.set("n", "s", function() dispatch_current(buffer, "hunk.stage") end, {
    buffer = buffer, silent = true, desc = "Stage diff hunk",
  })
  vim.keymap.set("n", "u", function() dispatch_current(buffer, "hunk.unstage") end, {
    buffer = buffer, silent = true, desc = "Unstage diff hunk",
  })
  vim.keymap.set("x", "s", function() dispatch_selection(buffer, "s") end, {
    buffer = buffer, silent = true, desc = "Stage selected diff hunks",
  })
  vim.keymap.set("x", "u", function() dispatch_selection(buffer, "u") end, {
    buffer = buffer, silent = true, desc = "Unstage selected diff hunks",
  })
  visual_R(buffer)
end

attach_log = function(buffer)
  vim.keymap.set("n", "<CR>", function() dispatch_current(buffer, "commit.open") end, {
    buffer = buffer, silent = true, desc = "Open commit",
  })
  for _, key in ipairs({ "Ri", "Rf", "Ru", "Rp", "Rw", "Rm", "Rd" }) do
    vim.keymap.set("n", key, function() dispatch_current_key(buffer, key) end, {
      buffer = buffer, silent = true, desc = "CurrantGit rebase",
    })
  end
  -- An unfinished R prefix would fall back to Replace mode after
  -- 'timeoutlen' and fail with E21 on this read-only buffer.
  vim.keymap.set("n", "R", "<Nop>", { buffer = buffer, desc = "CurrantGit rebase keys (Ri Rf Ru Rp Rw Rm Rd)" })
  visual_R(buffer)
  vim.keymap.set("n", "r", function() dispatch_current(buffer, "surface.refresh") end, {
    buffer = buffer, silent = true, desc = "Refresh log",
  })
  vim.keymap.set("n", "g?", function() dispatch_current(buffer, "surface.help") end, {
    buffer = buffer, silent = true, desc = "Log help",
  })
  local group = vim.api.nvim_create_augroup("CurrantGitLog" .. buffer, { clear = true })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group, buffer = buffer,
    callback = function() update_discovery(buffer) end,
  })
  update_discovery(buffer)
end

attach_worktrees = function(buffer)
  local map = function(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = buffer, silent = true, desc = desc })
  end
  for _, key in ipairs({ "<CR>", "X", "cn" }) do
    map(key, function() dispatch_current_key(buffer, key) end, "CurrantGit")
  end
  map("r", function() dispatch_current(buffer, "surface.refresh") end, "Refresh worktrees")
  map("g?", function() dispatch_current(buffer, "surface.help") end, "Worktrees help")
  visual_R(buffer)
  local group = vim.api.nvim_create_augroup("CurrantGitWorktrees" .. buffer, { clear = true })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group, buffer = buffer,
    callback = function()
      local footer_start = vim.b[buffer].currantgit_footer_start
      if type(footer_start) == "number" and vim.api.nvim_win_get_cursor(0)[1] >= footer_start then return end
      update_discovery(buffer)
    end,
  })
end

attach_branches = function(buffer)
  local map = function(lhs, rhs, desc)
    vim.keymap.set("n", lhs, rhs, { buffer = buffer, silent = true, desc = desc })
  end
  for _, key in ipairs({ "<CR>", "coo", "X", "cb", "cw", "=" }) do
    map(key, function() dispatch_current_key(buffer, key) end, "CurrantGit")
  end
  map("r", function() dispatch_current(buffer, "surface.refresh") end, "Refresh branches")
  map("g?", function() dispatch_current(buffer, "surface.help") end, "Branches help")
  visual_R(buffer)
  local group = vim.api.nvim_create_augroup("CurrantGitBranches" .. buffer, { clear = true })
  local function follow()
    local footer_start = vim.b[buffer].currantgit_footer_start
    if type(footer_start) == "number" and vim.api.nvim_win_get_cursor(0)[1] >= footer_start then return end
    update_discovery(buffer)
  end
  vim.api.nvim_create_autocmd("CursorMoved", { group = group, buffer = buffer, callback = follow })
  follow_folds(buffer, group, follow)
end

-- Closed folds survive a re-render (docs/iterations/0044). A fold is
-- remembered by what it folds, never its line: a hunk by its text (hunk
-- IDs are positions, and staging one renumbers the rest), anything else by
-- item ID and the status section of its row (a file can be in two).
local function fold_key(item, section)
  if type(item) ~= "table" then return nil end
  if item.kind == "hunk" and type(item.patch) == "string" then
    local header = item.patch:sub(1, 2) == "@@" and 1 or item.patch:find("\n@@", 1, true)
    local body = header and item.patch:find("\n", header + 1, true)
    -- A combined (`@@@`) hunk's patch runs to the next header, so the last
    -- one also holds the diff's trailing blank line: without trimming it,
    -- its key would change when it becomes last.
    return table.concat({ "hunk", tostring(item.mode), tostring(item.path),
      ((body and item.patch:sub(body + 1) or item.patch):gsub("\n+$", "")) }, "\0")
  end
  -- Read back from a buffer variable, a gap in a list is vim.NIL.
  if type(item.id) ~= "string" then return nil end
  return item.id .. "\0" .. (type(section) == "string" and section or "")
end

-- The fold key of every row that has one. Two hunks with the same text
-- (one change made in two copies of a block) are told apart by their order;
-- every row of a hunk holds its own copy of it, so each key is computed once.
local function row_keys(buffer)
  local line_items = vim.b[buffer].currantgit_line_items or {}
  local sections = vim.b[buffer].currantgit_item_sections or {}
  local keys, hunk_keys, twins = {}, {}, {}
  -- Hunk IDs restart in each diff: two commits' diffs under status both
  -- have a.txt's diff:hunk:1, so a hunk is told apart by the row it is
  -- under too.
  local owner = 0
  for line = 1, vim.api.nvim_buf_line_count(buffer) do
    local item = line_items[line]
    if type(item) == "table" and item.kind == "hunk" then
      local identity = table.concat({ owner, tostring(item.mode), tostring(item.path), tostring(item.id) }, "\0")
      if hunk_keys[identity] == nil then
        local key = fold_key(item)
        if key then twins[key] = (twins[key] or 0) + 1 end
        hunk_keys[identity] = key and (key .. "\0" .. twins[key]) or false
      end
      keys[line] = hunk_keys[identity] or nil
    else
      if type(item) == "table" then owner = line end
      keys[line] = fold_key(item, sections[line])
    end
  end
  return keys
end

-- The depth of the fold that starts on `line`, or nil. A ">N" level starts
-- one; so does a plain level deeper than the line above it: a hunk's body
-- (level 2 under its ">1" @@ row) is a fold of its own with no marker.
-- Such a fold shares its row's item, so its key is told apart.
local function level_depth(level)
  if type(level) == "number" then return level end
  if type(level) == "string" then
    local value = tonumber(level:sub(2))
    if value and level:sub(1, 1) == "<" then return value - 1 end
    return value or tonumber(level) or 0
  end
  return 0
end

local function fold_start(fold_levels, rows, line)
  local level = fold_levels[line]
  if type(level) == "string" and level:sub(1, 1) == ">" then
    return tonumber(level:sub(2)), rows[line]
  end
  local depth = type(level) == "number" and level
    or type(level) == "string" and tonumber(level)
  if depth and depth > level_depth(fold_levels[line - 1]) and rows[line] then
    return depth, rows[line] .. "\0inner"
  end
end

-- Every fold start in `buffer`, by line: { depth, key }. Only a row's first
-- unmarked fold gets its key: should a level-0 row ever cut one item's rows
-- into pieces, each a fold of its own, only the first piece is remembered
-- rather than all of them under one key.
local function fold_starts(buffer, rows)
  local fold_levels = vim.b[buffer].currantgit_fold_levels or {}
  local starts, seen = {}, {}
  for line = 1, vim.api.nvim_buf_line_count(buffer) do
    local depth, key = fold_start(fold_levels, rows, line)
    local level = fold_levels[line]
    local inner = not (type(level) == "string" and level:sub(1, 1) == ">")
    if key and not (inner and seen[key]) then
      seen[key] = true
      starts[line] = { depth = depth, key = key }
    end
  end
  return starts
end

-- The keys of the closed folds in `window`, which shows `buffer`. A fold
-- closed inside another closed fold is hidden from foldclosed(), so each
-- closed fold is opened one level to look inside it, and closed again
-- afterwards, innermost first; the view is put back as it was.
local function closed_fold_keys(buffer, window)
  local keys = {}
  vim.api.nvim_win_call(window, function()
    if vim.wo.foldmethod ~= "expr" then return end
    local starts = fold_starts(buffer, row_keys(buffer))
    local view = vim.fn.winsaveview()
    local opened = {}
    local function scan(first, last)
      local line = first
      while line <= last do
        if vim.fn.foldclosed(line) == line then
          local fold_end = vim.fn.foldclosedend(line)
          if starts[line] then keys[starts[line].key] = true end
          if pcall(vim.cmd, line .. "foldopen") and vim.fn.foldclosed(line) ~= line then
            opened[#opened + 1] = line
            -- The fold's own first line is its row; look at what it holds.
            scan(line + 1, fold_end)
          end
          line = fold_end
        end
        line = line + 1
      end
    end
    scan(1, vim.api.nvim_buf_line_count(buffer))
    for index = #opened, 1, -1 do pcall(vim.cmd, opened[index] .. "foldclose") end
    vim.fn.winrestview(view)
  end)
  return keys
end

-- Closes again, in the current window, every fold that starts on a row
-- whose key was closed: innermost first, so an outer fold closes over it.
local function close_folds(buffer, keys)
  if not keys or next(keys) == nil then return end
  local starts = {}
  for line, start in pairs(fold_starts(buffer, row_keys(buffer))) do
    if start.depth and keys[start.key] then
      starts[#starts + 1] = { line = line, depth = start.depth }
    end
  end
  table.sort(starts, function(a, b) return a.depth > b.depth end)
  for _, start in ipairs(starts) do
    pcall(vim.cmd, start.line .. "foldclose")
  end
end

set_buffer = function(lines, items, title, line_items, root, fold_levels, highlights, mods, status_extra)
  local name = "currantgit://" .. title
  local buffer = vim.fn.bufnr(name)
  local reused_buffer = buffer >= 0 and vim.api.nvim_buf_is_valid(buffer)
  if not reused_buffer then
    buffer = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_name(buffer, name)
  end
  mods = mods or ""
  -- Mirrors fugitive's :Git: if this surface is already open in some
  -- window, focus that window instead of opening a duplicate view --
  -- checked before applying a split modifier, same priority fugitive
  -- gives window reuse over `:vertical`/`:horizontal`/etc (`:tab` still
  -- widens the search to every tab instead of skipping reuse).
  local existing_window
  if reused_buffer then
    if vim.api.nvim_win_get_buf(0) == buffer then
      -- Already in a window on it (it may be open in more than one):
      -- re-render here, not in whichever window bufwinid() finds first.
      existing_window = vim.api.nvim_get_current_win()
    elseif mods:find("tab", 1, true) then
      existing_window = vim.fn.win_findbuf(buffer)[1]
    else
      local window = vim.fn.bufwinid(buffer)
      existing_window = window ~= -1 and window or nil
    end
  end
  if existing_window then
    vim.api.nvim_set_current_tabpage(vim.api.nvim_win_get_tabpage(existing_window))
    vim.api.nvim_set_current_win(existing_window)
  elseif mods ~= "" or vim.b.currantgit_git_editor then
    -- Mirrors fugitive: `:vertical Git`/`:tab Git` open the surface in a
    -- split/tab the same way `:vertical edit`/`:tab edit` would. Only the
    -- top-level :Git command threads a `mods` argument down to here --
    -- internal navigation (refresh, stage, opening a diff from status, ...)
    -- always passes nothing, so it never triggers a split.
    -- A window editing a message for a running Git command keeps it:
    -- replacing that buffer would wipe it and end the edit early
    -- (docs/decisions/0015).
    vim.cmd(mods .. " split")
    vim.w.currantgit_split = true
  end
  local keeps_folds = title == "status" or title == "diff" or title == "branches"
  -- From this window if it shows the surface; otherwise from when it was
  -- last left (the BufLeave snapshot below). Lua-side: a key can hold a NUL,
  -- which a buffer variable cannot.
  local closed_folds, other_windows = nil, {}
  if keeps_folds and reused_buffer then
    closed_folds = vim.api.nvim_win_get_buf(0) == buffer and closed_fold_keys(buffer, 0)
      or state.closed_folds[buffer]
    -- Folds are per window: replacing the lines reopens them in every
    -- other window on this buffer too.
    for _, window in ipairs(vim.fn.win_findbuf(buffer)) do
      if window ~= vim.api.nvim_get_current_win() then other_windows[window] = closed_fold_keys(buffer, window) end
    end
  end
  remember_origin()
  vim.api.nvim_set_current_buf(buffer)
  map_quit(buffer)
  vim.bo[buffer].buftype = "nofile"
  vim.bo[buffer].bufhidden = "hide"
  vim.bo[buffer].modifiable = true
  vim.bo[buffer].filetype = title == "diff" and "diff" or "currantgit"
  set_modifiable(buffer, function()
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, lines)
  end)
  vim.bo[buffer].modifiable = false
  vim.bo[buffer].readonly = true
  vim.b[buffer].currantgit_items = items
  vim.b[buffer].currantgit_line_items = line_items or {}
  vim.b[buffer].currantgit_fold_levels = fold_levels or {}
  vim.b[buffer].currantgit_root = root
  vim.b[buffer].currantgit_title = title
  if title == "status" or title == "log" or title == "activity" or title == "branches" or title == "worktrees" then
    vim.b[buffer].currantgit_footer_start = #lines
  end
  if title == "status" then
    vim.b[buffer].currantgit_operation = status_extra and status_extra.parsed and status_extra.parsed.operation or nil
    vim.b[buffer].currantgit_status_highlights = highlights or {}
    apply_status_highlights(buffer, highlights)
    vim.b[buffer].currantgit_item_sections = (status_extra and status_extra.item_sections) or {}
    diff_syntax.clear(buffer)
    for _, region in ipairs((status_extra and status_extra.diff_regions) or {}) do
      diff_syntax.apply(buffer, region.start_row, region.lines, { path = region.path })
    end
    if status_extra and status_extra.parsed then
      vim.b[buffer].currantgit_status_parsed = status_extra.parsed
    end
    vim.b[buffer].currantgit_expanded = (status_extra and status_extra.expanded) or {}
  end
  if title == "branches" or title == "worktrees" then apply_status_highlights(buffer, highlights) end
  local expr_folds = title == "status" or title == "diff" or title == "activity" or title == "branches"
  vim.wo.foldmethod = expr_folds and "expr" or "manual"
  -- Activity rows are their own fold heading: an empty 'foldtext' shows the
  -- row itself (with highlights) instead of "+-- N lines".
  vim.wo.foldtext = title == "activity" and "" or "foldtext()"
  if expr_folds then
    vim.wo.foldexpr = "v:lua.require'currantgit'.foldexpr(v:lnum)"
    vim.wo.foldlevel = 99
    vim.wo.foldenable = true
  end
  if keeps_folds then
    close_folds(buffer, closed_folds)
    for window, keys in pairs(other_windows) do
      if vim.api.nvim_win_is_valid(window) and vim.api.nvim_win_get_buf(window) == buffer then
        vim.api.nvim_win_call(window, function()
          -- This window's folds were computed when the lines were
          -- replaced, from the old fold levels, and keep old closed flags:
          -- `:foldclose` would close stale folds, or none inside one
          -- closed over it. Recompute them all open (zX), as setting
          -- 'foldexpr' does in the current window.
          local view = vim.fn.winsaveview()
          if vim.wo.foldmethod == "expr" then
            vim.wo.foldlevel = 99
            vim.cmd("normal! zX")
          end
          close_folds(buffer, keys)
          vim.fn.winrestview(view)
        end)
      end
    end
    state.closed_folds[buffer] = nil
    vim.api.nvim_create_autocmd("BufLeave", {
      group = vim.api.nvim_create_augroup("CurrantGitFolds" .. buffer, { clear = true }),
      buffer = buffer,
      callback = function()
        state.closed_folds[buffer] = closed_fold_keys(buffer, 0)
      end,
    })
  end
  if title == "status" then
    attach_status(buffer)
  elseif title == "diff" then
    attach_diff(buffer)
  elseif title == "log" then
    attach_log(buffer)
  elseif title == "branches" then
    attach_branches(buffer)
  elseif title == "worktrees" then
    attach_worktrees(buffer)
  elseif title == "activity" then
    attach_activity(buffer)
  end
  return buffer
end

open_log = function(args, root, mods)
  local error_message
  if not root then root, error_message = repository_root() end
  if not root then
    vim.notify("CurrantGit: " .. error_message, vim.log.levels.ERROR)
    return
  end
  local log_args = vim.deepcopy(args or { "log" })
  local origin = vim.api.nvim_get_current_buf()
  local window = vim.api.nvim_get_current_win()
  local refreshing = vim.b[origin].currantgit_title == "log"
    and vim.b[origin].currantgit_root == root
    and vim.deep_equal(vim.b[origin].currantgit_log_args, log_args)
  local selected = refreshing and current_item(origin)
  local view = refreshing and vim.fn.winsaveview()
  state.log_request = state.log_request + 1
  local request = state.log_request
  execute(vim.list_extend({ git_command() }, git_log.arguments(log_args)), {
    cwd = root,
    text = false,
  }, function(result)
    schedule(function()
      if request ~= state.log_request or not vim.api.nvim_win_is_valid(window)
        or vim.api.nvim_get_current_win() ~= window
        or vim.api.nvim_win_get_buf(window) ~= origin then return end
      if result.code ~= 0 then
        vim.notify("CurrantGit: " .. (result.stderr or "git log failed"), vim.log.levels.ERROR)
        return
      end
      local items, parse_error = git_log.parse(result.stdout or "", root)
      if not items then
        vim.notify("CurrantGit: " .. parse_error, vim.log.levels.ERROR)
        return
      end
      local lines, line_items = git_log.render(items)
      navigation.update(0)
      local buffer = set_buffer(lines, items, "log", line_items, root, nil, nil, mods)
      vim.b.currantgit_log_args = log_args
      if view then
        if selected then
          for line, item in pairs(line_items) do
            if item.id == selected.id then
              view.topline = math.max(1, view.topline + line - view.lnum)
              view.lnum = line
              break
            end
          end
        end
        view.lnum = math.min(view.lnum, #lines)
        vim.fn.winrestview(view)
        navigation.update(0)
      else
        vim.api.nvim_win_set_cursor(0, { #items > 0 and 2 or 1, 0 })
        navigation.visit(0)
      end
      update_discovery(buffer)
    end)
  end)
end

-- A hunk is only safe to stage/unstage when the diff it came from is
-- actually a comparison against the live index: plain `git diff` (working
-- tree vs index) or plain `git diff --cached`/`--staged` (index vs HEAD).
-- `git diff <rev>`, `git diff <rev1> <rev2>`, or `git diff --cached <rev>`
-- compare against an arbitrary revision instead, and `git apply --cached`
-- on one of their hunks would mutate the index based on that unrelated
-- comparison rather than the change the user actually asked to stage. Any
-- argument beyond the bare `--cached`/`--staged` flag (or a trailing `--
-- <pathspec>`) disqualifies staging entirely; refusing is the safe default.
open_branches = function(root, mods)
  local error_message
  if not root then root, error_message = repository_root() end
  if not root then
    vim.notify("CurrantGit: " .. error_message, vim.log.levels.ERROR)
    return
  end
  local origin = vim.api.nvim_get_current_buf()
  local window = vim.api.nvim_get_current_win()
  local refreshing = vim.b[origin].currantgit_title == "branches" and vim.b[origin].currantgit_root == root
  local selected = refreshing and current_item(origin)
  local view = refreshing and vim.fn.winsaveview()
  state.branches_request = state.branches_request + 1
  local request = state.branches_request
  execute(vim.list_extend({ git_command() }, git_branches.arguments()), { cwd = root, text = true }, function(result)
    schedule(function()
      if request ~= state.branches_request or not vim.api.nvim_win_is_valid(window)
        or vim.api.nvim_get_current_win() ~= window
        or vim.api.nvim_win_get_buf(window) ~= origin then return end
      if result.code ~= 0 then
        vim.notify("CurrantGit: " .. (result.stderr or "git for-each-ref failed"), vim.log.levels.ERROR)
        return
      end
      local items, parse_error = git_branches.parse(result.stdout or "", root, vim.uv.fs_realpath(root) or root)
      if not items then
        vim.notify("CurrantGit: " .. parse_error, vim.log.levels.ERROR)
        return
      end
      local lines, line_items, fold_levels, highlights = git_branches.render(items, { show_counts = config.get().ui.show_counts })
      navigation.update(0)
      local buffer = set_buffer(lines, items, "branches", line_items, root, fold_levels, highlights, mods)
      if view then
        if selected then
          for line, item in pairs(line_items) do
            if item.id == selected.id then
              view.topline = math.max(1, view.topline + line - view.lnum)
              view.lnum = line
              break
            end
          end
        end
        view.lnum = math.min(view.lnum, #lines)
        vim.fn.winrestview(view)
        navigation.update(0)
      else
        local first = 1
        for line = 1, #lines do
          local item = line_items[line]
          if item and item.head then first = line break end
          if item and item.kind == "local-branch" and first == 1 then first = line end
        end
        vim.api.nvim_win_set_cursor(0, { first, 0 })
        navigation.visit(0)
      end
      update_discovery(buffer)
    end)
  end)
end

open_worktrees = function(root, mods)
  local error_message
  if not root then root, error_message = repository_root() end
  if not root then
    vim.notify("CurrantGit: " .. error_message, vim.log.levels.ERROR)
    return
  end
  local origin = vim.api.nvim_get_current_buf()
  local window = vim.api.nvim_get_current_win()
  local refreshing = vim.b[origin].currantgit_title == "worktrees" and vim.b[origin].currantgit_root == root
  local selected = refreshing and current_item(origin)
  local view = refreshing and vim.fn.winsaveview()
  state.worktrees_request = state.worktrees_request + 1
  local request = state.worktrees_request
  execute(vim.list_extend({ git_command() }, git_worktrees.arguments()), { cwd = root, text = true }, function(result)
    schedule(function()
      if request ~= state.worktrees_request or not vim.api.nvim_win_is_valid(window)
        or vim.api.nvim_get_current_win() ~= window
        or vim.api.nvim_win_get_buf(window) ~= origin then return end
      if result.code ~= 0 then
        vim.notify("CurrantGit: " .. (result.stderr or "git worktree list failed"), vim.log.levels.ERROR)
        return
      end
      local items = git_worktrees.parse(result.stdout or "", root, vim.uv.fs_realpath(root) or root)
      local lines, line_items, highlights = git_worktrees.render(items)
      navigation.update(0)
      local buffer = set_buffer(lines, items, "worktrees", line_items, root, nil, highlights, mods)
      local target
      for line, item in pairs(line_items) do
        if (selected and item.id == selected.id) or (not selected and item.current) then target = line end
      end
      if view then
        if target then
          view.topline = math.max(1, view.topline + target - view.lnum)
          view.lnum = target
        end
        view.lnum = math.min(view.lnum, #lines)
        vim.fn.winrestview(view)
        navigation.update(0)
      else
        vim.api.nvim_win_set_cursor(0, { target or 1, 0 })
        navigation.visit(0)
      end
      update_discovery(buffer)
    end)
  end)
end

local function classify_diff_mode(args)
  local before_pathspec = {}
  for _, arg in ipairs(args) do
    if arg == "--" then break end
    if arg ~= "diff" then before_pathspec[#before_pathspec + 1] = arg end
  end
  if #before_pathspec == 0 then
    return "working"
  end
  if #before_pathspec == 1 and (before_pathspec[1] == "--cached" or before_pathspec[1] == "--staged") then
    return "staged"
  end
  return "historical"
end

open_diff_args = function(args, root, mods)
  local error_message
  if not root then
    root, error_message = repository_root()
  end
  if not root then
    vim.notify("CurrantGit: " .. error_message, vim.log.levels.ERROR)
    return
  end
  execute(vim.list_extend({ git_command() }, args), {
    cwd = root,
    text = true,
  }, function(result)
    schedule(function()
      if result.code ~= 0 then
        vim.notify("CurrantGit: " .. (result.stderr or "git diff failed"), vim.log.levels.ERROR)
        return
      end
      local mode = classify_diff_mode(args)
      local path
      for index, arg in ipairs(args) do
        if arg == "--" then path = args[index + 1] end
      end
      -- `path` here is only a fallback for the (practically unreachable for
      -- real `git diff` output) case where a hunk has no preceding `diff
      -- --git` header at all -- see diff.lua. Strip CurrantGit's own
      -- `:(literal)` pathspec-magic prefix so that fallback, if it is ever
      -- actually used, still gets the real filename rather than the raw
      -- constructed pathspec.
      if path then
        path = path:gsub("^:%(literal%)", "")
      end
      local lines, fold_levels, line_items, hunks = diff.parse(result.stdout or "", { mode = mode, path = path })
      navigation.update(0)
      local buffer = set_buffer(lines, hunks, "diff", line_items, root, fold_levels, nil, mods)
      -- Our extmarks replace the regex `diff` syntax; keeping both would
      -- paint whole added/removed lines one colour over the tokens.
      vim.bo[buffer].syntax = "OFF"
      diff_syntax.clear(buffer)
      diff_syntax.apply(buffer, 0, lines, { path = path })
      vim.b.currantgit_diff_hunks = hunks
      vim.b.currantgit_diff_args = args
      navigation.visit(0)
    end)
  end)
end

open_diff = function(item, root)
  -- CurrantGit-constructed pathspec: guard against Git's default pathspec
  -- glob magic (gitglossary(7), PATHSPECS) so a literal filename containing
  -- `*`, `?`, or `[` cannot unexpectedly match unrelated files.
  open_diff_args({ "diff", "--", ":(literal)" .. item.path }, root)
end

-- Exactly the "unmerged" XY codes documented by `git help status` (Short
-- Format table). Do not approximate this with a character class: some real,
-- non-conflict codes (e.g. `AD`, staged-add then worktree-delete) are built
-- from the same D/A/U letters and would otherwise be misclassified.
local UNMERGED_STATUS_CODES = {
  DD = true, AU = true, UD = true, UA = true, DU = true, AA = true, UU = true,
}

-- Parses raw `git status` output into semantic data only (header, branch,
-- items grouped by section) -- no buffer lines/folds/highlights. Kept
-- separate from render_status_body() so toggling a single item's inline
-- diff (or re-showing already-expanded diffs after a refresh) can re-render
-- the body from the last real `git status` result without re-running it.
local function parse_status_fields(stdout)
  local items = {}
  local ui = config.get().ui
  local repository_name = vim.fn.fnamemodify(vim.fn.getcwd(), ":t")
  local header = ui.title and (ui.title .. "  " .. repository_name) or repository_name
  local branch = ""
  local sections = {
    staged = { label = "Staged changes", items = {} },
    unstaged = { label = "Unstaged changes", items = {} },
    untracked = { label = "Untracked files", items = {} },
    conflicts = { label = "Conflicts", items = {} },
  }

  -- `--porcelain=v1 -z` is used instead of the human `--short` format: NUL
  -- separates every field so paths are never truncated, unquoted paths with
  -- unicode/tab/space bytes come through raw, and rename/copy entries are an
  -- unambiguous `to\0from\0` pair instead of one string containing " -> "
  -- (see `git help status`, Porcelain Format Version 1).
  local fields = vim.split(stdout or "", "\0", { plain = true })
  local index = 1
  if fields[index] and vim.startswith(fields[index], "## ") then
    branch = fields[index]:sub(4)
    index = index + 1
  end

  while index <= #fields do
    local entry = fields[index]
    index = index + 1
    if entry ~= "" then
      local status = entry:sub(1, 2)
      local path = entry:sub(4)
      local old_path
      if status:sub(1, 1) == "R" or status:sub(1, 1) == "C"
        or status:sub(2, 2) == "R" or status:sub(2, 2) == "C" then
        old_path = fields[index]
        index = index + 1
      end
      local change_kind = (status:sub(1, 1) == "R" or status:sub(2, 2) == "R") and "renamed"
        or (status:sub(1, 1) == "C" or status:sub(2, 2) == "C") and "copied"
        or status:find("D", 1, true) and "deleted"
        or status:find("A", 1, true) and "added"
        or status:find("?", 1, true) and "untracked"
        or "modified"
      local is_untracked = status == "??"
      local is_conflict = UNMERGED_STATUS_CODES[status] == true
      local item = {
        id = (is_conflict and "conflict-file:" or "change:") .. path,
        kind = is_conflict and "conflict-file" or "change",
        change_kind = is_conflict and "conflict" or change_kind,
        path = path,
        old_path = old_path,
        status = status,
        capabilities = { "open", "diff", "stage" },
      }
      items[#items + 1] = item
      if is_conflict then
        sections.conflicts.items[#sections.conflicts.items + 1] = item
      elseif is_untracked then
        sections.untracked.items[#sections.untracked.items + 1] = item
      else
        if status:sub(1, 1) ~= " " then
          sections.staged.items[#sections.staged.items + 1] = item
        end
        if status:sub(2, 2) ~= " " then
          sections.unstaged.items[#sections.unstaged.items + 1] = item
        end
      end
    end
  end

  return header, branch, sections, items
end

-- A file with both staged and unstaged changes appears as two separate rows
-- (one per section) sharing the same item identity, so inline-diff
-- expansion is keyed by (section, path), not by path alone -- matching
-- docs/issues/0004's requirement that each row use its own section's
-- comparison.
local function status_expand_key(section_kind, path)
  return section_kind .. "\0" .. path
end

local function find_item_in_section(sections, section_kind, path)
  local section = sections[section_kind]
  if not section then return nil end
  for _, item in ipairs(section.items) do
    if item.path == path then return item end
  end
  return nil
end

-- Only staged/unstaged rows have a well-defined single comparison: staged
-- is index-vs-HEAD, unstaged is worktree-vs-index. Untracked/conflict items
-- are deliberately not offered inline diff (see docs/issues/0004).
local function fetch_item_diff(root, section_kind, item, callback)
  local args = section_kind == "staged"
    and { "diff", "--cached", "--", ":(literal)" .. item.path }
    or { "diff", "--", ":(literal)" .. item.path }
  local mode = section_kind == "staged" and "staged" or "working"
  execute(vim.list_extend({ git_command() }, args), {
    cwd = root,
    text = true,
  }, function(result)
    schedule(function()
      if result.code ~= 0 then
        callback(nil, result.stderr or "git diff failed")
        return
      end
      local diff_lines, diff_fold_levels, diff_line_items = diff.parse(result.stdout or "", { mode = mode, path = item.path })
      callback({ lines = diff_lines, fold_levels = diff_fold_levels, line_items = diff_line_items })
    end)
  end)
end

-- Offsets a diff.parse() fold-level value (relative to its own line 1) by
-- `depth`, so an embedded diff's own hunk folds nest correctly inside the
-- status buffer's existing section(level 1)/item(level 2) fold structure
-- instead of colliding with it. Verified against Neovim's foldexpr engine:
-- ">n"/"<n" are absolute levels, not relative increments (:help fold-expr).
local function offset_fold_level(level, depth)
  if type(level) == "number" then
    return level + depth
  end
  if type(level) == "string" then
    local marker, value = level:sub(1, 1), tonumber(level:sub(2))
    if value then
      return marker .. (value + depth)
    end
  end
  return level
end

-- Renders semantic status data (+ any expanded inline diffs) into buffer
-- lines/folds/highlights/line-items. Never runs Git -- callers that already
-- have `sections` (a fresh `git status`, or a cached one from
-- currantgit_status_parsed) can call this directly to re-render without a
-- round-trip, which is what makes toggling a single item's inline diff (or
-- restoring expansion state after a refresh) cheap.
-- A path as a status row shows it. Git allows a newline in a path, but a
-- buffer line cannot hold one, so it is shown as `\n`; the item keeps the
-- real path and every action uses that.
local function display_path(path)
  return (path:gsub("\n", "\\n"))
end

local function render_status_body(header, branch, sections, items, expanded, op, commit_sections, commit_expanded)
  local ui = config.get().ui
  local lines = { header }
  local line_items = {}
  local fold_levels = {}
  local section_nodes = {}
  local highlights = {}
  local item_sections = {}
  local diff_regions = {}
  local function highlight(line, start_col, end_col, group)
    highlights[#highlights + 1] = {
      line = line,
      start_col = start_col,
      end_col = end_col,
      group = group,
    }
  end

  if ui.show_branch then
    lines[#lines + 1] = "Branch: " .. (branch ~= "" and branch or "detached")
    highlight(#lines, 0, #lines[#lines], "CurrantGitBranch")
  end
  if op then
    lines[#lines + 1] = operation.describe(op)
    highlight(#lines, 0, #lines[#lines], "CurrantGitOperation")
    line_items[#lines] = vim.tbl_extend("force", { id = "operation:" .. op.kind, kind = "operation" }, op)
  end
  -- The rebase plan: Git's done steps (the last is where it stopped) and
  -- the rest of the todo, as one fold.
  local plan = op and op.plan
  if plan and #plan.done + #plan.todo > 0 then
    lines[#lines + 1] = ""
    fold_levels[#lines] = 0
    local node = {
      id = "status:section:rebase-plan",
      kind = "section",
      section_kind = "rebase-plan",
      label = "Rebase plan",
      count = #plan.done + #plan.todo,
      capabilities = { "collapse" },
    }
    section_nodes[#section_nodes + 1] = node
    lines[#lines + 1] = ui.show_counts and ("Rebase plan (%d done, %d to do)"):format(#plan.done, #plan.todo)
      or "Rebase plan"
    highlight(#lines, 0, #"Rebase plan", "CurrantGitHeading")
    if ui.show_counts then highlight(#lines, #"Rebase plan ", #lines[#lines], "CurrantGitCount") end
    line_items[#lines] = node
    fold_levels[#lines] = ">1"
    local function step_row(step, state, index)
      local label = ({ done = "done", here = "here", todo = "    " })[state]
      local text = step.commit
        and table.concat(vim.tbl_filter(function(part) return part ~= "" end, {
          step.command, step.option or "", step.commit:sub(1, 7), step.subject or "",
        }), " ")
        or vim.trim(step.command .. " " .. step.text)
      lines[#lines + 1] = "  " .. label .. "  " .. text:gsub("%c", " ")
      highlight(#lines, 2, 6, state == "here" and "CurrantGitOperation" or "Comment")
      highlight(#lines, 8, 8 + #step.command, "CurrantGitCount")
      if step.commit then
        local at = 8 + #step.command + 1 + (step.option and #step.option + 1 or 0)
        -- A hand-edited todo may abbreviate below 7: an extmark past the
        -- end of the line is an error.
        highlight(#lines, at, at + math.min(#step.commit, 7), "CurrantGitBlameHash")
      end
      line_items[#lines] = vim.tbl_extend("force", step, {
        id = ("rebase:%s:%d:%s"):format(state == "todo" and "todo" or "done", index, step.commit or step.command),
        kind = "rebase-step",
        state = state,
      })
      fold_levels[#lines] = 1
    end
    for index, step in ipairs(plan.done) do step_row(step, index == #plan.done and "here" or "done", index) end
    for index, step in ipairs(plan.todo) do step_row(step, "todo", index) end
    lines[#lines + 1] = ""
    fold_levels[#lines] = "<1"
  end
  highlight(1, 0, #header, "CurrantGitRepository")
  -- Fugitive's status buffer omits a section entirely when it's empty
  -- (`s:AddSection`/`s:AddDiffSection` both early-return on an empty list),
  -- rather than announcing a zero count. A clean repo gets the same
  -- treatment here: no "Changes (0)" heading and no "clean" placeholder,
  -- just the repository/branch header.
  if #items > 0 then
    lines[#lines + 1] = ""
    lines[#lines + 1] = ui.show_counts and string.format("Changes (%d)", #items) or "Changes"
    highlight(#lines, 0, #lines[#lines], "CurrantGitHeading")
    local count_start = lines[#lines]:find("(", 1, true)
    if count_start then highlight(#lines, count_start - 1, #lines[#lines], "CurrantGitCount") end
    fold_levels[#lines] = 0
    local section_order = { "staged", "unstaged", "untracked", "conflicts" }
    for _, section_kind in ipairs(section_order) do
      local section = sections[section_kind]
      if #section.items > 0 then
        local node = {
          id = "status:section:" .. section_kind,
          kind = "section",
          section_kind = section_kind,
          label = section.label,
          count = #section.items,
          children = section.items,
          capabilities = { "collapse" },
        }
        section_nodes[#section_nodes + 1] = node
        lines[#lines + 1] = ui.show_counts and string.format("%s (%d)", section.label, #section.items)
          or section.label
        highlight(#lines, 0, #lines[#lines], "CurrantGitHeading")
        local section_count_start = lines[#lines]:find("(", 1, true)
        if section_count_start then highlight(#lines, section_count_start - 1, #lines[#lines], "CurrantGitCount") end
        line_items[#lines] = node
        fold_levels[#lines] = ">1"
        for _, item in ipairs(section.items) do
          local label = display_path(item.old_path and (item.old_path .. " -> " .. item.path) or item.path)
          local marker = ui.icons[item.change_kind] or item.status
          local note = item.kind == "conflict-file" and conflict.describe(item)
          lines[#lines + 1] = string.format("%s %s", marker, label) .. (note and "  " .. note or "")
          local marker_group = ({
            added = "CurrantGitStatusAdded",
            deleted = "CurrantGitStatusDeleted",
            modified = "CurrantGitStatusModified",
            renamed = "CurrantGitStatusRenamed",
            copied = "CurrantGitStatusRenamed",
            untracked = "CurrantGitStatusUntracked",
            conflict = "CurrantGitStatusDeleted",
          })[item.change_kind] or "CurrantGitStatusModified"
          highlight(#lines, 0, #marker, marker_group)
          highlight(#lines, #marker + 1, #marker + 1 + #label, "CurrantGitPath")
          if note then highlight(#lines, #lines[#lines] - #note, #lines[#lines], "CurrantGitCount") end
          line_items[#lines] = item
          item_sections[#lines] = section_kind
          local expansion = expanded and expanded[status_expand_key(section_kind, item.path)]
          if expansion then
            -- ">2" (not plain 2, which every other item row still uses):
            -- an explicit fold-start makes this row + its diff an
            -- independently closeable fold nested in the section's fold,
            -- instead of merging into the flat run of sibling item rows.
            fold_levels[#lines] = ">2"
            local offset = #lines
            diff_regions[#diff_regions + 1] = { start_row = offset, lines = expansion.lines, path = item.path }
            for diff_line, text in ipairs(expansion.lines) do
              lines[offset + diff_line] = text
              -- A diff header line has no level of its own; inside the file's
              -- fold it is level 2, not 0, which would end the file's and
              -- the section's folds (read back from b:, a gap is vim.NIL).
              local level = expansion.fold_levels[diff_line]
              if level == nil or level == vim.NIL then level = 0 end
              fold_levels[offset + diff_line] = offset_fold_level(level, 2)
              local diff_item = expansion.line_items[diff_line]
              if diff_item then
                line_items[offset + diff_line] = diff_item
                item_sections[offset + diff_line] = section_kind
              end
            end
            -- End this file's fold with its diff: the next row is level 2
            -- too and would otherwise join it.
            if #expansion.lines > 0 then fold_levels[offset + #expansion.lines] = "<2" end
          else
            fold_levels[#lines] = 2
          end
        end
      end
    end
    lines[#lines + 1] = ""
    fold_levels[#lines] = "<1"
  end
  -- Fugitive's Unpushed/Unpulled sections (lua/currantgit/tracking.lua):
  -- commit rows, one fold per section.
  for _, commits in ipairs(commit_sections or {}) do
    if #lines > 0 and lines[#lines] ~= "" then
      lines[#lines + 1] = ""
      fold_levels[#lines] = 0
    end
    local node = {
      id = commits.id,
      kind = "section",
      section_kind = commits.kind,
      label = commits.label,
      count = #commits.items,
      capabilities = { "collapse" },
    }
    section_nodes[#section_nodes + 1] = node
    local count = tostring(#commits.items) .. (commits.overflow and "+" or "")
    lines[#lines + 1] = ui.show_counts and ("%s (%s)"):format(commits.label, count) or commits.label
    highlight(#lines, 0, #commits.label, "CurrantGitHeading")
    if ui.show_counts then highlight(#lines, #commits.label + 1, #lines[#lines], "CurrantGitCount") end
    line_items[#lines] = node
    fold_levels[#lines] = ">1"
    for _, item in ipairs(commits.items) do
      lines[#lines + 1] = item.commit:sub(1, 7) .. " " .. item.subject:gsub("%c", " ")
      highlight(#lines, 0, 7, "CurrantGitBlameHash")
      line_items[#lines] = item
      item_sections[#lines] = commits.id
      -- `=` shows the commit's diff under its row, as its own fold.
      local expansion = commit_expanded and commit_expanded[commits.id .. "\0" .. item.commit]
      if expansion and #expansion.lines > 0 then
        fold_levels[#lines] = ">2"
        local offset = #lines
        diff_regions[#diff_regions + 1] = { start_row = offset, lines = expansion.lines }
        for diff_line, text in ipairs(expansion.lines) do
          lines[offset + diff_line] = text
          local level = expansion.fold_levels[diff_line]
          if level == nil or level == vim.NIL then level = 0 end
          fold_levels[offset + diff_line] = offset_fold_level(level, 2)
          local diff_item = expansion.line_items[diff_line]
          if diff_item and diff_item ~= vim.NIL then
            line_items[offset + diff_line] = diff_item
            item_sections[offset + diff_line] = commits.id
          end
        end
        fold_levels[offset + #expansion.lines] = "<2"
      else
        fold_levels[#lines] = 1
      end
    end
    -- Without a count there is no "256+" to say the list is cut short.
    if commits.overflow and not ui.show_counts then
      lines[#lines + 1] = "  (more not shown)"
      highlight(#lines, 0, #lines[#lines], "CurrantGitCount")
      fold_levels[#lines] = 1
    end
    lines[#lines + 1] = ""
    fold_levels[#lines] = "<1"
  end
  lines[#lines + 1] = ""
  fold_levels[#lines] = 0
  return lines, line_items, fold_levels, section_nodes, highlights, item_sections, diff_regions
end

-- Which section (staged/unstaged/untracked/conflicts) the row under the
-- cursor belongs to. A file with both staged and unstaged changes renders
-- as two separate rows sharing one item identity, so this -- not the item
-- itself -- is what disambiguates which comparison a `=` press means.
local function current_item_section(buffer)
  local window = surface_window(buffer)
  if window == -1 then
    return nil
  end
  local line = cursor_row(window, buffer)
  local item_sections = vim.b[buffer].currantgit_item_sections
  return line and item_sections and item_sections[line]
end

-- Re-renders the status body from the last real `git status` result
-- (currantgit_status_parsed) plus the current expansion state, without
-- re-running Git. Used after toggling a single item's inline diff, where
-- the file list itself hasn't changed. Cursor/view are preserved: expanding
-- or collapsing only ever inserts/removes lines *after* the toggled row, so
-- the row the cursor was on keeps the same line number; the clamp below
-- only matters if the toggle happened to be the last row and the buffer
-- shrank out from under the cursor.
local function rerender_status(buffer)
  local parsed = vim.b[buffer].currantgit_status_parsed
  if not parsed then
    return
  end
  -- Bumping here (not just at fetch-kickoff in toggle_item_diff) means ANY
  -- render -- a different toggle, or a full refresh landing via
  -- open_status -- invalidates whatever single-item fetches were still in
  -- flight when it started, not just the one that triggered this render.
  vim.b[buffer].currantgit_status_generation = (vim.b[buffer].currantgit_status_generation or 0) + 1
  local expanded = vim.b[buffer].currantgit_expanded or {}
  local window = surface_window(buffer)
  local cursor = window ~= -1 and vim.api.nvim_win_get_cursor(window)
  local lines, line_items, fold_levels, section_nodes, highlights, item_sections, diff_regions =
    render_status_body(parsed.header, parsed.branch, parsed.sections, parsed.items, expanded, parsed.operation,
      parsed.commit_sections, state.commit_expanded[parsed.root])
  set_buffer(lines, parsed.items, "status", line_items, parsed.root, fold_levels, highlights, nil, {
    item_sections = item_sections,
    diff_regions = diff_regions,
    expanded = expanded,
    parsed = parsed,
  })
  vim.b[buffer].currantgit_sections = section_nodes
  if window ~= -1 and cursor then
    local line_count = vim.api.nvim_buf_line_count(buffer)
    local line = math.min(cursor[1], line_count)
    local text = vim.api.nvim_buf_get_lines(buffer, line - 1, line, false)[1] or ""
    local column = math.min(cursor[2], math.max(#text - 1, 0))
    pcall(vim.api.nvim_win_set_cursor, window, { line, column })
  end
end

-- Toggles inline diff display for one (section, item) pair. Collapsing is
-- synchronous (just drops the cached diff and re-renders); expanding fetches
-- the diff first and only re-renders on success, so a failed `git diff`
-- leaves the status projection and repository untouched, per
-- docs/issues/0004's safety boundary. `generation` guards against a
-- slow-to-arrive expand response being applied after a newer render (a
-- refresh, or a different toggle) has already superseded it.
-- `=` on a status commit row: the commit's diff (against its first parent
-- for a merge) under the row. Historical hunks: nothing in it stages.
local function toggle_commit_diff(buffer, section_id, item)
  local parsed = vim.b[buffer].currantgit_status_parsed
  if not parsed or type(section_id) ~= "string" then return end
  local root = parsed.root
  local key = section_id .. "\0" .. item.commit
  local expanded = state.commit_expanded[root] or {}
  state.commit_expanded[root] = expanded
  if expanded[key] then
    expanded[key] = nil
    rerender_status(buffer)
    return
  end
  local generation = vim.b[buffer].currantgit_status_generation or 0
  execute({ git_command(), "show", "--format=", "--patch", "--no-color", "--no-ext-diff",
    "--diff-merges=first-parent", item.commit, "--" }, { cwd = root, text = true }, function(result)
    schedule(function()
      if result.code ~= 0 then
        vim.notify("CurrantGit: " .. vim.trim(result.stderr or "git show failed"), vim.log.levels.WARN)
        return
      end
      if not vim.api.nvim_buf_is_valid(buffer)
        or (vim.b[buffer].currantgit_status_generation or 0) ~= generation then return end
      local diff_lines, diff_fold_levels, diff_line_items = diff.parse(result.stdout or "", { mode = "historical" })
      if #diff_lines == 0 or (#diff_lines == 1 and diff_lines[1] == "") then
        vim.notify("CurrantGit: " .. item.commit:sub(1, 7) .. " changes no files")
        return
      end
      expanded[key] = { lines = diff_lines, fold_levels = diff_fold_levels, line_items = diff_line_items }
      rerender_status(buffer)
    end)
  end)
end

-- Fugitive's gp/gP: the [count]th commit row (default the first) of the
-- first Unpushed/Unpulled section, its fold opened.
jump_to_commits = function(buffer, kind, count)
  local line_items = vim.b[buffer].currantgit_line_items or {}
  local item_sections = vim.b[buffer].currantgit_item_sections or {}
  local heading
  for line = 1, vim.api.nvim_buf_line_count(buffer) do
    local item = line_items[line]
    if type(item) == "table" and item.kind == "section" and item.section_kind == kind then
      heading = line
      break
    end
  end
  if not heading then
    vim.notify("CurrantGit: no " .. (kind == "unpushed" and "Unpushed" or "Unpulled") .. " section")
    return
  end
  local section_id = line_items[heading].id
  local rows = {}
  for line = heading + 1, vim.api.nvim_buf_line_count(buffer) do
    local item = line_items[line]
    if item_sections[line] ~= section_id then break end
    if type(item) == "table" and item.kind == "commit" then rows[#rows + 1] = line end
  end
  local target = rows[math.min(math.max(count, 1), #rows)] or heading
  vim.cmd("normal! m'")
  vim.api.nvim_win_set_cursor(0, { target, 0 })
  vim.cmd("normal! zv")
end

local function toggle_item_diff(buffer, section_kind, item)
  local key = status_expand_key(section_kind, item.path)
  local expanded = vim.b[buffer].currantgit_expanded or {}
  if expanded[key] then
    expanded[key] = nil
    vim.b[buffer].currantgit_expanded = expanded
    rerender_status(buffer)
    return
  end
  local parsed = vim.b[buffer].currantgit_status_parsed
  if not parsed then
    return
  end
  local generation = vim.b[buffer].currantgit_status_generation or 0
  fetch_item_diff(parsed.root, section_kind, item, function(result, fetch_error)
    if not vim.api.nvim_buf_is_valid(buffer) or vim.b[buffer].currantgit_status_generation ~= generation then
      return
    end
    if not result then
      vim.notify("CurrantGit: " .. (fetch_error or "git diff failed"), vim.log.levels.ERROR)
      return
    end
    local current_expanded = vim.b[buffer].currantgit_expanded or {}
    current_expanded[key] = result
    vim.b[buffer].currantgit_expanded = current_expanded
    rerender_status(buffer)
  end)
end

-- Re-fetches the diff for every previously-expanded item that still exists
-- in the freshly parsed `sections` (docs/issues/0004: "should survive a
-- refresh when the corresponding change still exists"), refetching rather
-- than reusing stale cached content since a refresh commonly follows the
-- very stage/unstage/discard action that changed what that diff shows.
-- Items whose change vanished are silently dropped. `done` fires once with
-- the resulting expansion table (possibly empty) after every fetch settles.
local function refresh_expanded_diffs(root, sections, previous_expanded, done)
  local pending = {}
  for key in pairs(previous_expanded or {}) do
    -- `%z` (not a literal \0) matches the embedded NUL byte: LuaJIT/Lua 5.1
    -- pattern parsing truncates a pattern string at a literal embedded \0,
    -- even though the *subject* string handles embedded NULs fine -- `%z`
    -- is the documented Lua 5.1 escape for matching one within a pattern.
    -- Verified empirically: `key:match("^(.-)\0(.*)$")` silently returns
    -- ("", nil) instead of splitting on the NUL.
    local section_kind, path = key:match("^(.-)%z(.*)$")
    local item = find_item_in_section(sections, section_kind, path)
    if item then
      pending[#pending + 1] = { key = key, section_kind = section_kind, item = item }
    end
  end
  if #pending == 0 then
    done({})
    return
  end
  local expanded = {}
  local remaining = #pending
  for _, entry in ipairs(pending) do
    fetch_item_diff(root, entry.section_kind, entry.item, function(result)
      if result then
        expanded[entry.key] = result
      end
      remaining = remaining - 1
      if remaining == 0 then
        done(expanded)
      end
    end)
  end
end

-- The repository's git dir, looked up once per root. A linked worktree has
-- its own (where its MERGE_HEAD and rebase state live).
-- Fills `op.names` with a ref name for each commit operation.named lists
-- (operation.ref_name), then calls back with op. A failed lookup only costs
-- the name: the header falls back to the short SHA.
name_operation = function(root, op, callback)
  if not op then
    callback(nil)
    return
  end
  op.names = {}
  local fields = {}
  for field, sha in pairs(operation.named(op)) do
    if sha then fields[#fields + 1] = { field, sha } end
  end
  -- A rebase plan is parsed again with Git's comment string: core.commentChar
  -- and core.commentString are one setting, the last one set wins, and
  -- "auto" leaves the todo's "#".
  local function with_comment(done)
    if not op.plan then
      done()
      return
    end
    execute({ git_command(), "config", "--get-regexp", "^core\\.comment(char|string)$" }, { cwd = root, text = true },
      function(result)
        schedule(function()
          local comment
          for line in (result.stdout or ""):gmatch("[^\n]+") do comment = line:match("^%S+ (.*)$") or "" end
          if comment and comment ~= "auto" and comment ~= "" then op.plan = operation.reparse(op.plan, comment) end
          done()
        end)
      end)
  end
  local function next_name(index)
    if index > #fields then
      with_comment(function() callback(op) end)
      return
    end
    local field, sha = fields[index][1], fields[index][2]
    execute({ git_command(), "for-each-ref", "--points-at=" .. sha, "--format=%(refname) %(refname:short)",
      "refs/heads", "refs/remotes", "refs/tags" }, { cwd = root, text = true }, function(result)
      schedule(function()
        if result.code == 0 then op.names[field] = operation.ref_name(result.stdout) end
        next_name(index + 1)
      end)
    end)
  end
  next_name(1)
end

with_git_dir = function(root, callback)
  if state.git_dirs[root] then
    callback(state.git_dirs[root])
    return
  end
  execute({ git_command(), "rev-parse", "--absolute-git-dir" }, { cwd = root, text = true }, function(result)
    schedule(function()
      local git_dir = result.code == 0 and vim.trim(result.stdout or "") or nil
      if git_dir and git_dir ~= "" then state.git_dirs[root] = git_dir end
      callback(state.git_dirs[root])
    end)
  end)
end

-- The commits for Fugitive's Unpushed/Unpulled sections. Only on a
-- branch; a ref Git cannot resolve, or a log that fails (an unborn HEAD),
-- just has no section.
local function load_commit_sections(root, callback)
  local function git(args, done)
    execute(vim.list_extend({ git_command() }, args), { cwd = root, text = true }, function(result)
      schedule(function() done(result) end)
    end)
  end
  local function resolve(expression, done)
    git({ "rev-parse", "--symbolic-full-name", expression }, function(result)
      local ref = vim.trim(result.stdout or "")
      done(result.code == 0 and ref:match("^refs/[^\n]+$") and ref or nil)
    end)
  end
  -- for-each-ref always succeeds, so a repository without an upstream
  -- logs no failed command on every render. %(upstream)/%(push) are empty
  -- exactly when @{upstream}/@{push} cannot resolve (checked on 2.50.1);
  -- rev-parse stays the authority for the rest. No `*` row: detached or
  -- unborn HEAD, no sections.
  git({ "for-each-ref", "--format=%(HEAD)%00%(upstream)%00%(push)", "refs/heads" }, function(heads)
    local configured
    for line in (heads.code == 0 and heads.stdout or ""):gmatch("[^\n]+") do
      local current, upstream_name, push_name = line:match("^(.)%z([^%z]*)%z([^%z]*)$")
      if current == "*" then configured = { upstream = upstream_name ~= "", push = push_name ~= "" } end
    end
    if not configured then
      callback({})
      return
    end
    local function maybe_resolve(wanted, expression, done)
      if wanted then resolve(expression, done) else done(nil) end
    end
    maybe_resolve(configured.upstream, "@{upstream}", function(upstream)
      maybe_resolve(configured.push, "@{push}", function(push)
        local function collect(has_remotes)
          local ranges = tracking.ranges(upstream, push, has_remotes)
          local found = {}
          local function next_range(index)
            local range = ranges[index]
            if not range then
              callback(found)
              return
            end
            git(tracking.command(range), function(result)
              local commits = result.code == 0 and tracking.section(range, result.stdout, root)
              if commits then found[#found + 1] = commits end
              next_range(index + 1)
            end)
          end
          next_range(1)
        end
        if upstream or push then
          collect(false)
          return
        end
        git({ "remote" }, function(result)
          collect(result.code == 0 and vim.trim(result.stdout or "") ~= "")
        end)
      end)
    end)
  end)
end

open_status = function(root, mods)
  local error_message
  if not root then
    root, error_message = repository_root()
  end
  if not root then
    vim.notify("CurrantGit: " .. error_message, vim.log.levels.ERROR)
    return
  end

  state.status_request = state.status_request + 1
  local request = state.status_request
  -- Captured before Git runs, so a write that lands while this request is in
  -- flight still leaves the rendered status stale.
  local seen_tick = state.change_tick
  state.status_pending_tick = seen_tick

  execute({ git_command(), "status", "--porcelain=v1", "-z", "--branch" }, {
    cwd = root,
    text = true,
  }, function(result)
    schedule(function()
      if request ~= state.status_request then return end
      if result.code ~= 0 then
        state.status_pending_tick = nil
        vim.notify("CurrantGit: " .. (result.stderr or "git status failed"), vim.log.levels.ERROR)
        return
      end
      local header, branch, sections, items = parse_status_fields(result.stdout or "")
      local previous_buffer = vim.fn.bufnr("currantgit://status")
      local previous_expanded = (previous_buffer >= 0 and vim.api.nvim_buf_is_valid(previous_buffer))
        and vim.b[previous_buffer].currantgit_expanded or nil
      refresh_expanded_diffs(root, sections, previous_expanded, function(expanded)
        if request ~= state.status_request then return end
        conflict.annotate(root, sections.conflicts.items, function()
          if request ~= state.status_request then return end
          with_git_dir(root, function(git_dir)
          if request ~= state.status_request then return end
          name_operation(root, operation.read(git_dir), function(op)
          if request ~= state.status_request then return end
          load_commit_sections(root, function(commit_sections)
          if request ~= state.status_request then return end
          local lines, line_items, fold_levels, section_nodes, highlights, item_sections, diff_regions =
            render_status_body(header, branch, sections, items, expanded, op, commit_sections,
              state.commit_expanded[root])
          local buffer = set_buffer(lines, items, "status", line_items, root, fold_levels, highlights, mods, {
            item_sections = item_sections,
            diff_regions = diff_regions,
            expanded = expanded,
            parsed = { header = header, branch = branch, sections = sections, items = items, root = root, operation = op,
              commit_sections = commit_sections },
          })
          -- Invalidate any single-item expand fetch still in flight from
          -- before this refresh landed -- see rerender_status's comment.
          vim.b[buffer].currantgit_status_generation = (vim.b[buffer].currantgit_status_generation or 0) + 1
          vim.b[buffer].currantgit_status_tick = seen_tick
          state.status_pending_tick = nil
          vim.b.currantgit_sections = section_nodes
          end)
          end)
          end)
        end)
      end)
    end)
  end)
end

-- Status freshness, after fugitive: writing a file inside the repository,
-- running a shell command, or Neovim regaining focus marks the status stale,
-- and the status buffer reloads the next time it is entered (or at once, if
-- it is the current buffer). Entering an unchanged status runs nothing.
mark_changed = function(root)
  state.change_tick = state.change_tick + 1
  if root then
    state.changed_at[root] = state.change_tick
  else
    state.changed_everywhere_at = state.change_tick
  end
end

local function status_is_stale(buffer)
  local root = vim.b[buffer].currantgit_root
  if vim.b[buffer].currantgit_title ~= "status" or not root then return false end
  local changed = math.max(state.changed_everywhere_at, state.changed_at[root] or 0)
  local seen = math.max(vim.b[buffer].currantgit_status_tick or 0, state.status_pending_tick or 0)
  return changed > seen
end

refresh_current_status_if_stale = function()
  local buffer = vim.api.nvim_get_current_buf()
  if not status_is_stale(buffer) then return end
  -- Deferred so a render that is itself entering the buffer finishes (and
  -- records its tick) first. Only in normal mode: a re-render would drop a
  -- visual selection; the status stays stale and refreshes on the next enter.
  vim.schedule(function()
    if vim.api.nvim_get_current_buf() == buffer and status_is_stale(buffer)
      and vim.api.nvim_get_mode().mode == "n" then
      open_status(vim.b[buffer].currantgit_root)
    end
  end)
end

local function inside(path, root)
  local real_path, real_root = path and vim.uv.fs_realpath(path), vim.uv.fs_realpath(root)
  return real_path ~= nil and real_root ~= nil
    and (real_path .. "/"):sub(1, #real_root + 1) == real_root .. "/"
end

local function watch_status_freshness()
  local group = vim.api.nvim_create_augroup("CurrantGitStatusFreshness", { clear = true })
  vim.api.nvim_create_autocmd("BufWritePost", {
    group = group,
    callback = function(args)
      local status = vim.fn.bufnr("currantgit://status")
      local root = status >= 0 and vim.api.nvim_buf_is_valid(status) and vim.b[status].currantgit_root
      local path = vim.api.nvim_buf_get_name(args.buf)
      -- Git's own files (COMMIT_EDITMSG, the rebase todo) are written while
      -- a Git command is still running; that command refreshes when it ends.
      if root and inside(path, root) and not inside(path, vim.fs.joinpath(root, ".git")) then
        mark_changed(root)
      end
    end,
  })
  vim.api.nvim_create_autocmd({ "FocusGained", "ShellCmdPost", "ShellFilterPost" }, {
    group = group,
    callback = function()
      mark_changed(nil)
      refresh_current_status_if_stale()
    end,
  })
  vim.api.nvim_create_autocmd({ "BufEnter", "TabEnter" }, {
    group = group,
    callback = refresh_current_status_if_stale,
  })
end

local function run_git(args, mods)
  local root, error_message = repository_root()
  if not root then
    vim.notify("CurrantGit: " .. error_message, vim.log.levels.ERROR)
    return
  end

  execute(vim.list_extend({ git_command() }, args), {
    cwd = root,
    text = true,
  }, function(result)
    schedule(function()
      mark_changed(root)
      local output = result.stdout or ""
      if result.code ~= 0 then
        output = (result.stderr or "git command failed") .. "\n" .. output
      end
      set_buffer(vim.split(vim.trim(output), "\n", { plain = true }), {}, "command", nil, nil, nil, nil, mods)
    end)
  end)
end

local function toggle_activity_output(buffer, item)
  local window = vim.fn.bufwinid(buffer)
  if window == -1 then return end
  local line = vim.api.nvim_win_get_cursor(window)[1]
  if not item.has_output or vim.fn.foldlevel(line) == 0 then return end
  local open = vim.b[buffer].currantgit_activity_open or {}
  vim.api.nvim_win_call(window, function()
    if vim.fn.foldclosed(line) ~= -1 then
      vim.cmd(line .. "foldopen")
      open[item.id] = true
    else
      vim.cmd(line .. "foldclose")
      open[item.id] = false
    end
  end)
  vim.b[buffer].currantgit_activity_open = open
end

attach_activity = function(buffer)
  local map = function(lhs, id, desc)
    vim.keymap.set("n", lhs, function() dispatch_current(buffer, id) end, {
      buffer = buffer, silent = true, desc = desc,
    })
  end
  map("<CR>", "activity.toggle_output", "Toggle command output")
  map("=", "activity.toggle_output", "Toggle command output")
  map("r", "surface.refresh", "Refresh activity")
  map("g?", "surface.help", "Activity help")
  visual_R(buffer)
  local group = vim.api.nvim_create_augroup("CurrantGitActivity" .. buffer, { clear = true })
  vim.api.nvim_create_autocmd("CursorMoved", {
    group = group, buffer = buffer,
    callback = function() update_discovery(buffer) end,
  })
end

open_activity = function()
  local existing = vim.fn.bufnr("currantgit://activity")
  local open = existing >= 0 and vim.b[existing].currantgit_activity_open or {}
  local lines, fold_levels, line_items, highlights, folds = activity.render(state.command_log, open)
  navigation.update(0)
  local buffer = set_buffer(lines, {}, "activity", line_items, vim.fn.getcwd(), fold_levels)
  vim.b[buffer].currantgit_command_log = state.command_log
  vim.b[buffer].currantgit_activity_open = open
  apply_status_highlights(buffer, highlights)
  vim.wo.foldlevel = 0
  for _, fold in ipairs(folds) do
    if fold.open then vim.cmd(fold.line .. "foldopen") end
  end
  update_discovery(buffer)
  navigation.visit(0)
end

function M.git(args, mods)
  if #args == 0 or args[1] == "status" then
    open_status(nil, mods)
  elseif args[1] == "diff" then
    open_diff_args(args, nil, mods)
  elseif args[1] == "blame" then
    local blamed_source = vim.b.currantgit_blame_source
    local path = args[2] or (blamed_source and vim.api.nvim_buf_is_valid(blamed_source)
      and vim.fn.fnamemodify(vim.api.nvim_buf_get_name(blamed_source), ":~:.")) or vim.fn.expand("%:~:.")
    if path == "" or vim.bo.filetype == "currantgit" then
      vim.notify("CurrantGit: :Git blame needs a file path from a source buffer", vim.log.levels.WARN)
      return
    end
    open_blame(path)
  elseif args[1] == "log" and git_log.arguments(args) then
    open_log(args, nil, mods)
  elseif args[1] == "branch" and #args == 1 then
    open_branches(nil, mods)
  elseif args[1] == "worktree" and #args == 1 then
    open_worktrees(nil, mods)
  else
    run_git(args, mods)
  end
end

function M.command_log()
  return vim.deepcopy(state.command_log)
end

function M.rpc(options)
  return rpc.new(options)
end

function M.setup(opts)
  state.opts = config.setup(opts)
  define_highlights()
  if state.configured then
    return M
  end

  actions.register({
    id = "surface.refresh",
    label = "refresh",
    key = "r",
    run = function(context)
      context.refresh()
      return true
    end,
  })
  -- The operation in progress (lua/currantgit/operation.lua): fugitive's
  -- rebase keys, extended to merge, cherry-pick and revert. Merge has no
  -- --skip, so rs is not offered for it.
  for _, op in ipairs({
    { id = "operation.continue", key = "rr", verb = "continue", label = "continue" },
    { id = "operation.skip", key = "rs", verb = "skip", label = "skip", desc = "skip the stopped commit" },
    { id = "operation.abort", key = "ra", verb = "abort", label = "abort", desc = "abort, after confirming" },
  }) do
    actions.register({
      id = op.id,
      label = op.label,
      key = op.key,
      desc = op.desc,
      is_available = function(context)
        local current = context.buffer and vim.b[context.buffer].currantgit_title == "status"
          and vim.b[context.buffer].currantgit_operation
        if not current then return false end
        return op.verb ~= "skip" or current.kind ~= "merge"
      end,
      run = function(context)
        context.operation(op.verb)
        return true
      end,
    })
  end
  actions.register({
    id = "operation.edit_todo",
    label = "edit todo",
    key = "re",
    desc = "edit the rebase todo list",
    is_available = function(context)
      local current = context.buffer and vim.b[context.buffer].currantgit_title == "status"
        and vim.b[context.buffer].currantgit_operation
      -- Only the merge backend keeps a todo (rebase-merge/); for --apply
      -- Git refuses: "can only be used during interactive rebase".
      return current ~= nil and current ~= false and current.kind == "rebase" and current.backend == "merge"
    end,
    run = function(context)
      context.edit_todo()
      return true
    end,
  })
  for _, take in ipairs({
    { id = "conflict-file.take_ours", key = "2X", side = "ours", desc = "take ours for the whole file, after confirming" },
    { id = "conflict-file.take_theirs", key = "3X", side = "theirs", desc = "take theirs for the whole file, after confirming" },
  }) do
    actions.register({
      id = take.id,
      label = "take " .. take.side,
      key = take.key,
      desc = take.desc,
      applies_to = { "conflict-file" },
      is_available = function(_, item)
        return item.missing ~= "both"
      end,
      run = function(context, item)
        context.take_side({ item }, take.side)
        return true
      end,
    })
  end
  actions.register({
    id = "conflict.restore",
    label = "restore conflict",
    key = "R",
    desc = "recreate the original conflict, after confirming",
    applies_to = { "conflict-file" },
    is_available = function(_, item)
      -- Only text conflicts with both sides: what `git checkout -m` can
      -- recreate as markers.
      return item.total ~= nil and not item.missing and not item.binary
    end,
    run = function(context, item)
      context.restore_conflict(item)
      return true
    end,
  })
  -- Fugitive's commit keys. Offered on status only; Git itself refuses what
  -- cannot work (nothing staged, nothing to amend) and changes nothing.
  for _, commit in ipairs({
    { id = "commit.create", key = "cc", label = "commit", args = {} },
    { id = "commit.amend", key = "ca", label = "amend", desc = "amend the last commit and edit its message", args = { "--amend" } },
    { id = "commit.extend", key = "ce", label = "extend", desc = "amend the last commit, keep its message", args = { "--amend", "--no-edit" } },
    { id = "commit.reword", key = "cw", label = "reword", desc = "reword the last commit (staged changes stay staged)", args = { "--amend", "--only" } },
    { id = "commit.create_verbose", key = "cvc", label = "commit -v", desc = "commit, with the diff shown under the message", args = { "-v" } },
    { id = "commit.amend_verbose", key = "cva", label = "amend -v", desc = "amend, with the diff shown under the message", args = { "--amend", "-v" } },
  }) do
    actions.register({
      id = commit.id,
      label = commit.label,
      key = commit.key,
      desc = commit.desc,
      is_available = function(context)
        return context.buffer ~= nil and vim.b[context.buffer].currantgit_title == "status"
      end,
      run = function(context)
        context.run_commit(vim.deepcopy(commit.args))
        return true
      end,
    })
  end
  -- The branch surface (`:Git branch`). Fugitive has no branch buffer; coo
  -- is its "check out the object under the cursor" key.
  actions.register({
    id = "branch.log",
    label = "log",
    key = "<CR>",
    desc = "open the branch's log",
    applies_to = { "local-branch", "remote-branch" },
    run = function(context, item)
      context.branch_log(item)
      return true
    end,
  })
  actions.register({
    id = "branch.switch",
    label = "switch",
    key = "coo",
    desc = "switch to this branch",
    applies_to = { "local-branch", "remote-branch" },
    is_available = function(_, item) return item and not item.head and not item.elsewhere end,
    run = function(context, item)
      context.switch_branch(item)
      return true
    end,
  })
  actions.register({
    id = "branch.delete",
    label = "delete",
    key = "X",
    desc = "delete the branch, after confirming",
    applies_to = { "local-branch" },
    is_available = function(_, item) return item and not item.head and not item.elsewhere end,
    run = function(context, item)
      context.delete_branch(item)
      return true
    end,
  })
  actions.register({
    id = "branch.create",
    label = "new branch",
    key = "cb",
    desc = "create a branch here",
    applies_to = { "local-branch", "remote-branch" },
    run = function(context, item)
      context.create_branch(item)
      return true
    end,
  })
  actions.register({
    id = "branch.worktree",
    label = "worktree",
    key = "cw",
    desc = "check the branch out in a new worktree",
    applies_to = { "local-branch" },
    is_available = function(_, item) return item and not item.head and not item.elsewhere end,
    run = function(context, item)
      context.add_worktree(item, function() open_branches(context.root) end)
      return true
    end,
  })
  -- The worktree surface (`:Git worktree`). Fugitive has none.
  actions.register({
    id = "worktree.status",
    label = "status",
    key = "<CR>",
    desc = "open this worktree's status",
    applies_to = { "worktree" },
    is_available = function(_, item) return item and not item.bare and not item.missing end,
    run = function(context, item)
      context.worktree_status(item)
      return true
    end,
  })
  actions.register({
    id = "worktree.remove",
    label = "remove",
    key = "X",
    desc = "remove the worktree, after confirming",
    applies_to = { "worktree" },
    is_available = function(_, item)
      return item and not item.main and not item.current and not item.locked and not item.prunable
        and not item.bare and not item.missing
    end,
    run = function(context, item)
      context.remove_worktree(item)
      return true
    end,
  })
  actions.register({
    id = "worktree.add",
    label = "new worktree",
    key = "cn",
    desc = "add a worktree (Git names its branch after the directory)",
    applies_to = { "*" },
    is_available = function(context)
      return context and context.buffer and vim.b[context.buffer].currantgit_title == "worktrees"
    end,
    run = function(context)
      context.add_worktree(nil, function() open_worktrees(context.root) end)
      return true
    end,
  })
  -- Fugitive's ri/rf/ru/rp/rw/rm/rd, under R (docs/decisions/0018).
  for _, spec in ipairs({
    { id = "rebase.interactive", key = "Ri", mode = "interactive", label = "rebase -i",
      desc = "interactive rebase from this commit" },
    { id = "rebase.autosquash", key = "Rf", mode = "autosquash", label = "autosquash",
      desc = "squash fixup! commits from this commit, without the todo" },
    { id = "rebase.reword", key = "Rw", mode = "reword", label = "reword", desc = "reword this commit" },
    { id = "rebase.edit", key = "Rm", mode = "edit", label = "edit", desc = "stop at this commit to amend it" },
    { id = "rebase.drop", key = "Rd", mode = "drop", label = "drop", desc = "drop this commit, after confirming" },
  }) do
    actions.register({
      id = spec.id,
      label = spec.label,
      key = spec.key,
      desc = spec.desc,
      applies_to = { "commit" },
      -- The log, and status commit rows (docs/decisions/0019).
      is_available = function(context, item)
        local title = context and context.buffer and vim.b[context.buffer].currantgit_title
        return item and item.parents ~= nil and (title == "log" or title == "status")
      end,
      run = function(context, item)
        context.rebase_from(item, spec.mode)
        return true
      end,
    })
  end
  actions.register({
    id = "rebase.upstream",
    label = "rebase upstream",
    key = "Ru",
    desc = "interactive rebase onto the upstream",
    applies_to = { "*" },
    is_available = function(context, item)
      local title = context and context.buffer and vim.b[context.buffer].currantgit_title
      return title == "log" or (title == "status" and type(item) == "table" and item.kind == "commit")
    end,
    run = function(context, item)
      context.rebase_from(item, "upstream")
      return true
    end,
  })
  actions.register({
    id = "rebase.push",
    label = "rebase push",
    key = "Rp",
    desc = "interactive rebase onto the push target",
    applies_to = { "*" },
    is_available = function(context, item)
      local title = context and context.buffer and vim.b[context.buffer].currantgit_title
      return title == "log" or (title == "status" and type(item) == "table" and item.kind == "commit")
    end,
    run = function(context, item)
      context.rebase_from(item, "push")
      return true
    end,
  })
  actions.register({
    id = "rebase.step.open",
    label = "open commit",
    key = "<CR>",
    desc = "open the step's commit",
    applies_to = { "rebase-step" },
    is_available = function(_, item) return item and item.commit ~= nil end,
    run = function(context, item)
      context.commit(item)
      return true
    end,
  })
  actions.register({
    id = "commit.open",
    label = "open commit",
    key = "<CR>",
    applies_to = { "commit" },
    run = function(context, item)
      context.commit(item)
      return true
    end,
  })
  actions.register({
    id = "item.stage",
    label = "stage",
    key = "s",
    applies_to = { "change", "conflict-file" },
    is_available = function(_, item)
      return item.status == "??" or item.status:sub(2, 2) ~= " "
    end,
    run = function(context, item)
      context.stage(item)
      return true
    end,
  })
  actions.register({
    id = "item.unstage",
    label = "unstage",
    key = "u",
    applies_to = { "change" },
    is_available = function(_, item)
      return item.status ~= "??" and item.status:sub(1, 1) ~= " "
    end,
    run = function(context, item)
      context.unstage(item)
      return true
    end,
  })
  actions.register({
    id = "item.toggle",
    label = "toggle staged",
    key = "-",
    applies_to = { "change", "conflict-file" },
    run = function(context, item)
      -- A conflict's XY code is not a staged/unstaged pair: unstaging it
      -- (`git restore --staged`) would silently replace all three stages
      -- with HEAD's version. On a conflict row, `-` marks it resolved.
      if item.kind ~= "conflict-file" and item.status ~= "??" and item.status:sub(1, 1) ~= " " then
        context.unstage(item)
      else
        context.stage(item)
      end
      return true
    end,
  })
  actions.register({
    id = "commit.toggle_diff",
    label = "toggle diff",
    key = "=",
    desc = "show the commit's diff under it",
    applies_to = { "commit" },
    is_available = function(context)
      return context and context.buffer and vim.b[context.buffer].currantgit_title == "status"
        and type(current_item_section(context.buffer)) == "string"
    end,
    run = function(context, item)
      toggle_commit_diff(context.buffer, current_item_section(context.buffer), item)
      return true
    end,
  })
  actions.register({
    id = "item.diff_toggle",
    label = "toggle diff",
    key = "=",
    desc = "toggle inline diff",
    applies_to = { "change" },
    -- Only staged/unstaged rows have one well-defined comparison (index-vs-
    -- HEAD, worktree-vs-index respectively); untracked/conflict items don't
    -- pretend `=` is available, per docs/issues/0004.
    is_available = function(context, _)
      local section_kind = current_item_section(context.buffer)
      return section_kind == "staged" or section_kind == "unstaged"
    end,
    run = function(context, item)
      local section_kind = current_item_section(context.buffer)
      if section_kind ~= "staged" and section_kind ~= "unstaged" then
        return false, "diff toggle only available for staged or unstaged changes"
      end
      toggle_item_diff(context.buffer, section_kind, item)
      return true
    end,
  })
  actions.register({
    id = "section.toggle_fold",
    label = "toggle section",
    key = "=",
    desc = "expand or collapse section",
    applies_to = { "section" },
    run = function(context, _)
      local window = surface_window(context.buffer)
      if window ~= -1 then
        vim.api.nvim_win_call(window, function()
          vim.cmd("normal! za")
        end)
      end
      return true
    end,
  })
  actions.register({
    id = "item.discard",
    label = "discard",
    key = "X",
    applies_to = { "change" },
    is_available = function(_, item)
      return item.status ~= "??" and item.status:sub(2, 2) ~= " "
    end,
    run = function(context, item)
      context.discard(item)
      return true
    end,
  })
  actions.register({
    id = "hunk.stage",
    label = "stage hunk",
    key = "s",
    applies_to = { "hunk" },
    is_available = function(_, item)
      return item.mode == "working"
    end,
    run = function(context, item)
      context.stage_hunk(item)
      return true
    end,
  })
  actions.register({
    id = "hunk.unstage",
    label = "unstage hunk",
    key = "u",
    applies_to = { "hunk" },
    is_available = function(_, item)
      return item.mode == "staged"
    end,
    run = function(context, item)
      context.unstage_hunk(item)
      return true
    end,
  })
  actions.register({
    id = "activity.toggle_output",
    label = "output",
    desc = "Show or hide this command's output",
    key = "=",
    applies_to = { "activity" },
    run = function(context, item)
      toggle_activity_output(context.buffer, item)
      return true
    end,
  })
  actions.register({
    id = "surface.help",
    label = "help",
    key = "g?",
    run = function(context, item)
      context.help(item)
      return true
    end,
  })
  actions.register({
    id = "item.open",
    label = "open",
    key = "<CR>",
    applies_to = { "change" },
    run = function(context, item)
      context.open(item)
      return true
    end,
  })
  actions.register({
    id = "item.diff",
    label = "diff",
    key = "d",
    applies_to = { "change", "conflict-file" },
    run = function(context, item)
      context.diff(item)
      return true
    end,
  })
  actions.register({
    id = "item.blame",
    label = "blame",
    key = "b",
    applies_to = { "change", "conflict-file" },
    is_available = function(_, item)
      return item.change_kind ~= "deleted"
    end,
    run = function(context, item)
      context.blame(item)
      return true
    end,
  })

  conflict.setup({
    run = function(root, args, callback, input)
      execute(vim.list_extend({ git_command() }, args), { cwd = root, text = true }, function(result)
        schedule(function() callback(result) end)
      end, input)
    end,
    dispatch = dispatch_current,
    layout = function() return config.get().conflict.layout end,
  })
  conflict.register(actions, conflict.open)
  diffsplit.setup({
    run = function(root, args, callback)
      execute(vim.list_extend({ git_command() }, args), { cwd = root, text = true }, function(result)
        schedule(function() callback(result) end)
      end)
    end,
  })
  diffsplit.register(actions, current_item_section)

  vim.api.nvim_create_user_command("Git", function(command)
    local args, error_message = split_args(command.args)
    if not args then
      vim.notify("CurrantGit: " .. error_message, vim.log.levels.ERROR)
      return
    end
    M.git(args, command.mods)
  end, {
    bang = true,
    nargs = "*",
    complete = "shellcmd",
  })
  vim.api.nvim_create_user_command("GitActivity", function()
    open_activity()
  end, {})
  watch_status_freshness()
  state.configured = true
  return M
end

function M.get_config()
  return config.get()
end

function M.errors()
  return state.errors
end

function M.discovery(buffer)
  buffer = buffer or vim.api.nvim_get_current_buf()
  if not is_currantgit_buffer(buffer) then
    return {}
  end
  return actions.discovery(current_item(buffer), { buffer = buffer })
end

function M.which_key(buffer)
  buffer = buffer or vim.api.nvim_get_current_buf()
  if not is_currantgit_buffer(buffer) then
    return {}
  end
  return actions.which_key(current_item(buffer), action_context(buffer))
end

function M.foldexpr(line)
  return vim.b.currantgit_fold_levels[line] or 0
end

return M
