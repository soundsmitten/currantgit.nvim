-- Worktree surface edge cases from the adversarial pass (docs/iterations/0039):
-- unusual paths, nested and symlinked worktrees, bare repositories, races
-- between drawing and confirming, names Git would read as options or
-- shorthands, and buffers under a worktree. Verdicts come from real Git and
-- the filesystem, never from CurrantGit.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end
local function has_message(s, text) return messages(s):find(text, 1, true) ~= nil end
local function real(path) return vim.uv.fs_realpath(path) or path end
local function exists(path) return vim.uv.fs_stat(path) ~= nil end

local function find_line(s, text)
  for _, line in ipairs(s:lines()) do
    if line:find(text, 1, true) then return line end
  end
end

local function answer(s, choice)
  s:wait("confirmation prompt", function() return s:mode().mode == "c" end)
  s:keys(choice .. "<CR>")
end

-- Worktree paths as Git lists them (porcelain -z, so any byte survives).
local function listed(s, dir)
  local out = vim.system({ "git", "-C", dir or s.dir, "worktree", "list", "--porcelain", "-z" }, { text = true }):wait()
  local paths = {}
  for field in (out.stdout or ""):gmatch("([^%z]*)%z") do
    local path = field:match("^worktree (.+)$")
    if path then paths[#paths + 1] = real(path) end
  end
  return paths
end
local function is_listed(s, path, dir) return vim.tbl_contains(listed(s, dir), real(path)) end
local function git_in(s, dir, args, opts)
  return s:git(vim.list_extend({ "-C", dir }, args), opts)
end

local function base(s)
  s:write("f.txt", "one\n")
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "base" })
end

local function open_worktrees(s)
  local mark = s:render_mark()
  s:keys(":Git worktree<CR>")
  s:wait("worktree surface", function()
    local now = s:render_mark()
    return (now[1] ~= mark[1] or now[2] > mark[2])
      and s:eval("vim.b.currantgit_title") == "worktrees" and find_line(s, "Worktrees") ~= nil
  end)
  s:settle()
end

local function on_worktree(s, suffix)
  s:search(vim.fs.basename(s.dir) .. suffix .. " ")
end

local function no_prompt(s, what)
  s:keys("X")
  s:settle()
  equal(s:mode().mode, "n", "no prompt on " .. what)
end

local function write_file(path, text)
  vim.fn.mkdir(vim.fs.dirname(path), "p")
  local file = assert(io.open(path, "wb"))
  file:write(text)
  file:close()
end

return {
  -- Git deletes the directory recursively once `git status` inside it is
  -- clean. A worktree nested in an ignored directory of another is not
  -- "untracked" there, so removing the outer one takes the inner one, and
  -- its uncommitted work, with it (git 2.50.1).
  {
    name = "worktrees edge: X refuses a worktree that has another worktree inside it",
    fixture = function(s)
      base(s)
      s:write(".gitignore", "nest/\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "ignore nest" })
      s:git({ "worktree", "add", "-q", "-b", "outer", s.dir .. "-outer" })
      s:git({ "worktree", "add", "-q", "-b", "inner", s.dir .. "-outer/nest/inner" })
      write_file(s.dir .. "-outer/nest/inner/precious.txt", "uncommitted work\n")
    end,
    run = function(s)
      local outer, inner = s.dir .. "-outer", s.dir .. "-outer/nest/inner"
      equal(git_in(s, outer, { "status", "--porcelain" }), "", "the outer worktree looks clean to Git")
      open_worktrees(s)
      on_worktree(s, "-outer")
      s:keys("X")
      -- Refused before or after the confirmation; answer it if it comes.
      s:wait("prompt or refusal", function() return s:mode().mode == "c" or has_message(s, "is at or inside it") end)
      if s:mode().mode == "c" then s:keys("1<CR>") end
      s:wait("refusal", function() return has_message(s, "is at or inside it") end)
      s:settle()
      expect(exists(inner .. "/precious.txt"), "the inner worktree's uncommitted file survived")
      expect(is_listed(s, outer) and is_listed(s, inner), "both worktrees still listed")
    end,
  },
  {
    name = "worktrees edge: X keeps ignored files on Cancel; Git deletes them on confirm",
    fixture = function(s)
      base(s)
      s:write(".gitignore", "*.env\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "ignore env" })
      s:git({ "worktree", "add", "-q", "-b", "feat", s.dir .. "-feat" })
      write_file(s.dir .. "-feat/.env", "SECRET=1\n")
    end,
    run = function(s)
      local path = s.dir .. "-feat"
      open_worktrees(s)
      on_worktree(s, "-feat")
      s:keys("X")
      answer(s, "2")
      s:settle()
      expect(exists(path .. "/.env") and is_listed(s, path), "Cancel keeps the worktree and its ignored file")
      on_worktree(s, "-feat")
      s:keys("X")
      answer(s, "1")
      s:wait("removed", function() return not is_listed(s, path) end)
      expect(not exists(path), "Git removed the directory, ignored file included (the prompt says so)")
      expect(is_listed(s, s.dir), "main worktree untouched")
    end,
  },
  {
    name = "worktrees edge: a path with spaces and unicode is listed, opened and removed exactly",
    fixture = function(s)
      base(s)
      s:git({ "worktree", "add", "-q", "-b", "sp", s.dir .. "-sp ace é" })
      s:git({ "worktree", "add", "-q", "-b", "decoy", s.dir .. "-sp" })
    end,
    run = function(s)
      local path, decoy = s.dir .. "-sp ace é", s.dir .. "-sp"
      open_worktrees(s)
      on_worktree(s, "-sp ace é")
      s:keys("<CR>")
      s:wait("status of that worktree", function()
        return s:eval("vim.b.currantgit_title") == "status" and real(s:eval("vim.b.currantgit_root")) == real(path)
      end)
      expect(find_line(s, "Branch: sp"), "status names its branch")
      open_worktrees(s)
      on_worktree(s, "-sp ace é")
      s:keys("X")
      answer(s, "1")
      s:wait("removed", function() return not is_listed(s, path) end)
      expect(not exists(path), "its directory is gone")
      expect(exists(decoy) and is_listed(s, decoy), "the worktree with a prefix of its name is kept")
    end,
  },
  {
    name = "worktrees edge: a path with a newline is shown on one row and removed exactly",
    fixture = function(s)
      base(s)
      s:git({ "worktree", "add", "-q", "-b", "nl", s.dir .. "-n\nl" })
      s:git({ "worktree", "add", "-q", "-b", "decoy", s.dir .. "-n" })
    end,
    run = function(s)
      local path, decoy = s.dir .. "-n\nl", s.dir .. "-n"
      open_worktrees(s)
      expect(find_line(s, vim.fs.basename(s.dir) .. "-n l "), "the newline is shown as a space")
      on_worktree(s, "-n l")
      s:keys("<CR>")
      s:wait("status of that worktree", function()
        return s:eval("vim.b.currantgit_title") == "status" and real(s:eval("vim.b.currantgit_root")) == real(path)
      end)
      open_worktrees(s)
      on_worktree(s, "-n l")
      s:keys("X")
      answer(s, "1")
      s:wait("removed", function() return not is_listed(s, path) end)
      expect(exists(decoy) and is_listed(s, decoy), "the worktree at the path before the newline is kept")
    end,
  },
  -- Without a branch, `git worktree add` names the branch after the
  -- directory and runs `git branch --quiet <basename> HEAD` with no `--`:
  -- a directory "-D" ran `git branch -D HEAD` (git 2.50.1).
  {
    name = "worktrees edge: cn refuses a directory name Git would pass to git branch as an option",
    fixture = function(s)
      base(s)
      s:git({ "update-ref", "refs/heads/HEAD", "main" })
    end,
    run = function(s)
      open_worktrees(s)
      s:keys("cn")
      s:wait("path prompt", function() return s:mode().mode == "c" end)
      s:keys("<C-u>../-D<CR>")
      s:wait("refusal", function() return has_message(s, "starts with") end)
      s:settle()
      local _, code = s:git({ "rev-parse", "--verify", "-q", "refs/heads/HEAD" }, { allow_failure = true })
      equal(code, 0, "refs/heads/HEAD was not deleted")
      equal(#listed(s), 1, "no worktree added")
      expect(not exists(vim.fs.dirname(s.dir) .. "/-D"), "no directory created")
    end,
  },
  {
    name = "worktrees edge: cn with an existing directory, an absolute path, ~ and an empty answer",
    fixture = function(s)
      base(s)
      write_file(s.dir .. "-taken/keep.txt", "keep\n")
    end,
    run = function(s)
      open_worktrees(s)
      s:keys("cn")
      s:wait("path prompt", function() return s:mode().mode == "c" end)
      s:keys("<C-u>../" .. vim.fs.basename(s.dir) .. "-taken<CR>")
      s:wait("Git's refusal", function() return has_message(s, "already exists") end)
      s:settle()
      equal(#listed(s), 1, "nothing added over an existing directory")
      expect(exists(s.dir .. "-taken/keep.txt"), "its file kept")
      s:keys("cn")
      s:wait("path prompt", function() return s:mode().mode == "c" end)
      s:keys("<C-u><CR>")
      s:settle()
      equal(#listed(s), 1, "an empty answer adds nothing")
      s:keys("cn")
      s:wait("path prompt", function() return s:mode().mode == "c" end)
      s:keys("<C-u>" .. s.dir .. "-abs<CR>")
      s:wait("absolute path added", function() return is_listed(s, s.dir .. "-abs") end)
      s:settle()
      s:keys("cn")
      s:wait("path prompt", function() return s:mode().mode == "c" end)
      s:keys("<C-u>~/wt-home<CR>")
      s:wait("~ expanded to $HOME", function() return is_listed(s, s.home .. "/wt-home") end)
      expect(not exists(s.dir .. "/~"), "no literal ~ directory in the repository")
    end,
  },
  -- `git worktree add <path> <name>` reads "-" as @{-1} and a branch named
  -- HEAD as the commit HEAD (detached), so the row's branch is not what
  -- gets checked out.
  {
    name = "worktrees edge: cw refuses a branch name git worktree add would not take literally",
    fixture = function(s)
      base(s)
      s:write("f.txt", "two\n")
      s:git({ "commit", "-q", "-am", "second" })
      s:git({ "update-ref", "refs/heads/HEAD", "HEAD~1" })
    end,
    run = function(s)
      s:keys(":Git branch<CR>")
      s:wait("branches", function() return s:eval("vim.b.currantgit_title") == "branches" end)
      s:search("  HEAD ")
      s:keys("cw")
      s:wait("path prompt", function() return s:mode().mode == "c" end)
      s:keys("<C-u>../" .. vim.fs.basename(s.dir) .. "-headwt<CR>")
      s:wait("refusal", function() return has_message(s, "not a valid branch name") end)
      s:settle()
      equal(#listed(s), 1, "no detached worktree was added in place of the branch")
    end,
  },
  {
    name = "worktrees edge: cw refuses when the branch was deleted and a tag of that name remains",
    fixture = function(s)
      base(s)
      s:git({ "branch", "v1" })
      s:write("f.txt", "two\n")
      s:git({ "commit", "-q", "-am", "second" })
      s:git({ "tag", "v1" })
    end,
    run = function(s)
      s:keys(":Git branch<CR>")
      s:wait("branches", function() return s:eval("vim.b.currantgit_title") == "branches" end)
      s:search("  v1 ")
      s:git({ "branch", "-D", "v1" })
      s:keys("cw")
      s:wait("path prompt", function() return s:mode().mode == "c" end)
      s:keys("<CR>")
      s:wait("refusal", function() return has_message(s, "changed since the list was drawn") end)
      s:settle()
      equal(#listed(s), 1, "no worktree detached at the tag")
    end,
  },
  {
    name = "worktrees edge: cw takes the branch over a tag of the same name, and a slash name",
    fixture = function(s)
      base(s)
      s:git({ "branch", "v1" })
      s:git({ "branch", "team/feat" })
      s:write("f.txt", "two\n")
      s:git({ "commit", "-q", "-am", "second" })
      s:git({ "tag", "v1" })
    end,
    run = function(s)
      s:keys(":Git branch<CR>")
      s:wait("branches", function() return s:eval("vim.b.currantgit_title") == "branches" end)
      s:search("  v1 ")
      s:keys("cw")
      s:wait("path prompt", function() return s:mode().mode == "c" end)
      s:keys("<CR>")
      s:wait("worktree for v1", function() return is_listed(s, s.dir .. "-v1") end)
      equal(git_in(s, s.dir .. "-v1", { "symbolic-ref", "HEAD" }), "refs/heads/v1", "the branch, not the tag")
      s:settle()
      s:search("  team/feat ")
      s:keys("cw")
      s:wait("path prompt", function() return s:mode().mode == "c" end)
      s:keys("<CR>")
      s:wait("worktree for team/feat", function() return is_listed(s, s.dir .. "-team-feat") end)
      equal(git_in(s, s.dir .. "-team-feat", { "symbolic-ref", "HEAD" }), "refs/heads/team/feat",
        "slash branch checked out at the dashed default path")
    end,
  },
  {
    name = "worktrees edge: X refuses when the worktree moved or switched branch after drawing",
    fixture = function(s)
      base(s)
      s:git({ "branch", "other" })
      s:git({ "worktree", "add", "-q", "-b", "mv", s.dir .. "-mv" })
      s:git({ "worktree", "add", "-q", "-b", "sw", s.dir .. "-sw" })
    end,
    run = function(s)
      open_worktrees(s)
      on_worktree(s, "-mv")
      s:keys("X")
      s:wait("confirmation prompt", function() return s:mode().mode == "c" end)
      s:git({ "worktree", "move", s.dir .. "-mv", s.dir .. "-moved" })
      s:keys("1<CR>")
      s:wait("refusal", function() return has_message(s, "changed since the list was drawn") end)
      s:settle()
      expect(is_listed(s, s.dir .. "-moved") and exists(s.dir .. "-moved/f.txt"), "moved worktree kept")
      on_worktree(s, "-sw")
      s:keys("X")
      s:wait("confirmation prompt", function() return s:mode().mode == "c" end)
      git_in(s, s.dir .. "-sw", { "switch", "-q", "other" })
      s:keys("1<CR>")
      s:wait("second refusal", function()
        local _, count = messages(s):gsub("changed since the list was drawn", "")
        return count >= 2
      end)
      s:settle()
      expect(is_listed(s, s.dir .. "-sw"), "switched worktree kept")
    end,
  },
  {
    name = "worktrees edge: X after :cd to another repository acts on the surface's repository",
    fixture = function(s)
      base(s)
      s:git({ "worktree", "add", "-q", "-b", "feat", s.dir .. "-feat" })
      local other = s.dir .. "-elsewhere"
      vim.fn.mkdir(other, "p")
      vim.system({ "git", "-C", other, "init", "-q", "-b", "main" }):wait()
      vim.system({ "git", "-C", other, "commit", "-q", "--allow-empty", "-m", "x" }, {
        env = { GIT_AUTHOR_NAME = "a", GIT_AUTHOR_EMAIL = "a@b", GIT_COMMITTER_NAME = "a", GIT_COMMITTER_EMAIL = "a@b" },
      }):wait()
      vim.system({ "git", "-C", other, "worktree", "add", "-q", "-b", "feat", other .. "-feat" }):wait()
    end,
    run = function(s)
      local other = s.dir .. "-elsewhere"
      equal(#listed(s, other), 2, "the other repository has its own feat worktree")
      open_worktrees(s)
      on_worktree(s, "-feat")
      s:keys(":cd " .. vim.fn.fnameescape(other) .. "<CR>")
      s:settle()
      s:keys("X")
      answer(s, "1")
      s:wait("removed", function() return not is_listed(s, s.dir .. "-feat") end)
      equal(#listed(s, other), 2, "the other repository's worktrees untouched")
      expect(exists(other .. "-feat"), "the other repository's feat worktree directory kept")
    end,
  },
  {
    name = "worktrees edge: a bare repository's worktrees; nothing offered on the bare entry",
    fixture = function(s)
      base(s)
      local bare = s.dir .. "-bare.git"
      s:git({ "clone", "-q", "--bare", s.dir, bare })
      git_in(s, bare, { "worktree", "add", "-q", s.dir .. "-bw1", "main" })
      git_in(s, bare, { "worktree", "add", "-q", "-b", "two", s.dir .. "-bw2" })
    end,
    run = function(s)
      local bare = s.dir .. "-bare.git"
      s:keys(":cd " .. vim.fn.fnameescape(s.dir .. "-bw1") .. "<CR>")
      open_worktrees(s)
      local bare_row = find_line(s, vim.fs.basename(bare) .. " ")
      expect(bare_row and bare_row:find("(bare)", 1, true) and bare_row:find("main worktree", 1, true),
        "bare row: %s", tostring(bare_row))
      expect(find_line(s, vim.fs.basename(s.dir) .. "-bw1 "):match("^%* "), "bw1 is the current one")
      on_worktree(s, "-bare.git")
      no_prompt(s, "the bare entry")
      on_worktree(s, "-bw1")
      no_prompt(s, "this worktree")
      on_worktree(s, "-bw2")
      s:keys("X")
      answer(s, "1")
      s:wait("bw2 removed", function() return not is_listed(s, s.dir .. "-bw2", bare) end)
      expect(is_listed(s, s.dir .. "-bw1", bare) and exists(bare .. "/HEAD"), "bare repo and bw1 untouched")
      equal(#listed(s), 1, "the source repository was never involved")
    end,
  },
  {
    name = "worktrees edge: a lock without a reason shows as locked and is not offered for X",
    fixture = function(s)
      base(s)
      s:git({ "worktree", "add", "-q", "-b", "lk", s.dir .. "-lk" })
      s:git({ "worktree", "lock", s.dir .. "-lk" })
    end,
    run = function(s)
      open_worktrees(s)
      local row = find_line(s, vim.fs.basename(s.dir) .. "-lk ")
      expect(row and row:find("locked", 1, true) and not row:find("locked:", 1, true), "row: %s", tostring(row))
      on_worktree(s, "-lk")
      no_prompt(s, "a locked worktree")
      expect(is_listed(s, s.dir .. "-lk"), "kept")
    end,
  },
  {
    name = "worktrees edge: through a symlink or a subdirectory, the current worktree is still marked",
    fixture = function(s)
      base(s)
      s:write("sub/g.txt", "g\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "sub" })
      s:git({ "worktree", "add", "-q", "-b", "feat", s.dir .. "-feat" })
      vim.uv.fs_symlink(s.dir, s.dir .. "-link")
    end,
    run = function(s)
      s:keys(":cd " .. vim.fn.fnameescape(s.dir .. "-link/sub") .. "<CR>")
      open_worktrees(s)
      local main = find_line(s, vim.fs.basename(s.dir) .. " ")
      expect(main and main:match("^%* "), "main marked current through the symlink: %s", tostring(main))
      on_worktree(s, "")
      no_prompt(s, "the main worktree reached through a symlink")
      s:keys(":cd " .. vim.fn.fnameescape(s.dir .. "-feat/sub") .. "<CR>")
      open_worktrees(s)
      expect(find_line(s, vim.fs.basename(s.dir) .. "-feat "):match("^%* "), "feat current from its subdirectory")
      on_worktree(s, "-feat")
      no_prompt(s, "the linked worktree Neovim is in")
      equal(#listed(s), 2, "both kept")
    end,
  },
  {
    name = "worktrees edge: from a linked worktree's status, X removes a sibling and leaves main",
    fixture = function(s)
      base(s)
      s:git({ "worktree", "add", "-q", "-b", "feat", s.dir .. "-feat" })
      s:git({ "worktree", "add", "-q", "--detach", s.dir .. "-det" })
    end,
    run = function(s)
      open_worktrees(s)
      on_worktree(s, "-feat")
      s:keys("<CR>")
      s:wait("feat status", function()
        return s:eval("vim.b.currantgit_title") == "status" and real(s:eval("vim.b.currantgit_root")) == real(s.dir .. "-feat")
      end)
      s:settle()
      -- `:Git worktree` from there resolves the repository from Neovim's
      -- cwd, which is still the main worktree.
      s:keys(":cd " .. vim.fn.fnameescape(s.dir .. "-feat") .. "<CR>")
      open_worktrees(s)
      expect(find_line(s, vim.fs.basename(s.dir) .. "-feat "):match("^%* "), "feat is current")
      on_worktree(s, "")
      no_prompt(s, "the main worktree")
      on_worktree(s, "-det")
      s:keys("X")
      answer(s, "1")
      s:wait("det removed", function() return not is_listed(s, s.dir .. "-det") end)
      expect(exists(s.dir .. "/f.txt") and exists(s.dir .. "-feat/f.txt"), "main and feat untouched")
    end,
  },
  {
    name = "worktrees edge: X on a directory swapped for a symlink to another worktree is refused",
    fixture = function(s)
      base(s)
      s:git({ "worktree", "add", "-q", "-b", "wc", s.dir .. "-wc" })
      s:git({ "worktree", "add", "-q", "-b", "wd", s.dir .. "-wd" })
      write_file(s.dir .. "-wd/keep.txt", "keep\n")
      s:git({ "-C", s.dir .. "-wd", "add", "keep.txt" })
    end,
    run = function(s)
      open_worktrees(s)
      vim.uv.fs_rename(s.dir .. "-wc", s.dir .. "-wc.real")
      vim.uv.fs_symlink(s.dir .. "-wd", s.dir .. "-wc")
      on_worktree(s, "-wc")
      s:keys("X")
      answer(s, "1")
      -- Either CurrantGit (the path now resolves to wd) or Git's own
      -- validation refuses; nothing is deleted.
      s:wait("refusal", function()
        return has_message(s, "is at or inside it") or has_message(s, "does not point back")
      end)
      s:settle()
      expect(exists(s.dir .. "-wd/keep.txt") and is_listed(s, s.dir .. "-wd"), "the symlink's target kept")
      expect(exists(s.dir .. "-wc.real/f.txt"), "the real directory kept")
    end,
  },
  {
    name = "worktrees edge: X on a worktree with a submodule shows Git's refusal",
    fixture = function(s)
      base(s)
      local sub = s.dir .. "-subsrc"
      vim.fn.mkdir(sub, "p")
      vim.system({ "git", "-C", sub, "init", "-q", "-b", "main" }):wait()
      vim.system({ "git", "-C", sub, "commit", "-q", "--allow-empty", "-m", "x" }, {
        env = { GIT_AUTHOR_NAME = "a", GIT_AUTHOR_EMAIL = "a@b", GIT_COMMITTER_NAME = "a", GIT_COMMITTER_EMAIL = "a@b" },
      }):wait()
      s:git({ "worktree", "add", "-q", "-b", "feat", s.dir .. "-feat" })
      git_in(s, s.dir .. "-feat", { "-c", "protocol.file.allow=always", "submodule", "add", "-q", sub, "mod" })
      git_in(s, s.dir .. "-feat", { "commit", "-q", "-m", "add mod" })
    end,
    run = function(s)
      open_worktrees(s)
      on_worktree(s, "-feat")
      s:keys("X")
      answer(s, "1")
      s:wait("Git's refusal", function() return has_message(s, "submodule") end)
      s:settle()
      expect(is_listed(s, s.dir .. "-feat") and exists(s.dir .. "-feat/mod/.git"), "worktree and submodule kept")
    end,
  },
  {
    name = "worktrees edge: X refuses an unsaved new file, and one opened through a symlink",
    fixture = function(s)
      base(s)
      s:git({ "worktree", "add", "-q", "-b", "a", s.dir .. "-a" })
      s:git({ "worktree", "add", "-q", "-b", "b", s.dir .. "-b" })
      vim.uv.fs_symlink(s.dir .. "-b", s.dir .. "-blink")
    end,
    run = function(s)
      s:keys(":edit " .. vim.fn.fnameescape(s.dir .. "-a/deep/new.txt") .. "<CR>")
      s:wait("new file", function() return s:eval("vim.fn.expand('%:t')") == "new.txt" end)
      s:keys("inew<Esc>")
      s:keys(":edit " .. vim.fn.fnameescape(s.dir .. "-blink/f.txt") .. "<CR>")
      s:wait("file via symlink", function() return s:eval("vim.fn.expand('%:t')") == "f.txt" end)
      s:keys("ccedited<Esc>")
      s:keys(":set hidden<CR>")
      open_worktrees(s)
      on_worktree(s, "-a")
      s:keys("X")
      s:wait("refusal for a", function() return has_message(s, "deep/new.txt") end)
      on_worktree(s, "-b")
      s:keys("X")
      s:wait("refusal for b", function() return has_message(s, "unsaved changes in f.txt") end)
      s:settle()
      expect(is_listed(s, s.dir .. "-a") and is_listed(s, s.dir .. "-b"), "both kept")
    end,
  },
  {
    name = "worktrees edge: an unmodified buffer from a removed worktree stays, unwritten",
    fixture = function(s)
      base(s)
      s:git({ "worktree", "add", "-q", "-b", "feat", s.dir .. "-feat" })
    end,
    run = function(s)
      local path = s.dir .. "-feat"
      s:keys(":edit " .. vim.fn.fnameescape(path .. "/f.txt") .. "<CR>")
      s:wait("file open", function() return s:eval("vim.fn.expand('%:t')") == "f.txt" end)
      open_worktrees(s)
      on_worktree(s, "-feat")
      s:keys("X")
      answer(s, "1")
      s:wait("removed", function() return not is_listed(s, path) end)
      s:settle()
      expect(not exists(path), "directory gone and not recreated by a write")
      local names = s:eval("vim.tbl_map(vim.api.nvim_buf_get_name, vim.api.nvim_list_bufs())")
      local kept = false
      for _, name in ipairs(names) do
        if name:sub(-#"-feat/f.txt") == "-feat/f.txt" then kept = true end
      end
      expect(kept, "the buffer is still there to look at: %s", vim.inspect(names))
    end,
  },
}
