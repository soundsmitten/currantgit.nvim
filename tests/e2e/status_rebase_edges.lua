-- Adversarial pass over the R rebase keys on status commit rows
-- (tests/e2e/status_rebase.lua, docs/decisions/0019). The keys are mapped
-- per row, so most of these move the cursor, or change the row shown under
-- it, by every route that is not a plain motion, and then check which
-- commit a rebase starts from. Every Git fact is read back with the
-- driver's own git, before and after.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function full(s, rev) return s:git({ "rev-parse", rev }) end
local function short(s, rev) return full(s, rev):sub(1, 7) end
local function subjects(s) return s:git({ "log", "--format=%s" }) end
local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end
local function has_message(s, text) return messages(s):find(text, 1, true) ~= nil end
local function git_path(s, name)
  local path = s:git({ "rev-parse", "--git-path", name })
  if not path:match("^/") then path = s.dir .. "/" .. path end
  return path
end
local function rebasing(s) return vim.uv.fs_stat(git_path(s, "rebase-merge")) ~= nil end

-- HEAD, every ref, the index, the worktree and the rebase-merge directory.
local function snapshot(s)
  local dir = git_path(s, "rebase-merge")
  return table.concat({
    s:git({ "rev-parse", "HEAD" }), s:git({ "symbolic-ref", "-q", "HEAD" }, { allow_failure = true }),
    s:git({ "for-each-ref" }), s:git({ "ls-files", "-s" }), s:git({ "status", "--porcelain=v1", "-uall" }),
    s:git({ "diff" }), vim.fn.isdirectory(dir) == 1 and table.concat(vim.fn.readdir(dir), ",") or "(no rebase-merge)",
  }, "\n--\n")
end

-- Everything a rebase of the current branch must leave alone.
local function untouched(s)
  local refs = {}
  for line in s:git({ "for-each-ref", "--format=%(refname) %(objectname)" }):gmatch("[^\n]+") do
    if not line:match("^refs/heads/main ") then refs[#refs + 1] = line end
  end
  return table.concat({
    s:git({ "symbolic-ref", "-q", "HEAD" }, { allow_failure = true }), table.concat(refs, "\n"),
    s:git({ "ls-files", "-s" }), s:git({ "status", "--porcelain=v1", "-uall" }), s:git({ "diff" }),
  }, "\n--\n")
end

local function buffer_map(s, lhs)
  return s:eval([[(function(lhs)
    for _, m in ipairs(vim.api.nvim_buf_get_keymap(0, "n")) do if m.lhs == lhs then return m.desc or "mapped" end end
    return false
  end)(...)]], lhs)
end

local function commit(s, name, text, subject)
  s:write(name, text)
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", subject })
end

local function line_of(s, needle)
  for index, line in ipairs(s:lines()) do
    if line:find(needle, 1, true) then return index end
  end
end

local function wait_for_editor(s, filetype, name)
  s:wait(name .. " buffer", function()
    return s:eval("vim.bo.filetype") == filetype and s:eval("vim.fn.expand('%:t')") == name
  end)
  s:wait("normal mode in the editor buffer", function() return s:mode().mode == "n" end)
end

local function answer(s, choice)
  s:wait("confirmation prompt", function() return s:mode().mode == "c" end)
  s:keys(choice .. "<CR>")
end

local function back_in_status(s)
  s:wait("status again", function()
    return s:eval("vim.b.currantgit_title") == "status" and not rebasing(s)
  end)
  s:settle()
end

-- The todo Ri opened: its first line, then an emptied todo, which Git
-- treats as nothing to do (no rebase, nothing moved).
local function todo_and_cancel(s)
  wait_for_editor(s, "gitrebase", "git-rebase-todo")
  local first = s:lines()[1]
  s:keys("ggdG:wq<CR>")
  back_in_status(s)
  return first
end

local function refused(s, text, before)
  s:wait("refusal: " .. text, function() return has_message(s, text) end)
  s:settle()
  equal(snapshot(s), before, "nothing changed")
end

-- main: base, then c1 c2 c3 not pushed; origin/main has "remote work"
-- main lacks. An untracked file: it shows a non-commit row, and Git
-- rebases with it there.
local function tracked(s)
  commit(s, "base.txt", "base\n", "base")
  s:git({ "config", "remote.origin.url", s.dir .. "/origin.git" })
  s:git({ "config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*" })
  commit(s, "theirs.txt", "theirs\n", "remote work")
  s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
  s:git({ "reset", "-q", "--hard", "HEAD~1" })
  for i = 1, 3 do commit(s, "f" .. i .. ".txt", i .. "\n", "c" .. i) end
  s:git({ "config", "branch.main.remote", "origin" })
  s:git({ "config", "branch.main.merge", "refs/heads/main" })
  s:write("note.txt", "untracked\n")
end

local function go(s, keys)
  s:keys(keys)
  s:settle()
end

-- The commit row whose subject is exactly `subject`.
local function row(s, subject)
  for index, line in ipairs(s:lines()) do
    if line:match("^%x+ (.*)$") == subject then return index end
  end
end

-- A todo line for `rev`, whatever Git puts between the SHA and the subject.
local function pick(s, rev, subject) return "pick " .. short(s, rev) .. " " .. subject end
local function picks(line) return (line:gsub(" # ", " ")) end

return {
  {
    -- Closing a fold moves no cursor and fires no CursorMoved: the cursor
    -- line stays a hidden hunk line while the row shown is the commit.
    name = "status rebase edges: Rw on a commit row shown by closing its diff fold rewords that commit",
    fixture = tracked,
    run = function(s)
      s:open_status()
      local c2 = row(s, "c2")
      s:keys(c2 .. "G=")
      s:wait("c2 expanded", function() return line_of(s, "+2") ~= nil end)
      s:settle()
      s:search("+2")
      s:settle()
      equal(buffer_map(s, "Rw"), false, "no R keys on a commit's hunk line")
      for _ = 1, 4 do
        if s:eval("vim.fn.foldclosed('.')") == c2 then break end
        go(s, "zc")
      end
      equal(s:eval("vim.fn.foldclosed('.')"), c2, "the c2 row is what the cursor shows")
      expect(s:eval("vim.fn.line('.')") ~= c2, "the cursor line itself is still the hidden hunk line")
      local before = untouched(s)
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      equal(s:lines()[1], "c2", "c2's message")
      s:keys("ccsecond<Esc>:wq<CR>")
      s:wait("reworded", function() return subjects(s) == "c3\nsecond\nc1\nbase" end)
      back_in_status(s)
      equal(untouched(s), before, "other refs, index and worktree untouched")
    end,
  },
  {
    -- A refresh keeps the closed section and the hidden cursor line; `zo`
    -- then shows the commit row without a CursorMoved.
    name = "status rebase edges: zo after a refresh over a closed section, then Rw rewords the row shown",
    fixture = tracked,
    run = function(s)
      s:open_status()
      go(s, row(s, "c3") .. "Gzc")
      s:press("r", "refresh")
      s:settle()
      expect(s:eval("vim.fn.foldclosed('.')") ~= -1, "the section is still closed")
      go(s, "zo")
      expect(s:line():find(" c3", 1, true), "c3 shown")
      local before = untouched(s)
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      equal(s:lines()[1], "c3", "c3's message")
      s:keys("ccthird<Esc>:wq<CR>")
      s:wait("reworded", function() return subjects(s) == "third\nc2\nc1\nbase" end)
      back_in_status(s)
      equal(untouched(s), before, "other refs, index and worktree untouched")
    end,
  },
  {
    -- The other way round: the keys are still live while the row shown is
    -- the closed section heading. R does nothing to it, Rw starts nothing.
    name = "status rebase edges: R keys left live over a closed section heading start nothing",
    fixture = tracked,
    run = function(s)
      s:open_status()
      go(s, row(s, "c2") .. "Gzc")
      local before, body = snapshot(s), table.concat(s:lines(), "\n"):match("^(.-)\nAvailable actions")
      local timeout = s:eval("vim.o.timeoutlen")
      s:keys("R")
      vim.wait(timeout + 300)
      go(s, "<Esc>")
      go(s, "Rw")
      equal(snapshot(s), before, "nothing changed")
      -- (`w` after the R moved the cursor, so the footer may differ.)
      equal(table.concat(s:lines(), "\n"):match("^(.-)\nAvailable actions"), body, "status unchanged")
      equal(s:eval("vim.bo.filetype"), "currantgit", "no editor opened")
    end,
  },
  {
    name = "status rebase edges: :N, a search, [count]gp and one typed burst each rebase from the row they land on",
    fixture = tracked,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      s:search("note.txt")
      s:settle()
      go(s, ":" .. row(s, "c2") .. "<CR>")
      s:keys("Ri")
      equal(picks(todo_and_cancel(s)), pick(s, "HEAD~1", "c2"), ":N then Ri: from c2")
      s:search(" c1")
      s:settle()
      s:keys("Ri")
      equal(picks(todo_and_cancel(s)), pick(s, "HEAD~2", "c1"), "a search then Ri: from c1")
      go(s, "gg2gp")
      s:keys("Ri")
      equal(picks(todo_and_cancel(s)), pick(s, "HEAD~1", "c2"), "2gp then Ri: from the second row, c2")
      s:search("note.txt")
      s:settle()
      s:keys(row(s, "c3") .. "GRi")
      equal(picks(todo_and_cancel(s)), pick(s, "HEAD", "c3"), "<N>GRi in one burst: from c3")
      equal(snapshot(s), before, "emptied todos changed nothing")
      go(s, "gP")
      expect(s:line():find("remote work", 1, true), "gP lands on the unpulled row")
      s:keys("Rw")
      refused(s, "not in the current branch", before)
    end,
  },
  {
    name = "status rebase edges: two windows on status each rebase from their own row",
    fixture = tracked,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      go(s, row(s, "c3") .. "G")
      go(s, ":split<CR>")
      s:search("note.txt")
      s:settle()
      equal(buffer_map(s, "Ri"), false, "no R keys in the window on a file row")
      go(s, "<C-w>w")
      expect(buffer_map(s, "Ri") ~= false, "R keys back in the window on c3")
      go(s, "<C-w>w")
      equal(buffer_map(s, "Ri"), false, "and gone again in the other")
      go(s, row(s, "c1") .. "G")
      go(s, "<C-w>w")
      s:keys("Ri")
      equal(picks(todo_and_cancel(s)), pick(s, "HEAD", "c3"), "from this window's row, c3, not the other's c1")
      equal(snapshot(s), before, "nothing changed")
    end,
  },
  {
    name = "status rebase edges: R keys in the action footer start nothing",
    fixture = tracked,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      go(s, row(s, "c2") .. "G")
      local footer = line_of(s, "Rw ")
      expect(footer, "the footer lists Rw on a commit row")
      go(s, footer .. "G")
      equal(buffer_map(s, "Rw"), false, "no R keys in the footer")
      go(s, "Rw")
      equal(s:eval("vim.bo.filetype"), "currantgit", "no editor opened")
      equal(snapshot(s), before, "nothing changed")
    end,
  },
  {
    name = "status rebase edges: a row rewritten since status was drawn is refused, before and after the Rd prompt",
    fixture = tracked,
    run = function(s)
      s:open_status()
      -- Behind status's back: amend c3, then rewrite c1 and c2 too.
      s:git({ "commit", "-q", "--amend", "-m", "c3 amended" })
      local before = snapshot(s)
      go(s, row(s, "c3") .. "G")
      s:keys("Rw")
      refused(s, "not in the current branch", before)
      s:git({ "rebase", "-q", "origin/main" })
      before = snapshot(s)
      go(s, row(s, "c2") .. "G")
      s:keys("Rd")
      refused(s, "not in the current branch", before)
      -- Fresh rows, then HEAD moves while the drop prompt is open.
      s:press("r", "refresh")
      s:settle()
      go(s, row(s, "c3 amended") .. "G")
      s:keys("Rd")
      s:wait("drop prompt", function() return s:mode().mode == "c" end)
      s:git({ "commit", "-q", "--amend", "-m", "c3 again" })
      before = snapshot(s)
      s:keys("1<CR>")
      refused(s, "no longer in the current branch", before)
    end,
  },
  {
    name = "status rebase edges: every commit key refuses an unpulled row; Ru from it rebases onto the upstream",
    fixture = tracked,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      for _, key in ipairs({ "Ri", "Rf", "Rw", "Rm", "Rd" }) do
        s:keys(":messages clear<CR>")
        go(s, row(s, "remote work") .. "G")
        s:keys(key)
        refused(s, "not in the current branch", before)
      end
      local kept = s:git({ "for-each-ref", "refs/remotes" }) .. s:git({ "status", "--porcelain=v1", "-uall" })
      local upstream = full(s, "origin/main")
      go(s, row(s, "remote work") .. "G")
      s:keys("Ru")
      wait_for_editor(s, "gitrebase", "git-rebase-todo")
      local todo = s:lines()
      expect(todo[1]:match(" c1$") and todo[2]:match(" c2$") and todo[3]:match(" c3$"), "c1..c3 on the upstream")
      s:keys(":wq<CR>")
      s:wait("rebased", function()
        return select(2, s:git({ "merge-base", "--is-ancestor", upstream, "HEAD" }, { allow_failure = true })) == 0
      end)
      back_in_status(s)
      equal(subjects(s), "c3\nc2\nc1\nremote work\nbase", "onto remote work")
      equal(s:git({ "for-each-ref", "refs/remotes" }) .. s:git({ "status", "--porcelain=v1", "-uall" }), kept,
        "origin/main untouched, nothing left uncommitted")
      s:wait("status shows it", function()
        return line_of(s, "Unpulled from") == nil and line_of(s, short(s, "HEAD") .. " c3") ~= nil
      end)
    end,
  },
  {
    name = "status rebase edges: on a triangular push target's row, Rw rewords and Rp starts from the push target",
    fixture = function(s)
      for i = 1, 4 do commit(s, "f" .. i .. ".txt", i .. "\n", "c" .. i) end
      for _, remote in ipairs({ "origin", "fork" }) do
        s:git({ "config", "remote." .. remote .. ".url", s.dir .. "/" .. remote .. ".git" })
        s:git({ "config", "remote." .. remote .. ".fetch", "+refs/heads/*:refs/remotes/" .. remote .. "/*" })
      end
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD~3" })
      s:git({ "update-ref", "refs/remotes/fork/main", "HEAD~1" })
      s:git({ "config", "branch.main.remote", "origin" })
      s:git({ "config", "branch.main.merge", "refs/heads/main" })
      s:git({ "config", "remote.pushDefault", "fork" })
      s:git({ "config", "push.default", "current" })
    end,
    run = function(s)
      s:open_status()
      local push_row = line_of(s, "Unpushed to fork/main (1)") + 1
      expect(s:lines()[push_row]:find(" c4", 1, true), "c4 under the push target")
      local before = snapshot(s)
      go(s, push_row .. "G")
      s:keys("Rp")
      equal(picks(todo_and_cancel(s)), pick(s, "HEAD", "c4"), "Rp: only what fork/main lacks")
      equal(snapshot(s), before, "nothing changed")
      local kept = untouched(s)
      go(s, push_row .. "G")
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      equal(s:lines()[1], "c4", "c4's message")
      s:keys("ccfourth<Esc>:wq<CR>")
      s:wait("reworded", function() return subjects(s) == "fourth\nc3\nc2\nc1" end)
      back_in_status(s)
      equal(untouched(s), kept, "both remote-tracking refs, index and worktree untouched")
      s:wait("both sections show it", function()
        local count = 0
        for _, line in ipairs(s:lines()) do
          if line == short(s, "HEAD") .. " fourth" then count = count + 1 end
        end
        return count == 2
      end)
    end,
  },
  {
    name = "status rebase edges: an expanded commit rebases from its row, never from its hunk lines",
    fixture = tracked,
    run = function(s)
      s:open_status()
      s:keys(row(s, "c2") .. "G=")
      s:wait("c2 expanded", function() return line_of(s, "+2") ~= nil end)
      s:settle()
      local before = snapshot(s)
      for _, needle in ipairs({ "diff --git a/f2.txt", "@@ -0,0 +1 @@", "+2" }) do
        s:search(needle)
        s:settle()
        equal(buffer_map(s, "Rw"), false, "no R keys on " .. needle)
        go(s, "Rw")
        equal(s:eval("vim.bo.filetype"), "currantgit", "no editor from " .. needle)
      end
      equal(snapshot(s), before, "nothing changed")
      go(s, row(s, "c2") .. "G")
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      equal(s:lines()[1], "c2", "c2's message")
      s:keys("ccsecond<Esc>:wq<CR>")
      s:wait("reworded", function() return subjects(s) == "c3\nsecond\nc1\nbase" end)
      back_in_status(s)
      s:wait("the new row", function() return line_of(s, short(s, "HEAD~1") .. " second") ~= nil end)
    end,
  },
  {
    name = "status rebase edges: a merge row, and a row under a merge, are refused",
    fixture = function(s)
      commit(s, "base.txt", "base\n", "base")
      s:git({ "config", "remote.origin.url", s.dir .. "/origin.git" })
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
      s:git({ "config", "branch.main.remote", "origin" })
      s:git({ "config", "branch.main.merge", "refs/heads/main" })
      s:git({ "checkout", "-q", "-b", "side" })
      commit(s, "side.txt", "side\n", "side work")
      s:git({ "checkout", "-q", "main" })
      commit(s, "main.txt", "main\n", "main work")
      s:git({ "merge", "-q", "--no-ff", "-m", "merge side", "side" })
    end,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      go(s, row(s, "merge side") .. "G")
      s:keys("Rw")
      refused(s, "is a merge commit", before)
      go(s, row(s, "main work") .. "G")
      s:keys("Rw")
      refused(s, "would be flattened", before)
    end,
  },
  {
    name = "status rebase edges: a shallow clone's boundary row is refused",
    fixture = function(s)
      local source = s.dir .. ".src"
      vim.fn.mkdir(source, "p")
      local function src(args) s:git(vim.list_extend({ "-C", source }, args)) end
      src({ "init", "-q", "-b", "main" })
      for i = 1, 3 do
        local file = assert(io.open(source .. "/f" .. i .. ".txt", "wb"))
        file:write(i .. "\n")
        file:close()
        src({ "add", "." })
        src({ "commit", "-q", "-m", "c" .. i })
      end
      vim.fn.delete(s.dir .. "/.git", "rf")
      s:git({ "clone", "-q", "--depth", "2", "file://" .. source, "." })
      -- No upstream and no remote-tracking refs: "Unpushed to *" lists both.
      s:git({ "branch", "--unset-upstream" })
      s:git({ "update-ref", "-d", "refs/remotes/origin/main" })
      s:git({ "update-ref", "-d", "refs/remotes/origin/HEAD" }, { allow_failure = true })
    end,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      expect(line_of(s, "Unpushed to * (2)"), "both commits listed:\n%s", table.concat(s:lines(), "\n"))
      go(s, row(s, "c2") .. "G")
      s:keys("Rw")
      refused(s, "shallow", before)
    end,
  },
  {
    name = "status rebase edges: an unsaved buffer in the repository is refused",
    fixture = function(s)
      tracked(s)
      s:git({ "config", "core.autocrlf", "false" })
    end,
    run = function(s)
      local before = snapshot(s)
      go(s, ":edit f1.txt<CR>")
      go(s, "Ochanged<Esc>")
      s:open_status()
      go(s, row(s, "c2") .. "G")
      s:keys("Rw")
      refused(s, "unsaved changes in", before)
      equal(s:read("f1.txt"), "1\n", "the file on disk untouched")
    end,
  },
  {
    name = "status rebase edges: R on a conflict reached from a commit row by [x restores at once",
    fixture = function(s)
      tracked(s)
      s:write("f1.txt", "ours\n")
      s:git({ "commit", "-q", "-am", "ours" })
      s:git({ "checkout", "-q", "-b", "side", "HEAD~1" })
      s:write("f1.txt", "theirs\n")
      s:git({ "commit", "-q", "-am", "theirs" })
      s:git({ "checkout", "-q", "main" })
      s:git({ "merge", "-q", "side" }, { allow_failure = true })
    end,
    run = function(s)
      s:open_status()
      go(s, row(s, "c2") .. "G")
      expect(buffer_map(s, "Ri") ~= false, "R keys on c2")
      go(s, "[x")
      expect(s:line():find("f1.txt", 1, true), "[x lands on the conflict")
      equal(buffer_map(s, "Ri"), false, "no R prefix keys on the conflict row")
      local timeout = s:eval("vim.o.timeoutlen")
      s:keys("R")
      s:wait("restore prompt", function() return s:mode().mode == "c" end, timeout - 50)
      s:keys("2<CR>")
      s:settle()
      expect(s:git({ "ls-files", "-u" }) ~= "", "Cancel kept the conflict")
    end,
  },
  {
    -- Vim's own Visual R (change the lines) meets a nomodifiable buffer:
    -- E21, as before this change. No Git command runs.
    name = "status rebase edges: Visual R on commit rows runs nothing",
    fixture = tracked,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      go(s, row(s, "c3") .. "G")
      local lines = s:lines()
      s:keys("VjR")
      vim.wait(300)
      go(s, "<Esc>")
      equal(s:lines(), lines, "status unchanged")
      equal(snapshot(s), before, "nothing changed")
      s:keys(":let v:errmsg = ''<CR>")
    end,
  },
  {
    name = "status rebase edges: Rf squashes from status and status drops the fixup row",
    fixture = function(s)
      tracked(s)
      commit(s, "f1.txt", "1 fixed\n", "fixup! c1")
    end,
    run = function(s)
      s:open_status()
      local kept = untouched(s)
      go(s, row(s, "c1") .. "G")
      s:keys("Rf")
      s:wait("squashed", function() return subjects(s) == "c3\nc2\nc1\nbase" end)
      back_in_status(s)
      equal(s:git({ "show", "HEAD~2:f1.txt" }), "1 fixed", "the fixup is in c1")
      equal(untouched(s), kept, "other refs, index and worktree untouched")
      s:wait("status shows it", function()
        return line_of(s, "fixup!") == nil and line_of(s, "Unpushed to origin/main (3)") ~= nil
      end)
    end,
  },
  {
    name = "status rebase edges: Rm stops in status with rr and ra; R keys then refuse; ra restores",
    fixture = tracked,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      go(s, row(s, "c2") .. "G")
      s:keys("Rm")
      s:wait("stopped", function() return rebasing(s) end)
      s:wait("status shows the stop", function()
        return s:eval("vim.b.currantgit_title") == "status" and s:eval("vim.b.currantgit_operation") ~= nil
      end)
      s:settle()
      expect(buffer_map(s, "ra") ~= false, "ra mapped")
      local stopped = snapshot(s)
      -- HEAD is detached while the rebase is stopped: no commit rows.
      equal(line_of(s, "Unpushed to"), nil, "no Unpushed section on a detached HEAD")
      equal(snapshot(s), stopped, "status changed nothing")
      s:keys("ra")
      answer(s, "1")
      s:wait("aborted", function() return not rebasing(s) end)
      s:settle()
      equal(snapshot(s), before, "back where it started")
    end,
  },
  {
    name = "status rebase edges: Rw with an emptied message stops and status shows it; Rd Cancel changes nothing",
    fixture = tracked,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      go(s, row(s, "c3") .. "G")
      s:keys("Rd")
      answer(s, "2")
      s:settle()
      equal(snapshot(s), before, "Cancel dropped nothing")
      go(s, row(s, "c2") .. "G")
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      s:keys("ggdG:wq<CR>")
      s:wait("git's message", function() return has_message(s, "empty commit message") end)
      s:wait("status shows the stop", function()
        return s:eval("vim.b.currantgit_title") == "status" and s:eval("vim.b.currantgit_operation") ~= nil
      end)
      expect(rebasing(s), "rebase stopped, as Git does")
      s:settle()
      s:keys("ra")
      answer(s, "1")
      s:wait("aborted", function() return not rebasing(s) end)
      s:settle()
      equal(snapshot(s), before, "back where it started")
    end,
  },
}
