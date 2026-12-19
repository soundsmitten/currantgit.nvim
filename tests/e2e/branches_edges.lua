-- Branch surface edge cases from the adversarial pass (docs/iterations/0036):
-- names Git would read as options or shorthands, collisions with tags,
-- remotes and paths, worktrees, detached and unborn HEAD, races between
-- drawing and acting, and unsaved buffers. Verdicts come from real Git and
-- the filesystem, never from CurrantGit.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end
local function has_message(s, text) return messages(s):find(text, 1, true) ~= nil end
local function clear_err(s) s:keys(':let v:errmsg = ""<CR>') end
local function head_ref(s) return s:git({ "symbolic-ref", "-q", "HEAD" }, { allow_failure = true }) end
local function rev(s, ref) return (s:git({ "rev-parse", "--verify", "-q", ref }, { allow_failure = true })) end
local function exists(s, ref)
  local _, code = s:git({ "rev-parse", "--verify", "-q", ref }, { allow_failure = true })
  return code == 0
end
local function refs(s) return s:git({ "for-each-ref", "--format=%(refname) %(objectname)" }) end

local function find_line(s, pattern)
  for _, line in ipairs(s:lines()) do
    if line:match(pattern) then return line end
  end
end
local function count_lines(s, pattern)
  local n = 0
  for _, line in ipairs(s:lines()) do
    if line:match(pattern) then n = n + 1 end
  end
  return n
end

local function answer(s, choice)
  s:wait("confirmation prompt", function() return s:mode().mode == "c" end)
  s:keys(choice .. "<CR>")
end

local function base(s)
  s:write("f.txt", "one\n")
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "base" })
  s:git({ "branch", "side" })
  s:write("f.txt", "two\n")
  s:git({ "commit", "-q", "-am", "main second" })
end

local function with_origin(s, name)
  local origin = s.dir .. "-origin"
  vim.fn.mkdir(origin, "p")
  s:git({ "init", "-q", "--bare", origin })
  s:git({ "remote", "add", name or "origin", origin })
  return origin
end

local function open_branches(s)
  s:keys(":Git branch<CR>")
  s:wait("branch surface", function()
    return s:eval("vim.b.currantgit_title") == "branches"
      and (find_line(s, "^Local") ~= nil or find_line(s, "^Remote") ~= nil or find_line(s, "no branches") ~= nil)
  end)
  s:settle()
end

local function on_branch(s, name) s:search(" " .. name .. " ") end

-- Snapshot of everything a branch action must not touch: refs, HEAD, index
-- and worktree.
local function snapshot(s)
  return {
    refs = refs(s),
    head = s:git({ "rev-parse", "--symbolic-full-name", "HEAD" }, { allow_failure = true }),
    status = s:git({ "status", "--porcelain=v1", "--untracked-files=all" }),
    index = s:git({ "ls-files", "-s" }),
    f = s:read("f.txt"),
  }
end

return {
  {
    -- `git switch --no-guess --orphan=evil` is an option, not a branch name:
    -- it creates an orphan branch and removes every tracked file. A branch
    -- whose name starts with "-" can exist (update-ref, a fetch) even though
    -- `git branch` refuses to create one.
    name = "branches edge: coo never passes a dash-named branch as an option",
    fixture = function(s)
      base(s)
      s:git({ "update-ref", "refs/heads/--orphan=evil", "HEAD" })
      s:git({ "update-ref", "refs/heads/--detach", "side" })
      s:git({ "update-ref", "refs/heads/-", "side" })
      -- "-" is shorthand for @{-1} in switch, even after "--".
      s:git({ "checkout", "-q", "side" })
      s:git({ "checkout", "-q", "main" })
    end,
    run = function(s)
      local before = snapshot(s)
      open_branches(s)
      for _, name in ipairs({ "--orphan=evil", "--detach", "-" }) do
        on_branch(s, name)
        s:keys("coo")
        s:settle()
        clear_err(s)
        equal(snapshot(s), before, "coo on " .. name .. " changes nothing")
        expect(has_message(s, "would read a name starting with - as an option"), "refusal explains why")
      end
      expect(s:read("f.txt") == "two\n", "tracked files still on disk")
    end,
  },
  {
    name = "branches edge: X deletes a dash-named branch by its own name only",
    fixture = function(s)
      base(s)
      s:git({ "update-ref", "refs/heads/-D", "side" })
      s:git({ "update-ref", "refs/heads/-", "side" })
      s:git({ "checkout", "-q", "side" })
      s:git({ "checkout", "-q", "main" })
    end,
    run = function(s)
      open_branches(s)
      on_branch(s, "-D")
      s:keys("X")
      answer(s, "1")
      s:wait("-D deleted", function() return not exists(s, "refs/heads/-D") end)
      s:settle()
      on_branch(s, "-")
      s:keys("X")
      answer(s, "1")
      s:wait("- deleted", function() return not exists(s, "refs/heads/-") end)
      s:settle()
      expect(exists(s, "refs/heads/side"), "the previous branch (@{-1}) survives")
      expect(exists(s, "refs/heads/main"), "main survives")
    end,
  },
  {
    name = "branches edge: names shared with a tag, a remote and a remote branch act on the local branch",
    fixture = function(s)
      base(s)
      with_origin(s)
      s:git({ "push", "-q", "origin", "side:feat" })
      s:git({ "tag", "v1", "main" })
      s:git({ "branch", "v1", "side" })
      s:git({ "remote", "add", "mirror", s.dir .. "-origin" })
      s:git({ "branch", "mirror", "side" })
      s:git({ "branch", "origin/feat", "side" })
      s:git({ "branch", "f.txt", "side" })
    end,
    run = function(s)
      open_branches(s)
      expect(find_line(s, "^  origin/feat ") and count_lines(s, " origin/feat ") == 2,
        "local origin/feat and remote origin/feat are both listed")
      on_branch(s, "f.txt")
      s:keys("coo")
      s:wait("on branch f.txt", function() return head_ref(s) == "refs/heads/f.txt" end)
      s:wait("re-rendered", function() return find_line(s, "^%* f%.txt ") ~= nil end)
      s:settle()
      equal(s:read("f.txt"), "one\n", "a branch named like a path is switched to, not a file restore")
      on_branch(s, "origin/feat")
      s:keys("coo")
      s:wait("on local origin/feat", function() return head_ref(s) == "refs/heads/origin/feat" end)
      s:wait("re-rendered", function() return find_line(s, "^%* origin/feat ") ~= nil end)
      s:settle()
      expect(not exists(s, "refs/heads/feat"), "the local row did not create a tracking branch")
      s:git({ "switch", "-q", "main" })
      s:keys("r")
      s:wait("main current", function() return find_line(s, "^%* main ") ~= nil end)
      s:settle()
      local tag = rev(s, "refs/tags/v1")
      for _, name in ipairs({ "v1", "mirror", "origin/feat" }) do
        on_branch(s, name)
        s:keys("X")
        answer(s, "1")
        s:wait(name .. " deleted", function() return not exists(s, "refs/heads/" .. name) end)
        s:settle()
      end
      equal(rev(s, "refs/tags/v1"), tag, "tag v1 untouched")
      expect(exists(s, "refs/remotes/origin/feat"), "remote-tracking origin/feat untouched")
      equal(s:git({ "remote" }), "mirror\norigin", "both remotes still configured")
    end,
  },
  {
    name = "branches edge: unicode, slash and @ names switch, create and render",
    fixture = function(s)
      base(s)
      s:git({ "branch", "feat/ünï-çødé", "side" })
    end,
    run = function(s)
      open_branches(s)
      local row = find_line(s, "^  feat/ünï%-çødé ")
      expect(row, "unicode row listed")
      expect(row:find(s:git({ "rev-parse", "--short=7", "side" }), 1, true), "unicode row shows its commit")
      on_branch(s, "feat/ünï-çødé")
      s:keys("coo")
      s:wait("switched", function() return head_ref(s) == "refs/heads/feat/ünï-çødé" end)
      s:wait("re-rendered", function() return find_line(s, "^%* feat/ünï%-çødé ") ~= nil end)
      s:settle()
      on_branch(s, "main")
      s:keys("cb")
      s:wait("name prompt", function() return s:mode().mode == "c" end)
      s:keys("user@host/x<CR>")
      s:wait("created", function() return exists(s, "refs/heads/user@host/x") end)
      equal(rev(s, "user@host/x"), rev(s, "main"), "created at main")
      equal(head_ref(s), "refs/heads/feat/ünï-çødé", "creating does not switch")
    end,
  },
  {
    -- `git help switch` says --track derives the name from the remote's
    -- refspec ("hack" from origin/hack). Git 2.50 instead strips only up to
    -- the first slash: remote "a/b" + feat gives "b/feat".
    name = "branches edge: coo on a branch of a remote whose name has a slash creates the branch's own name",
    fixture = function(s)
      base(s)
      with_origin(s, "a/b")
      s:git({ "push", "-q", "a/b", "side:feat" })
    end,
    run = function(s)
      open_branches(s)
      expect(find_line(s, "^  a/b/feat "), "remote row a/b/feat listed")
      on_branch(s, "a/b/feat")
      s:keys("coo")
      s:wait("switched", function() return head_ref(s) ~= "refs/heads/main" end)
      s:settle()
      equal(head_ref(s), "refs/heads/feat", "local branch is named feat")
      equal(s:git({ "rev-parse", "--abbrev-ref", "feat@{upstream}" }, { allow_failure = true }), "a/b/feat",
        "feat tracks a/b/feat")
    end,
  },
  {
    name = "branches edge: cb on a remote row creates a tracking branch without switching",
    fixture = function(s)
      base(s)
      with_origin(s)
      s:git({ "push", "-q", "origin", "side:feat" })
    end,
    run = function(s)
      open_branches(s)
      on_branch(s, "origin/feat")
      s:keys("cb")
      s:wait("name prompt", function() return s:mode().mode == "c" end)
      s:keys("mine<CR>")
      s:wait("mine created", function() return exists(s, "refs/heads/mine") end)
      equal(rev(s, "mine"), rev(s, "origin/feat"), "mine at origin/feat")
      equal(s:git({ "rev-parse", "--abbrev-ref", "mine@{upstream}" }), "origin/feat", "mine tracks origin/feat")
      equal(head_ref(s), "refs/heads/main", "still on main")
      s:wait("mine listed with its upstream", function() return find_line(s, "^  mine .*%[origin/feat%]") ~= nil end)
    end,
  },
  {
    name = "branches edge: a branch checked out in another worktree is neither switched to nor deleted",
    fixture = base,
    run = function(s)
      local wt = s.dir .. "-wt"
      s:git({ "worktree", "add", "-q", wt, "side" })
      local before = snapshot(s)
      open_branches(s)
      on_branch(s, "side")
      expect(s:line():match("^%+ side "), "side marked as checked out elsewhere")
      expect(not table.concat(s:lines(), "\n"):find("coo", 1, true), "coo not offered for it")
      s:keys("X")
      s:settle()
      equal(s:mode().mode, "n", "no delete prompt for a branch checked out elsewhere")
      s:keys("coo")
      s:settle()
      clear_err(s)
      equal(snapshot(s), before, "this worktree and every ref unchanged")
      equal(s:git({ "-C", wt, "symbolic-ref", "HEAD" }), "refs/heads/side", "the other worktree still on side")
    end,
  },
  {
    name = "branches edge: inside a linked worktree, its own branch is current and main's is elsewhere",
    fixture = function(s)
      base(s)
      local wt = s.dir .. "-wt"
      s:git({ "worktree", "add", "-q", wt, "side" })
      s.main_dir = s.dir
      s.dir = wt
    end,
    run = function(s)
      open_branches(s)
      expect(find_line(s, "^%* side "), "side is current in this worktree")
      expect(find_line(s, "^%+ main "), "main is marked as checked out elsewhere")
      on_branch(s, "main")
      s:keys("X")
      s:settle()
      equal(s:mode().mode, "n", "no delete prompt for main")
      expect(exists(s, "refs/heads/main"), "main kept")
      s:git({ "branch", "extra", "main" })
      s:keys("r")
      s:wait("extra listed", function() return find_line(s, "^  extra ") ~= nil end)
      on_branch(s, "extra")
      s:keys("coo")
      s:wait("worktree switched to extra", function() return head_ref(s) == "refs/heads/extra" end)
      equal(s:git({ "-C", s.main_dir, "symbolic-ref", "HEAD" }), "refs/heads/main", "main worktree untouched")
    end,
  },
  {
    name = "branches edge: detached HEAD lists no current branch and coo attaches",
    fixture = function(s)
      base(s)
      s:git({ "checkout", "-q", "--detach", "HEAD~1" })
    end,
    run = function(s)
      open_branches(s)
      expect(not find_line(s, "^%*"), "no row marked current")
      expect(s:line():match("^  main ") or s:line():match("^  side "), "cursor starts on a local branch")
      on_branch(s, "main")
      s:keys("coo")
      s:wait("attached to main", function() return head_ref(s) == "refs/heads/main" end)
      s:wait("re-rendered", function() return find_line(s, "^%* main ") ~= nil end)
    end,
  },
  {
    name = "branches edge: an unborn repository opens and switches to a remote branch",
    fixture = function(s)
      local other = s.dir .. "-seed"
      vim.fn.mkdir(other, "p")
      vim.system({ "git", "-C", other, "init", "-q", "-b", "main" }):wait()
      local origin = with_origin(s)
      vim.fn.writefile({ "seed" }, other .. "/seed.txt")
      local env = { GIT_CONFIG_NOSYSTEM = "1", GIT_AUTHOR_NAME = "x", GIT_AUTHOR_EMAIL = "x@x",
        GIT_COMMITTER_NAME = "x", GIT_COMMITTER_EMAIL = "x@x" }
      vim.system({ "git", "-C", other, "add", "." }, { env = env }):wait()
      vim.system({ "git", "-C", other, "commit", "-q", "-m", "seed" }, { env = env }):wait()
      vim.system({ "git", "-C", other, "push", "-q", origin, "main:feat" }, { env = env }):wait()
    end,
    run = function(s)
      open_branches(s)
      expect(not find_line(s, "^Local"), "no local section yet")
      s:git({ "fetch", "-q", "origin" })
      s:keys("r")
      s:wait("remote listed", function() return find_line(s, "^  origin/feat ") ~= nil end)
      on_branch(s, "origin/feat")
      s:keys("coo")
      s:wait("on feat", function() return head_ref(s) == "refs/heads/feat" end)
      equal(s:read("seed.txt"), "seed\n", "feat checked out")
    end,
  },
  {
    name = "branches edge: an empty repository says so without errors",
    fixture = function() end,
    run = function(s)
      open_branches(s)
      expect(find_line(s, "^  no branches$"), "empty state shown")
      s:keys("cooXcb")
      s:settle()
      s:keys("<Esc>")
      s:settle()
      equal(s:git({ "for-each-ref" }), "", "still no refs")
    end,
  },
  {
    name = "branches edge: a bare repository refuses cleanly",
    fixture = function(s)
      vim.fn.delete(s.dir .. "/.git", "rf")
      s:git({ "init", "-q", "--bare", "-b", "main" })
    end,
    run = function(s)
      s:keys(":Git branch<CR>")
      s:wait("refusal", function() return has_message(s, "work tree") end)
      s:settle()
      clear_err(s)
      equal(s:eval("require('currantgit').errors()"), {}, "no Lua error")
    end,
  },
  {
    name = "branches edge: X refuses when the branch moves while the force prompt is open",
    fixture = function(s)
      base(s)
      s:git({ "checkout", "-q", "-b", "topic" })
      s:write("t.txt", "t\n")
      s:git({ "add", "t.txt" })
      s:git({ "commit", "-q", "-m", "topic work" })
      s:git({ "checkout", "-q", "main" })
    end,
    run = function(s)
      open_branches(s)
      on_branch(s, "topic")
      s:keys("X")
      answer(s, "1")
      s:wait("force prompt", function() return s:mode().mode == "c" end)
      -- Someone commits more onto topic while the question is on screen.
      s:git({ "update-ref", "refs/heads/topic", "side" })
      local moved = rev(s, "topic")
      s:keys("1<CR>")
      s:wait("refusal", function() return has_message(s, "changed since") end)
      s:settle()
      equal(rev(s, "topic"), moved, "topic kept at its new commit")
    end,
  },
  {
    -- An asynchronous picker (dressing, snacks, telescope) leaves the editor
    -- free while it waits; a :cd to another repository meanwhile must not
    -- move the action there.
    name = "branches edge: X and cb answered after :cd to another repository act on the original one",
    fixture = function(s)
      base(s)
      local other = s.dir .. "-other"
      vim.fn.mkdir(other, "p")
      s.other = other
      local env = { GIT_CONFIG_NOSYSTEM = "1", GIT_CONFIG_GLOBAL = "/dev/null", GIT_AUTHOR_NAME = "x",
        GIT_AUTHOR_EMAIL = "x@x", GIT_COMMITTER_NAME = "x", GIT_COMMITTER_EMAIL = "x@x" }
      vim.system({ "git", "-C", other, "init", "-q", "-b", "main" }):wait()
      vim.system({ "git", "-C", other, "commit", "-q", "--allow-empty", "-m", "o" }, { env = env }):wait()
      vim.system({ "git", "-C", other, "branch", "side" }, { env = env }):wait()
    end,
    run = function(s)
      local other_refs = s:git({ "-C", s.other, "for-each-ref" })
      open_branches(s)
      s:keys(":lua vim.ui.select = function(items, _, cb) _G.pick = function(i) cb(items[i], i) end end<CR>")
      s:keys(":lua vim.ui.input = function(_, cb) _G.give = cb end<CR>")
      on_branch(s, "side")
      s:keys("X")
      s:wait("picker pending", function() return s:eval("_G.pick ~= nil") end)
      s:keys(":cd " .. vim.fn.fnameescape(s.other) .. "<CR>")
      s:keys(":lua _G.pick(1)<CR>")
      s:wait("side deleted here", function() return not exists(s, "refs/heads/side") end)
      s:settle()
      on_branch(s, "main")
      s:keys("cb")
      s:wait("input pending", function() return s:eval("_G.give ~= nil") end)
      s:keys(":lua _G.give('fresh')<CR>")
      s:wait("fresh created here", function() return exists(s, "refs/heads/fresh") end)
      s:settle()
      equal(s:git({ "-C", s.other, "for-each-ref" }), other_refs, "the other repository untouched")
    end,
  },
  {
    name = "branches edge: coo with conflicting local changes leaves everything in place",
    fixture = function(s)
      base(s)
      s:write("f.txt", "local edit\n")
      s:write("u.txt", "untracked\n")
    end,
    run = function(s)
      local before = snapshot(s)
      open_branches(s)
      on_branch(s, "side")
      s:keys("coo")
      s:wait("Git's refusal", function() return has_message(s, "overwritten") end)
      s:settle()
      clear_err(s)
      equal(snapshot(s), before, "HEAD, index and worktree unchanged")
      equal(s:read("u.txt"), "untracked\n", "untracked file kept")
    end,
  },
  {
    -- The unsaved-buffer guard must not depend on the file existing on disk:
    -- a new, unwritten buffer for a path the target branch has would
    -- overwrite the target's version on the next :w.
    name = "branches edge: coo refuses over an unsaved buffer whose file is not on disk yet",
    fixture = function(s)
      base(s)
      s:git({ "checkout", "-q", "side" })
      s:write("new.txt", "from side\n")
      s:git({ "add", "new.txt" })
      s:git({ "commit", "-q", "-m", "side adds new.txt" })
      s:git({ "checkout", "-q", "main" })
    end,
    run = function(s)
      s:keys(":edit new.txt<CR>")
      s:wait("new.txt open", function() return s:eval("vim.fn.expand('%:t')") == "new.txt" end)
      s:keys("imine<Esc>")
      open_branches(s)
      on_branch(s, "side")
      s:keys("coo")
      s:settle()
      equal(head_ref(s), "refs/heads/main", "still on main")
      expect(has_message(s, "unsaved changes"), "refusal names the unsaved buffer")
    end,
  },
  {
    name = "branches edge: a gone upstream is shown and the branch can still be deleted",
    fixture = function(s)
      base(s)
      with_origin(s)
      s:git({ "push", "-q", "-u", "origin", "side" })
      s:git({ "push", "-q", "origin", "--delete", "side" })
    end,
    run = function(s)
      open_branches(s)
      expect(find_line(s, "^  side .*%[origin/side: gone%]"), "gone upstream shown")
      on_branch(s, "side")
      s:keys("X")
      answer(s, "1")
      s:wait("side deleted", function() return not exists(s, "refs/heads/side") end)
    end,
  },
  {
    name = "branches edge: two thousand branches open and act",
    fixture = function(s)
      base(s)
      local commit = s:git({ "rev-parse", "HEAD" })
      local lines = {}
      for i = 1, 2000 do lines[#lines + 1] = ("create refs/heads/bulk/%04d %s"):format(i, commit) end
      vim.system({ "git", "-C", s.dir, "update-ref", "--stdin" }, { stdin = table.concat(lines, "\n") .. "\n" }):wait()
    end,
    run = function(s)
      open_branches(s)
      expect(find_line(s, "^Local %(2002%)$"), "all local branches counted")
      on_branch(s, "bulk/2000")
      s:keys("X")
      answer(s, "1")
      s:wait("bulk/2000 deleted", function() return not exists(s, "refs/heads/bulk/2000") end)
      s:wait("re-rendered", function() return find_line(s, "^Local %(2001%)$") ~= nil end)
      expect(exists(s, "refs/heads/bulk/1999"), "neighbour kept")
    end,
  },
  {
    name = "branches edge: actions on a closed fold and with a count touch nothing extra",
    fixture = function(s)
      base(s)
      s:git({ "branch", "a1", "side" })
      s:git({ "branch", "a2", "side" })
    end,
    run = function(s)
      local before = snapshot(s)
      open_branches(s)
      s:search("Local (4)")
      s:keys("zc")
      s:wait("folded", function() return s:eval("vim.fn.foldclosed('.')") ~= -1 end)
      s:keys("coo")
      s:settle()
      s:keys("X")
      s:settle()
      equal(s:mode().mode, "n", "no prompt from a folded section")
      equal(snapshot(s), before, "nothing changed from a folded section")
      s:keys("zR")
      on_branch(s, "a1")
      s:keys("3X")
      answer(s, "1")
      s:wait("a1 deleted", function() return not exists(s, "refs/heads/a1") end)
      s:settle()
      equal(s:mode().mode, "n", "a count does not repeat the prompt")
      expect(exists(s, "refs/heads/a2"), "the next branch is kept")
      equal(count_lines(s, "^Available actions$"), 1, "one discovery footer after refresh")
    end,
  },
  {
    name = "branches edge: control characters in a subject stay on one row",
    fixture = function(s)
      base(s)
      local tree = s:git({ "rev-parse", "HEAD^{tree}" })
      local message = s.dir .. "-msg"
      vim.fn.writefile({ "bell\7 esc\27[31m red\r cr\tend" }, message)
      local commit = s:git({ "commit-tree", tree, "-p", "HEAD", "-F", message })
      s:git({ "branch", "odd", commit })
    end,
    run = function(s)
      open_branches(s)
      expect(find_line(s, "^Local %(3%)$"), "three local branches")
      local row = find_line(s, "^  odd ")
      expect(row and row:find("end", 1, true), "subject rendered on the odd row")
      expect(not row:find("%c"), "no control characters reach the buffer")
      equal(count_lines(s, "^  side "), 1, "rows after it are intact")
    end,
  },
}
