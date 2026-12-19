-- The Git operation in progress (rebase, merge, cherry-pick, revert), read
-- from the git dir the way Git's own contrib/completion/git-prompt.sh does,
-- in the same order. `am` and bisect are not recognized (not supported).
-- Pure file reads, no Git process; `git_dir` must come from
-- `git rev-parse --absolute-git-dir` so linked worktrees read their own state.

local M = {}

local function read(path)
  local file = io.open(path, "rb")
  if not file then return nil end
  local text = file:read("*a")
  file:close()
  return vim.trim(text)
end

local function exists(path)
  return vim.uv.fs_stat(path) ~= nil
end

-- Git's todo commands (`git help rebase`, "Interactive mode") and their
-- one-letter forms, which rebase.abbreviateCommands writes.
local COMMANDS = {
  p = "pick", r = "reword", e = "edit", s = "squash", f = "fixup", x = "exec", b = "break",
  d = "drop", l = "label", t = "reset", m = "merge", u = "update-ref",
}
local WITH_COMMIT = { pick = true, reword = true, edit = true, squash = true, fixup = true, drop = true }

-- `[-C|-c] <commit> <rest>`. Git takes the commit as the whole word up to
-- whitespace and resolves it as a revision (sequencer.c parse_insn_line), so
-- "abc123~1" is not "abc123" with a subject of "~1". Only a word that is an
-- object name is read as a commit; any other revision stays plain text.
local function commit_word(rest)
  local option, after = rest:match("^(%-[cC])%s+(.*)$")
  local word, tail = (after or rest):match("^(%S+)%s*(.*)$")
  if word and word:match("^%x+$") then return option, word, tail end
end

-- One todo or done file as steps. A step is { command, commit?, subject?,
-- text }. Comment and blank lines are skipped: every command starts with a
-- letter, and Git's comment character (core.commentChar) may be any other
-- character, so a line not starting with a letter is a comment.
--
-- `comment` is core.commentChar/commentString when known: Git checks it
-- before the commands (sequencer.c parse_insn_line), so a letter there
-- makes "x note" a comment, not an exec.
function M.steps(text, comment)
  local steps = {}
  for line in ((text or "") .. "\n"):gmatch("([^\n]*)\n") do
    line = line:gsub("\r$", "")
    local word, rest = line:match("^%s*(%a[%w-]*)%s*(.*)$")
    local body = line:match("^%s*(.*)$")
    if comment and comment ~= "" and body:sub(1, #comment) == comment then word = nil end
    if word then
      local command = COMMANDS[word] or word
      local step = { command = command, text = rest }
      if command == "merge" then
        -- `merge -C <commit> <label> # <subject>` (--rebase-merges): the
        -- commit whose message the merge reuses; `merge <label>` has none.
        local option, commit, label = commit_word(rest)
        if option and commit then step.option, step.commit, step.subject = option, commit, label end
      elseif WITH_COMMIT[command] then
        -- `fixup -C <commit>` / `-c`: the option comes before the commit.
        local option, commit, subject = commit_word(rest)
        if commit then
          step.option, step.commit = option, commit
          -- Git 2.50 writes "# <subject>" after the commit: a literal "#",
          -- whatever core.commentChar is (verified with ";" and "//").
          -- Older Git wrote the bare subject, so strip nothing else.
          step.subject = (subject or ""):gsub("^#%s?", "", 1)
        end
      end
      steps[#steps + 1] = step
    end
  end
  return steps
end

-- The plan of a merge-backend rebase: the steps done (the last one is
-- where Git stopped) and those still to do. nil for --apply, which keeps no
-- todo.
function M.plan(git_dir)
  if not git_dir then return nil end
  local dir = vim.fs.joinpath(git_dir, "rebase-merge")
  local todo = read(vim.fs.joinpath(dir, "git-rebase-todo"))
  local done = read(vim.fs.joinpath(dir, "done"))
  if not todo and not done then return nil end
  return { done = M.steps(done), todo = M.steps(todo), done_text = done, todo_text = todo }
end

-- The plan again, with the comment string read from Git's config.
function M.reparse(plan, comment)
  return vim.tbl_extend("force", plan, {
    done = M.steps(plan.done_text, comment), todo = M.steps(plan.todo_text, comment),
  })
end

-- Returns nil, or { kind = "rebase"|"merge"|"cherry-pick"|"revert", ... }.
function M.read(git_dir)
  if not git_dir then return nil end
  local function at(name) return vim.fs.joinpath(git_dir, name) end
  if exists(at("rebase-merge")) then
    return {
      kind = "rebase",
      backend = "merge",
      head_name = read(at("rebase-merge/head-name")),
      onto = read(at("rebase-merge/onto")),
      step = tonumber(read(at("rebase-merge/msgnum")) or ""),
      total = tonumber(read(at("rebase-merge/end")) or ""),
      plan = M.plan(git_dir),
    }
  end
  if exists(at("rebase-apply")) then
    if not exists(at("rebase-apply/rebasing")) then return nil end
    return {
      kind = "rebase",
      backend = "apply",
      head_name = read(at("rebase-apply/head-name")),
      onto = read(at("rebase-apply/onto")),
      step = tonumber(read(at("rebase-apply/next")) or ""),
      total = tonumber(read(at("rebase-apply/last")) or ""),
    }
  end
  if exists(at("MERGE_HEAD")) then
    -- One line per merged commit; an octopus merge has several.
    local heads = {}
    for sha in (read(at("MERGE_HEAD")) or ""):gmatch("%x+") do heads[#heads + 1] = sha end
    return { kind = "merge", commit = heads[1], heads = heads }
  end
  if exists(at("CHERRY_PICK_HEAD")) then
    return { kind = "cherry-pick", commit = (read(at("CHERRY_PICK_HEAD")) or ""):match("^%x+") }
  end
  if exists(at("REVERT_HEAD")) then
    return { kind = "revert", commit = (read(at("REVERT_HEAD")) or ""):match("^%x+") }
  end
  local todo = read(at("sequencer/todo"))
  if todo then
    local command, commit = todo:match("^(%a+)%s+(%x+)")
    if command == "p" or command == "pick" then return { kind = "cherry-pick", commit = commit } end
    if command == "revert" then return { kind = "revert", commit = commit } end
  end
  return nil
end

-- The commits the header names by ref when one points at them: the merged
-- commit, and a rebase's onto. Cherry-pick and revert name a commit, not a
-- branch, so they keep the SHA.
function M.named(op)
  if op.kind == "merge" then
    local named = {}
    for index, sha in ipairs(op.heads or { op.commit }) do named["head" .. index] = sha end
    return named
  end
  if op.kind == "rebase" then return { onto = op.onto } end
  return {}
end

-- A display name for a commit from `git for-each-ref --points-at=<sha>
-- --format='%(refname) %(refname:short)' refs/heads refs/remotes refs/tags`
-- output (a refname cannot contain a space, `git help check-ref-format`).
-- for-each-ref sorts by refname, so a local branch wins over a remote one
-- over a tag. A remote's symbolic HEAD is skipped.
function M.ref_name(output)
  for line in (output or ""):gmatch("[^\n]+") do
    local full, short = line:match("^(%S+) (%S+)$")
    if full and not full:match("^refs/remotes/.+/HEAD$") then return short end
  end
end

-- One status header line, e.g. "Rebasing side onto main (2/3)". `op.names`
-- holds ref names found for the commits M.named lists; a commit with none
-- shows its short SHA.
function M.describe(op)
  local names = op.names or {}
  local function show(field, sha)
    return names[field] or (sha and sha:sub(1, 7)) or "?"
  end
  if op.kind == "rebase" then
    local branch = op.head_name and op.head_name:gsub("^refs/heads/", "") or "HEAD"
    local progress = (op.step and op.total) and (" (%d/%d)"):format(op.step, op.total) or ""
    return ("Rebasing %s onto %s%s"):format(branch, show("onto", op.onto), progress)
  end
  if op.kind == "merge" then
    local shown = {}
    for index, sha in ipairs(op.heads or { op.commit }) do shown[#shown + 1] = show("head" .. index, sha) end
    return "Merging " .. table.concat(shown, ", ")
  end
  local verb = ({ ["cherry-pick"] = "Cherry-picking", revert = "Reverting" })[op.kind]
  return verb .. " " .. show("commit", op.commit)
end

-- Same operation? Used to refuse a key press against a stale status.
function M.same(a, b)
  if not a or not b then return a == b end
  return a.kind == b.kind and a.commit == b.commit and a.head_name == b.head_name and a.onto == b.onto
    and a.step == b.step
end

return M
