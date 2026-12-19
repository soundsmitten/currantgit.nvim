-- Adversarial pass over the Unpushed/Unpulled status sections
-- (tests/e2e/status_tracking.lua): every status key on a commit row or a
-- tracking heading must leave the repository alone; ref names Git allows
-- but that look like options, HEAD or a shadowing tag/branch; hostile
-- subjects; the 256 cap; unborn, merging, rebasing and pruned states; an
-- upstream on `.`; refresh; many remote refs; and the folds alongside
-- file sections. Remote-tracking refs are faked; nothing is fetched. Every
-- expectation is computed by the driver's own git.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function full(s, rev) return s:git({ "rev-parse", rev }) end

local function commit(s, name, subject, extra)
  s:write(name, subject .. "\n")
  s:git({ "add", "--", name })
  s:git(vim.list_extend({ "commit", "-q", "-m", subject }, extra or {}))
end

local function remote(s, name)
  s:git({ "config", "remote." .. name .. ".url", s.dir .. "/" .. name .. ".git" })
  s:git({ "config", "remote." .. name .. ".fetch", "+refs/heads/*:refs/remotes/" .. name .. "/*" })
end

local function track(s, remote_name, merge, branch)
  branch = branch or "main"
  s:git({ "config", "branch." .. branch .. ".remote", remote_name })
  s:git({ "config", "branch." .. branch .. ".merge", merge })
end

local function index_of(lines, needle, from)
  for index = from or 1, #lines do
    if lines[index]:find(needle, 1, true) then return index end
  end
end

-- The rows under the heading that starts with `prefix`, up to the next
-- blank line, with the heading itself and its line number.
local function section(s, prefix)
  local lines = s:lines()
  for start, line in ipairs(lines) do
    if line:sub(1, #prefix) == prefix then
      local rows = {}
      for index = start + 1, #lines do
        if lines[index] == "" then break end
        rows[#rows + 1] = lines[index]
      end
      return rows, start, line
    end
  end
end

-- What a section should list, from the driver's git: `<7-hex> <subject>`
-- with control characters shown as spaces, newest first.
local function expected(s, revisions, limit)
  local args = { "log", "-z", "--format=%H%x00%s", "-n", tostring(limit or 256) }
  vim.list_extend(args, revisions)
  args[#args + 1] = "--"
  local out = s:git(args)
  local rows = {}
  for hash, subject in (out .. "\0"):gmatch("(%x+)%z([^%z]*)%z") do
    rows[#rows + 1] = hash:sub(1, 7) .. " " .. subject:gsub("%c", " ")
  end
  return rows
end

local function count(s, revisions)
  local args = vim.list_extend({ "rev-list", "--count" }, revisions)
  args[#args + 1] = "--"
  return tonumber((s:git(args)))
end

local function all_text(s) return table.concat(s:lines(), "\n") end

-- Everything a status key could change: HEAD, every ref, the index, the
-- work tree (tracked and untracked bytes), stash, config and HEAD's reflog.
local function snapshot(s)
  local files = {}
  local listed = s:git({ "ls-files", "-z", "--cached", "--others" })
  for path in (listed .. "\0"):gmatch("([^%z]+)%z") do
    files[#files + 1] = path .. "=" .. tostring(s:read(path))
  end
  table.sort(files)
  return {
    head = s:git({ "rev-parse", "-q", "--verify", "HEAD" }, { allow_failure = true }),
    symbolic = s:git({ "symbolic-ref", "-q", "HEAD" }, { allow_failure = true }),
    refs = s:git({ "for-each-ref", "--format=%(refname) %(objectname)" }),
    index = s:git({ "ls-files", "-s" }),
    cached = s:git({ "diff", "--cached", "--binary" }),
    worktree = s:git({ "diff", "--binary" }),
    status = s:git({ "status", "--porcelain=v1", "-z", "--untracked-files=all" }),
    files = files,
    stash = s:git({ "stash", "list" }),
    config = s:git({ "config", "--local", "--list" }),
    reflog = s:git({ "reflog", "--format=%H %gs" }, { allow_failure = true }),
  }
end

local function go(s, line)
  s:keys("<Esc>" .. line .. "G")
  s:wait("cursor on line " .. line, function()
    return s:eval("vim.api.nvim_win_get_cursor(0)[1]") == line and s:mode().mode == "n"
  end)
end

local function on_status(s, what)
  s:settle()
  local title = s:eval("vim.b.currantgit_title")
  expect(title == "status", "%s left status for %s", what, tostring(title))
end

-- c1, then origin/main at c1 + "theirs"; main at c1 + ours1 + ours2. A
-- staged change, an unstaged change and an untracked file on top.
local function diverged(s)
  commit(s, "base.txt", "c1")
  commit(s, "theirs.txt", "theirs")
  remote(s, "origin")
  s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
  s:git({ "reset", "-q", "--hard", "HEAD~1" })
  commit(s, "ours1.txt", "ours1")
  commit(s, "ours2.txt", "ours2")
  track(s, "origin", "refs/heads/main")
  s:write("base.txt", "c1\nstaged\n")
  s:git({ "add", "base.txt" })
  s:write("ours1.txt", "ours1\nunstaged\n")
  s:write("new.txt", "untracked\n")
end

return {
  {
    name = "status tracking edges: no status key on a commit row or tracking heading changes the repository",
    fixture = diverged,
    run = function(s)
      s:open_status()
      local before = snapshot(s)
      local _, unpushed = section(s, "Unpushed to origin/main (2)")
      local _, unpulled = section(s, "Unpulled from origin/main (1)")
      expect(unpushed and unpulled, "both sections:\n%s", all_text(s))
      local targets = {
        { "Unpushed heading", unpushed }, { "unpushed row", unpushed + 1 }, { "last unpushed row", unpushed + 2 },
        { "Unpulled heading", unpulled }, { "unpulled row", unpulled + 1 },
      }
      for _, target in ipairs(targets) do
        local label, line = target[1], target[2]
        for _, key in ipairs({ "s", "u", "-", "X", "2X", "3X", "R", "d", "D", "b", "=", "=" }) do
          go(s, line)
          s:keys(key)
          on_status(s, key .. " on " .. label)
          equal(snapshot(s), before, key .. " on " .. label .. " changed the repository")
        end
        for _, key in ipairs({ "s", "u", "-", "X", "2X", "3X" }) do
          go(s, line)
          s:keys("Vj" .. key)
          on_status(s, "visual " .. key .. " from " .. label)
          equal(snapshot(s), before, "visual " .. key .. " from " .. label .. " changed the repository")
        end
      end
      -- The rows are still what Git says after all that.
      equal(section(s, "Unpushed to origin/main (2)"), expected(s, { "refs/remotes/origin/main..HEAD" }), "unpushed rows")
      equal(section(s, "Unpulled from origin/main (1)"), expected(s, { "HEAD..refs/remotes/origin/main" }), "unpulled rows")
    end,
  },
  {
    name = "status tracking edges: commit keys on a commit row act on HEAD, never on the row's commit",
    fixture = diverged,
    run = function(s)
      s:open_status()
      local _, unpulled = section(s, "Unpulled from origin/main (1)")
      local before = snapshot(s)
      -- cc, ca and cw open a message; emptying it aborts (a bare :q! would
      -- still amend with ca's prefilled message, as in Git) and nothing changes.
      for _, key in ipairs({ "cc", "ca", "cw" }) do
        go(s, unpulled + 1)
        s:keys(key)
        s:wait(key .. " message buffer", function()
          return s:eval("vim.bo.filetype") == "gitcommit" and s:mode().mode == "n"
        end)
        s:keys(":%d<CR>:wq<CR>")
        s:wait(key .. " back on status", function() return s:eval("vim.b.currantgit_title") == "status" end)
        s:settle()
        s:keys(':let v:errmsg = ""<CR>')
        equal(snapshot(s), before, key .. " aborted from an unpulled row changed the repository")
      end
      -- ce amends HEAD (Fugitive's semantics), whatever row the cursor is on;
      -- the upstream and HEAD's parent are untouched.
      local upstream, parent = full(s, "refs/remotes/origin/main"), full(s, "HEAD~1")
      go(s, unpulled + 1)
      s:keys("ce")
      s:wait("amended", function() return full(s, "HEAD") ~= before.head end)
      s:settle()
      equal(full(s, "refs/remotes/origin/main"), upstream, "the unpulled commit's ref is untouched")
      equal(full(s, "HEAD~1"), parent, "only the tip was amended")
      equal(s:git({ "log", "-1", "--format=%s" }), "ours2", "message kept")
    end,
  },
  {
    name = "status tracking edges: option-like and HEAD-like remote branch names, with shadowing tags and branches",
    fixture = function(s)
      for i = 1, 4 do commit(s, "f" .. i, "c" .. i) end
      remote(s, "origin")
      s:git({ "update-ref", "refs/remotes/origin/--all", "HEAD~2" })
      -- Same short name, different commits: a tag and a local branch.
      s:git({ "update-ref", "refs/tags/origin/--all", "HEAD~3" })
      s:git({ "update-ref", "refs/heads/origin/--all", "HEAD" })
      track(s, "origin", "refs/heads/--all")
    end,
    run = function(s)
      s:open_status()
      local rows, _, heading = section(s, "Unpushed to origin/--all (")
      expect(rows, "section:\n%s", all_text(s))
      local want = expected(s, { "refs/remotes/origin/--all..HEAD" })
      equal(heading, ("Unpushed to origin/--all (%d)"):format(#want), "count of the remote-tracking range")
      equal(rows, want, "rows from refs/remotes/origin/--all, not the tag or branch")
      expect(not index_of(s:lines(), "Unpulled from "), "nothing unpulled:\n%s", all_text(s))
      -- A real (not symbolic) ref named HEAD as the upstream, also shadowed.
      s:git({ "update-ref", "refs/remotes/origin/HEAD", "HEAD~3" })
      s:git({ "update-ref", "refs/tags/origin/HEAD", "HEAD~1" })
      track(s, "origin", "refs/heads/HEAD")
      s:keys("r")
      s:wait("HEAD upstream", function() return section(s, "Unpushed to origin/HEAD (") ~= nil end)
      s:settle()
      equal(section(s, "Unpushed to origin/HEAD (3)"), expected(s, { "refs/remotes/origin/HEAD..HEAD" }), "origin/HEAD range")
    end,
  },
  {
    name = "status tracking edges: unicode remote and branch names, and a unicode push target",
    fixture = function(s)
      for i = 1, 3 do commit(s, "f" .. i, "c" .. i) end
      remote(s, "orïgin")
      remote(s, "förk")
      s:git({ "update-ref", "refs/remotes/orïgin/cödé/ß", "HEAD~2" })
      s:git({ "update-ref", "refs/remotes/förk/main", "HEAD~1" })
      track(s, "orïgin", "refs/heads/cödé/ß")
      s:git({ "config", "remote.pushDefault", "förk" })
      s:git({ "config", "push.default", "current" })
    end,
    run = function(s)
      s:open_status()
      equal(section(s, "Unpushed to förk/main (1)"), expected(s, { "refs/remotes/förk/main..HEAD" }), "push target")
      equal(section(s, "Unpushed to orïgin/cödé/ß (2)"), expected(s, { "refs/remotes/orïgin/cödé/ß..HEAD" }), "upstream")
    end,
  },
  {
    name = "status tracking edges: control characters, long, empty and multi-line subjects",
    fixture = function(s)
      commit(s, "f0", "base")
      remote(s, "origin")
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
      track(s, "origin", "refs/heads/main")
      commit(s, "f1", "tab\there esc\27[31mred\r cr \1 soh \127 del", { "--cleanup=verbatim" })
      commit(s, "f2", string.rep("long ", 1200))
      s:write("f3", "3\n")
      s:git({ "add", "f3" })
      s:git({ "commit", "-q", "--allow-empty-message", "-m", "" })
      commit(s, "f4", "first line\nsecond line of the same paragraph\n\nbody")
      commit(s, "f5", "ünïcödé ✓ ąĀőğ")
    end,
    run = function(s)
      s:open_status()
      local rows, _, heading = section(s, "Unpushed to origin/main (")
      equal(heading, "Unpushed to origin/main (5)", "all five")
      equal(rows, expected(s, { "refs/remotes/origin/main..HEAD" }), "rows match git's %s, control chars as spaces")
      for _, line in ipairs(s:lines()) do
        expect(not line:find("%c"), "a control character reached the buffer: %q", line)
      end
      equal(rows[3], full(s, "HEAD~2"):sub(1, 7) .. " ", "empty subject is just the hash")
      equal(rows[2], full(s, "HEAD~1"):sub(1, 7) .. " first line second line of the same paragraph", "subject paragraph")
    end,
  },
  {
    name = "status tracking edges: exactly 256 commits count 256, one more counts 256+",
    fixture = function(s)
      commit(s, "f0", "base")
      local tree = full(s, "HEAD^{tree}")
      local parent = full(s, "HEAD")
      for i = 1, 260 do
        parent = s:git({ "commit-tree", tree, "-p", parent, "-m", "n" .. i })
      end
      s:git({ "update-ref", "refs/heads/main", parent })
      remote(s, "origin")
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD~256" })
      track(s, "origin", "refs/heads/main")
    end,
    run = function(s)
      s:open_status()
      equal(count(s, { "refs/remotes/origin/main..HEAD" }), 256, "driver: 256 in range")
      local rows, _, heading = section(s, "Unpushed to origin/main (")
      equal(heading, "Unpushed to origin/main (256)", "exactly the cap has no plus")
      equal(rows, expected(s, { "refs/remotes/origin/main..HEAD" }), "all 256")
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD~257" })
      s:keys("r")
      s:wait("257 in range", function() return section(s, "Unpushed to origin/main (256+)") ~= nil end)
      s:settle()
      rows = section(s, "Unpushed to origin/main (256+)")
      equal(#rows, 256, "capped at 256 rows")
      equal(rows, expected(s, { "refs/remotes/origin/main..HEAD" }, 256), "the newest 256")
      -- And the other way: 300 unpulled.
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
      s:git({ "update-ref", "refs/heads/main", "HEAD~259" })
      s:git({ "reset", "-q", "--hard" })
      s:keys("r")
      s:wait("unpulled", function() return section(s, "Unpulled from origin/main (") ~= nil end)
      s:settle()
      local _, _, unpulled = section(s, "Unpulled from origin/main (")
      equal(unpulled, "Unpulled from origin/main (256+)", "unpulled is capped too")
      expect(not index_of(s:lines(), "Unpushed to "), "nothing unpushed")
    end,
  },
  {
    name = "status tracking edges: an unborn branch with an upstream renders without sections or errors",
    fixture = function(s)
      local tree = s:git({ "write-tree" })
      local remote_commit = s:git({ "commit-tree", tree, "-m", "remote root" })
      remote(s, "origin")
      s:git({ "update-ref", "refs/remotes/origin/main", remote_commit })
      track(s, "origin", "refs/heads/main")
      s:write("a.txt", "a\n")
      s:git({ "add", "a.txt" })
    end,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      expect(index_of(s:lines(), "a.txt"), "staged file shown:\n%s", all_text(s))
      -- Fugitive parity: HEAD..X and X..HEAD both fail on an unborn branch.
      expect(not index_of(s:lines(), "Unpushed to ") and not index_of(s:lines(), "Unpulled from "),
        "no commit sections:\n%s", all_text(s))
      equal(snapshot(s), before, "opening status changed nothing")
    end,
  },
  {
    name = "status tracking edges: during a conflicted merge the sections render and X/2X/3X on a row keep the conflict",
    fixture = function(s)
      commit(s, "c.txt", "base")
      remote(s, "origin")
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
      track(s, "origin", "refs/heads/main")
      s:git({ "switch", "-q", "-c", "side" })
      commit(s, "c.txt", "side")
      s:git({ "switch", "-q", "main" })
      commit(s, "c.txt", "ours")
      s:git({ "merge", "-q", "side" }, { allow_failure = true })
    end,
    run = function(s)
      expect(s:git({ "rev-parse", "-q", "--verify", "MERGE_HEAD" }, { allow_failure = true }) ~= "", "merging")
      s:open_status()
      local rows, start = section(s, "Unpushed to origin/main (1)")
      equal(rows, expected(s, { "refs/remotes/origin/main..HEAD" }), "HEAD's range, not MERGE_HEAD's")
      local before = snapshot(s)
      for _, key in ipairs({ "X", "2X", "3X", "s", "-" }) do
        go(s, start + 1)
        s:keys(key)
        on_status(s, key)
        equal(snapshot(s), before, key .. " on a commit row during a merge")
      end
    end,
  },
  {
    name = "status tracking edges: a stopped rebase shows its plan, no tracking sections, and the plan still opens",
    fixture = function(s)
      for i = 1, 4 do commit(s, "f" .. i, "c" .. i) end
      remote(s, "origin")
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD~3" })
      track(s, "origin", "refs/heads/main")
      s:git({ "rebase", "-q", "-i", "HEAD~2" }, { env = { GIT_SEQUENCE_EDITOR = "sed -i.bak -e '1s/^pick/edit/'" } })
    end,
    run = function(s)
      s:open_status()
      local plan = index_of(s:lines(), "Rebase plan")
      expect(plan, "plan:\n%s", all_text(s))
      expect(not index_of(s:lines(), "Unpushed to ") and not index_of(s:lines(), "Unpulled from "),
        "detached during the rebase, so none:\n%s", all_text(s))
      local step = index_of(s:lines(), "here", plan)
      expect(step, "the stopped step:\n%s", all_text(s))
      go(s, step)
      s:keys("<CR>")
      local title = "commit/" .. full(s, "HEAD"):sub(1, 8)
      s:wait("commit view", function() return s:eval("vim.b.currantgit_title") == title end)
    end,
  },
  {
    name = "status tracking edges: an upstream on . is the local branch, not a same-named tag",
    fixture = function(s)
      for i = 1, 3 do commit(s, "f" .. i, "c" .. i) end
      s:git({ "branch", "base", "HEAD~2" })
      s:git({ "switch", "-q", "base" })
      commit(s, "b1", "on base")
      s:git({ "switch", "-q", "main" })
      s:git({ "tag", "base", "HEAD~1" })
      track(s, ".", "refs/heads/base")
    end,
    run = function(s)
      s:open_status()
      equal(section(s, "Unpushed to base (2)"), expected(s, { "refs/heads/base..HEAD" }), "unpushed to the branch")
      equal(section(s, "Unpulled from base (1)"), expected(s, { "HEAD..refs/heads/base" }), "unpulled from the branch")
      expect(not index_of(s:lines(), "Unpushed to *"), "no fallback with a resolved upstream")
    end,
  },
  {
    name = "status tracking edges: a pruned upstream falls back to Unpushed to *",
    fixture = function(s)
      commit(s, "f1", "shared")
      remote(s, "origin")
      s:git({ "update-ref", "refs/remotes/origin/other", "HEAD" })
      commit(s, "f2", "mine 1")
      commit(s, "f3", "mine 2")
      track(s, "origin", "refs/heads/gone")
    end,
    run = function(s)
      expect(select(2, s:git({ "rev-parse", "@{upstream}" }, { allow_failure = true })) ~= 0, "upstream is gone")
      s:open_status()
      expect(not index_of(s:lines(), "Unpushed to origin/gone") and not index_of(s:lines(), "Unpulled from origin/gone"), "no section for the pruned ref:\n%s", all_text(s))
      equal(section(s, "Unpushed to * (2)"), expected(s, { "HEAD", "--not", "--remotes" }), "commits on no remote")
    end,
  },
  {
    name = "status tracking edges: refresh keeps the cursor row, and tracking folds refresh like file sections",
    fixture = diverged,
    run = function(s)
      s:open_status()
      local unstaged = index_of(s:lines(), "Unstaged")
      local _, unpushed = section(s, "Unpushed to origin/main (2)")
      local _, unpulled = section(s, "Unpulled from origin/main (1)")
      for _, heading in ipairs({ unstaged, unpushed }) do
        go(s, heading)
        s:keys("zc")
        s:wait("closed " .. heading, function() return s:eval("vim.fn.foldclosed(" .. heading .. ")") == heading end)
      end
      go(s, unpulled + 1)
      local row = s:line()
      s:press("r", "refresh")
      s:settle()
      equal(s:line(), row, "cursor on the same commit row")
      -- Status refresh re-applies 'foldlevel' (set_buffer), which reopens
      -- every fold; a tracking section must not differ from a file section.
      equal(s:eval("vim.fn.foldclosed(" .. unpushed .. ")") == -1, s:eval("vim.fn.foldclosed(" .. unstaged .. ")") == -1,
        "tracking and file folds end in the same state")
      equal(s:eval("vim.fn.foldclosed(" .. unpulled .. ")"), -1, "Unpulled fold open")
      equal(section(s, "Unpulled from origin/main (1)"), expected(s, { "HEAD..refs/remotes/origin/main" }), "rows")
    end,
  },
  {
    name = "status tracking edges: thousands of remote refs do not stall status",
    fixture = function(s)
      for i = 1, 3 do commit(s, "f" .. i, "c" .. i) end
      remote(s, "origin")
      local base = full(s, "HEAD~2")
      local lines = { "# pack-refs with: peeled fully-peeled sorted " }
      for i = 1, 20000 do lines[#lines + 1] = ("%s refs/remotes/origin/b%05d"):format(base, i) end
      s:write(".git/packed-refs", table.concat(lines, "\n") .. "\n")
      track(s, "origin", "refs/heads/gone")
    end,
    run = function(s)
      equal(count(s, { "HEAD", "--not", "--remotes" }), 2, "driver sees the refs")
      local started = vim.uv.hrtime()
      s:open_status()
      local elapsed = (vim.uv.hrtime() - started) / 1e6
      equal(section(s, "Unpushed to * (2)"), expected(s, { "HEAD", "--not", "--remotes" }), "fallback over 20000 refs")
      expect(elapsed < 4000, "status took %d ms", elapsed)
    end,
  },
  {
    name = "status tracking edges: a visual s from a file row into commit rows stages only the file",
    fixture = diverged,
    run = function(s)
      s:open_status()
      local untracked = index_of(s:lines(), "new.txt")
      local _, unpushed = section(s, "Unpushed to origin/main (2)")
      local before = snapshot(s)
      go(s, untracked)
      s:keys("V" .. (unpushed + 2) .. "Gs")
      s:wait("new.txt staged", function()
        return s:git({ "diff", "--cached", "--name-only" }) == "base.txt\nnew.txt"
      end)
      s:settle()
      equal(s:git({ "diff", "--binary" }), before.worktree, "unstaged change untouched")
      equal(s:git({ "for-each-ref", "--format=%(refname) %(objectname)" }), before.refs, "refs untouched")
      equal(s:git({ "rev-parse", "HEAD" }), before.head, "HEAD untouched")
      equal(section(s, "Unpushed to origin/main (2)"), expected(s, { "refs/remotes/origin/main..HEAD" }), "rows")
    end,
  },
  {
    name = "status tracking edges: file sections, inline diffs and tracking folds nest; file actions still work",
    fixture = diverged,
    run = function(s)
      s:open_status()
      local lines = s:lines()
      local unstaged = index_of(lines, "Unstaged")
      local file = index_of(lines, "ours1.txt", unstaged)
      expect(unstaged and file, "unstaged file:\n%s", all_text(s))
      go(s, file)
      s:press("=", "inline diff")
      s:settle()
      local _, unpushed = section(s, "Unpushed to origin/main (2)")
      local _, unpulled = section(s, "Unpulled from origin/main (1)")
      lines = s:lines()
      local hunk = index_of(lines, "@@", file)
      expect(hunk and hunk < unpushed, "inline hunk above the tracking sections:\n%s", all_text(s))
      equal(s:eval("vim.fn.foldlevel(" .. unpushed .. ")"), 1, "tracking heading is a top-level fold")
      equal(s:eval("vim.fn.foldlevel(" .. (unpushed + 1) .. ")"), 1, "commit row is inside it")
      expect(s:eval("vim.fn.foldlevel(" .. hunk .. ")") >= 2, "the inline hunk nests in its file section")
      s:keys("zM")
      for _, heading in ipairs({ unstaged, unpushed, unpulled }) do
        s:wait("closed " .. heading, function() return s:eval("vim.fn.foldclosed(" .. heading .. ")") == heading end)
      end
      expect(s:eval("vim.fn.foldclosedend(" .. unpushed .. ")") < unpulled, "Unpushed fold stops before Unpulled")
      s:keys("zR")
      for _, line in ipairs({ unstaged, hunk, unpushed, unpushed + 1, unpulled }) do
        s:wait("open " .. line, function() return s:eval("vim.fn.foldclosed(" .. line .. ")") == -1 end)
      end
      go(s, unpushed + 2)
      s:keys("zc")
      s:wait("row closes its section", function() return s:eval("vim.fn.foldclosed(" .. (unpushed + 2) .. ")") == unpushed end)
      s:keys("zo")
      -- s on the file still stages it; the sections survive the re-render.
      local rows = section(s, "Unpushed to origin/main (2)")
      go(s, file)
      s:keys("s")
      s:wait("staged", function()
        return s:git({ "diff", "--cached", "--name-only" }):find("ours1.txt", 1, true) ~= nil
      end)
      s:wait("re-rendered", function()
        local now = s:lines()
        local at = index_of(now, "Staged")
        return at and index_of(now, "ours1.txt", at) ~= nil and not index_of(now, "Unstaged")
      end)
      s:settle()
      equal(section(s, "Unpushed to origin/main (2)"), rows, "sections unchanged after staging")
      equal(s:git({ "diff", "--name-only" }), "", "nothing left unstaged")
    end,
  },
  {
    name = "status tracking edges: a simple push in a triangular setup, or an unfetched push ref, shows only the upstream",
    fixture = function(s)
      for i = 1, 3 do commit(s, "f" .. i, "c" .. i) end
      remote(s, "origin")
      remote(s, "fork")
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD~2" })
      track(s, "origin", "refs/heads/main")
      s:git({ "config", "remote.pushDefault", "fork" })
    end,
    run = function(s)
      expect(select(2, s:git({ "rev-parse", "@{push}" }, { allow_failure = true })) ~= 0, "simple @{push} fails")
      s:open_status()
      equal(section(s, "Unpushed to origin/main (2)"), expected(s, { "refs/remotes/origin/main..HEAD" }), "upstream")
      expect(not index_of(s:lines(), "fork/") and not index_of(s:lines(), "Unpushed to *"), "no push or fallback section")
      s:git({ "config", "push.default", "current" })
      expect(select(2, s:git({ "rev-parse", "@{push}" }, { allow_failure = true })) ~= 0, "unfetched @{push} fails")
      s:press("r", "refresh")
      s:settle()
      equal(section(s, "Unpushed to origin/main (2)"), expected(s, { "refs/remotes/origin/main..HEAD" }), "upstream")
      expect(not index_of(s:lines(), "fork/") and not index_of(s:lines(), "Unpushed to *"), "still none")
      -- The same commit in two sections: <CR> on the second copy opens it.
      s:git({ "update-ref", "refs/remotes/fork/main", "HEAD~1" })
      s:press("r", "refresh")
      s:settle()
      local _, origin_at = section(s, "Unpushed to origin/main (2)")
      expect(origin_at, "origin section:\n%s", all_text(s))
      go(s, origin_at + 1)
      s:keys("<CR>")
      local title = "commit/" .. full(s, "HEAD"):sub(1, 8)
      s:wait("commit view", function() return s:eval("vim.b.currantgit_title") == title end)
    end,
  },
}
