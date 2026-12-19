-- The worktree surface (docs/iterations/0039): `:Git worktree` lists the
-- repository's worktrees; <CR> opens one's status, X removes a clean one,
-- cn adds one, and cw on a branch row checks the branch out in a new one.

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

local function listed(s)
  local paths = {}
  for line in s:git({ "worktree", "list", "--porcelain" }):gmatch("[^\n]+") do
    local path = line:match("^worktree (.+)$")
    if path then paths[#paths + 1] = real(path) end
  end
  return paths
end

local function is_listed(s, path)
  return vim.tbl_contains(listed(s), real(path))
end

-- feat checked out in <dir>-feat, a detached one in <dir>-det, a locked
-- one in <dir>-locked, and one whose directory was deleted (prunable).
local function repo(s)
  s:write("f.txt", "one\n")
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "base" })
  s:git({ "branch", "feat" })
  s:git({ "branch", "topic" })
  s:git({ "worktree", "add", "-q", s.dir .. "-feat", "feat" })
  s:git({ "worktree", "add", "-q", "--detach", s.dir .. "-det" })
  s:git({ "worktree", "add", "-q", "-b", "lk", s.dir .. "-locked" })
  s:git({ "worktree", "lock", "--reason", "on usb", s.dir .. "-locked" })
  s:git({ "worktree", "add", "-q", "-b", "gone", s.dir .. "-gone" })
  vim.fn.delete(s.dir .. "-gone", "rf")
end

local function open_worktrees(s)
  s:keys(":Git worktree<CR>")
  s:wait("worktree surface", function()
    return s:eval("vim.b.currantgit_title") == "worktrees" and find_line(s, "Worktrees") ~= nil
  end)
end

local function on_worktree(s, suffix)
  local name = vim.fs.basename(s.dir) .. suffix
  s:search(name .. " ")
end

return {
  {
    name = "worktrees: :Git worktree lists every worktree with its branch and state",
    fixture = repo,
    run = function(s)
      open_worktrees(s)
      local base = vim.fs.basename(s.dir)
      local main = find_line(s, base .. " ")
      expect(main and main:match("^%* "), "this worktree is marked *: %s", tostring(main))
      expect(main:find("[main]", 1, true) and main:find("main worktree", 1, true), "main row: %s", main)
      expect(main:find(s:git({ "rev-parse", "--short=7", "HEAD" }), 1, true), "main row shows HEAD")
      expect(find_line(s, base .. "-feat "):find("[feat]", 1, true), "feat row shows its branch")
      expect(find_line(s, base .. "-det "):find("(detached)", 1, true), "detached row")
      expect(find_line(s, base .. "-locked "):find("locked: on usb", 1, true), "locked row with its reason")
      expect(find_line(s, base .. "-gone "):find("prunable", 1, true), "prunable row")
    end,
  },
  {
    name = "worktrees: <CR> opens that worktree's status",
    fixture = repo,
    run = function(s)
      open_worktrees(s)
      on_worktree(s, "-feat")
      s:keys("<CR>")
      s:wait("status of the feat worktree", function()
        return s:eval("vim.b.currantgit_title") == "status"
          and real(s:eval("vim.b.currantgit_root")) == real(s.dir .. "-feat")
      end)
      expect(find_line(s, "Branch: feat"), "status names feat")
    end,
  },
  {
    name = "worktrees: X removes a clean worktree after confirming and keeps its branch",
    fixture = repo,
    run = function(s)
      local path = s.dir .. "-feat"
      open_worktrees(s)
      on_worktree(s, "-feat")
      s:keys("X")
      answer(s, "2")
      s:settle()
      expect(exists(path) and is_listed(s, path), "Cancel keeps it")
      on_worktree(s, "-feat")
      s:keys("X")
      answer(s, "1")
      s:wait("removed", function() return not is_listed(s, path) end)
      expect(not exists(path), "directory removed")
      equal(select(2, s:git({ "rev-parse", "--verify", "-q", "refs/heads/feat" }, { allow_failure = true })), 0,
        "branch feat kept")
      s:wait("row gone", function() return find_line(s, vim.fs.basename(path) .. " ") == nil end)
    end,
  },
  {
    name = "worktrees: X on a worktree with changes leaves it and says why",
    fixture = function(s)
      repo(s)
      local file = assert(io.open(s.dir .. "-feat/new.txt", "w"))
      file:write("work\n")
      file:close()
    end,
    run = function(s)
      local path = s.dir .. "-feat"
      open_worktrees(s)
      on_worktree(s, "-feat")
      s:keys("X")
      answer(s, "1")
      s:wait("Git's refusal", function() return has_message(s, "modified or untracked") end)
      s:settle()
      expect(exists(path .. "/new.txt") and is_listed(s, path), "worktree and its file kept")
    end,
  },
  {
    name = "worktrees: X is not offered on this, the main, a locked or a prunable worktree",
    fixture = repo,
    run = function(s)
      s:git({ "worktree", "add", "-q", "-b", "other", s.dir .. "-other" })
      open_worktrees(s)
      for _, suffix in ipairs({ "", "-locked", "-gone" }) do
        on_worktree(s, suffix)
        s:keys("X")
        s:settle()
        equal(s:mode().mode, "n", "no prompt on " .. (suffix == "" and "this worktree" or suffix))
      end
      equal(#listed(s), 6, "every worktree still listed")
    end,
  },
  {
    name = "worktrees: X refuses while a buffer in that worktree has unsaved edits",
    fixture = repo,
    run = function(s)
      local path = s.dir .. "-feat"
      s:keys(":edit " .. vim.fn.fnameescape(path .. "/f.txt") .. "<CR>")
      s:wait("file open", function() return s:eval("vim.fn.expand('%:t')") == "f.txt" end)
      s:keys("ccedited<Esc>")
      open_worktrees(s)
      on_worktree(s, "-feat")
      s:keys("X")
      s:wait("refusal", function() return has_message(s, "unsaved changes") end)
      s:settle()
      expect(is_listed(s, path), "still there")
    end,
  },
  {
    name = "worktrees: cn adds a worktree at a path relative to the repository",
    fixture = repo,
    run = function(s)
      local base = vim.fs.basename(s.dir)
      open_worktrees(s)
      s:keys("cn")
      s:wait("path prompt", function() return s:mode().mode == "c" end)
      s:keys("<C-u>../" .. base .. "-fresh<CR>")
      local path = s.dir .. "-fresh"
      s:wait("added", function() return is_listed(s, path) end)
      s:wait("listed in the surface", function() return find_line(s, base .. "-fresh ") ~= nil end)
      expect(find_line(s, base .. "-fresh "):find("[" .. base .. "-fresh]", 1, true), "Git named its new branch")
    end,
  },
  {
    name = "worktrees: cw on a branch row checks it out in a new worktree",
    fixture = repo,
    run = function(s)
      s:keys(":Git branch<CR>")
      s:wait("branches", function() return s:eval("vim.b.currantgit_title") == "branches" end)
      s:search(" topic ")
      s:keys("cw")
      s:wait("path prompt", function() return s:mode().mode == "c" end)
      s:keys("<CR>")
      local path = s.dir .. "-topic"
      s:wait("worktree for topic", function() return is_listed(s, path) end)
      equal(s:git({ "-C", path, "symbolic-ref", "HEAD" }), "refs/heads/topic", "topic checked out there")
      s:wait("branch marked as elsewhere", function()
        local line = find_line(s, " topic ")
        return line and line:match("^%+ topic") ~= nil
      end)
    end,
  },
  {
    name = "worktrees: :Git worktree with arguments runs Git unchanged",
    fixture = repo,
    run = function(s)
      s:keys(":Git worktree list<CR>")
      s:wait("command output", function()
        return s:eval("vim.b.currantgit_title") == "command" and (s:lines()[1] or ""):find(vim.fs.basename(s.dir), 1, true) ~= nil
      end)
    end,
  },
  {
    name = "worktrees: cn refuses ~user paths instead of creating a literal directory",
    fixture = repo,
    run = function(s)
      open_worktrees(s)
      s:keys("cn")
      s:wait("path prompt", function() return s:mode().mode == "c" end)
      s:keys("<C-u>~nobody/x<CR>")
      s:wait("refusal", function() return has_message(s, "only ~/ is expanded") end)
      s:settle()
      expect(not exists(s.dir .. "/~nobody"), "no literal ~nobody directory")
      equal(#listed(s), 5, "nothing added")
    end,
  },
}
