-- Edge cases for `=` on status commit rows (tests/e2e/status_commits.lua):
-- merges, the root commit, binary and empty commits, renames, and every
-- staging key on a commit's diff. Git state is read with the driver's git.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function full(s, rev) return s:git({ "rev-parse", rev }) end
local function short(s, rev) return full(s, rev):sub(1, 7) end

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

local function snapshot(s)
  return table.concat({
    s:git({ "rev-parse", "HEAD" }), s:git({ "for-each-ref" }), s:git({ "ls-files", "-s" }),
    s:git({ "status", "--porcelain=v1", "-uall" }), s:git({ "diff" }),
  }, "\n--\n")
end

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end

-- No upstream and a remote with nothing: every commit is "Unpushed to *".
local function unpushed_star(s)
  s:git({ "config", "remote.origin.url", s.dir .. "/origin.git" })
end

local function expand(s, subject, expected)
  s:keys(line_of(s, " " .. subject) .. "G=")
  s:wait(subject .. " expanded", function() return line_of(s, expected) ~= nil end)
end

return {
  {
    name = "status commits edges: a merge shows its diff against the first parent",
    fixture = function(s)
      commit(s, "base.txt", "base\n", "base")
      s:git({ "checkout", "-q", "-b", "side" })
      commit(s, "side.txt", "from side\n", "side work")
      s:git({ "checkout", "-q", "main" })
      commit(s, "main.txt", "from main\n", "main work")
      s:git({ "merge", "-q", "--no-ff", "-m", "merge side", "side" })
      unpushed_star(s)
    end,
    run = function(s)
      s:open_status()
      expand(s, "merge side", "+from side")
      expect(not line_of(s, "+from main"), "not the second parent's side")
      expect(not line_of(s, "@@@"), "not a combined diff")
    end,
  },
  {
    name = "status commits edges: the root, binary, empty and renamed commits expand without errors",
    fixture = function(s)
      commit(s, "root.txt", "root line\n", "root")
      s:write("bin.dat", "\0\1\2binary")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "binary" })
      s:git({ "commit", "-q", "--allow-empty", "-m", "empty" })
      s:git({ "mv", "root.txt", "moved.txt" })
      s:git({ "commit", "-q", "-m", "rename" })
      unpushed_star(s)
    end,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      expand(s, "root", "+root line")
      expand(s, "binary", "Binary files")
      expand(s, "rename", "rename to moved.txt")
      s:keys(line_of(s, " empty") .. "G=")
      s:wait("empty explained", function() return messages(s):find("changes no files", 1, true) ~= nil end)
      equal(s:eval("require('currantgit').errors()"), {}, "no errors")
      equal(snapshot(s), before, "nothing in Git changed")
    end,
  },
  {
    name = "status commits edges: s, u, -, X and visual s on a commit's diff change nothing",
    fixture = function(s)
      commit(s, "a.txt", "one\n", "base")
      commit(s, "a.txt", "two\n", "edit a")
      unpushed_star(s)
      s:write("a.txt", "dirty\n")
    end,
    run = function(s)
      local before = snapshot(s)
      s:open_status()
      expand(s, "edit a", "+two")
      for _, key in ipairs({ "s", "u", "-", "X", "Vs", "Vu", "V-", "VX" }) do
        s:keys(line_of(s, "+two") .. "G" .. key)
        s:settle()
        s:keys("<Esc>")
        s:settle()
        equal(snapshot(s), before, key .. " on a commit hunk changed nothing")
      end
    end,
  },
  {
    name = "status commits edges: the same commit in two sections expands in one only",
    fixture = function(s)
      commit(s, "a.txt", "a\n", "base")
      for _, remote in ipairs({ "origin", "fork" }) do
        s:git({ "config", "remote." .. remote .. ".url", s.dir .. "/" .. remote .. ".git" })
        s:git({ "config", "remote." .. remote .. ".fetch", "+refs/heads/*:refs/remotes/" .. remote .. "/*" })
      end
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
      s:git({ "update-ref", "refs/remotes/fork/main", "HEAD" })
      commit(s, "b.txt", "shared line\n", "shared")
      s:git({ "config", "branch.main.remote", "origin" })
      s:git({ "config", "branch.main.merge", "refs/heads/main" })
      s:git({ "config", "remote.pushDefault", "fork" })
      s:git({ "config", "push.default", "current" })
    end,
    run = function(s)
      s:open_status()
      expect(line_of(s, "Unpushed to fork/main") and line_of(s, "Unpushed to origin/main"), "two sections")
      s:keys(line_of(s, short(s, "HEAD") .. " shared") .. "G=")
      s:wait("expanded", function() return line_of(s, "+shared line") ~= nil end)
      local count = 0
      for _, line in ipairs(s:lines()) do if line == "+shared line" then count = count + 1 end end
      equal(count, 1, "one expansion")
    end,
  },
}
