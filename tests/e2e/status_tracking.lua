-- Fugitive's Unpushed/Unpulled sections in status (docs/iterations/0043):
-- commits between HEAD and its upstream and push target, as foldable
-- sections of commit rows that <CR> opens. Remote-tracking refs are faked
-- with update-ref; every expectation comes from the driver's own git.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function full(s, rev) return s:git({ "rev-parse", rev }) end

local function commit(s, name, subject)
  s:write(name, subject .. "\n")
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", subject })
end

local function remote(s, name)
  s:git({ "config", "remote." .. name .. ".url", s.dir .. "/" .. name .. ".git" })
  s:git({ "config", "remote." .. name .. ".fetch", "+refs/heads/*:refs/remotes/" .. name .. "/*" })
end

local function track(s, upstream)
  s:git({ "config", "branch.main.remote", "origin" })
  s:git({ "config", "branch.main.merge", "refs/heads/" .. upstream })
end

local function index_of(lines, needle)
  for index, line in ipairs(lines) do
    if line:find(needle, 1, true) then return index end
  end
end

-- The rows under a heading, up to the next blank line.
local function section(s, heading)
  local lines = s:lines()
  local start = index_of(lines, heading)
  if not start then return nil end
  local rows = {}
  for index = start + 1, #lines do
    if lines[index] == "" then break end
    rows[#rows + 1] = lines[index]
  end
  return rows, start
end

local function short(s, rev) return full(s, rev):sub(1, 7) end

return {
  {
    name = "status tracking: Unpushed to the upstream lists the commits HEAD has",
    fixture = function(s)
      for i = 1, 3 do commit(s, "f" .. i, "c" .. i) end
      remote(s, "origin")
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD~2" })
      track(s, "main")
    end,
    run = function(s)
      s:open_status()
      local rows = section(s, "Unpushed to origin/main (2)")
      expect(rows, "heading:\n%s", table.concat(s:lines(), "\n"))
      equal(rows, { short(s, "HEAD") .. " c3", short(s, "HEAD~1") .. " c2" }, "newest first")
      expect(not index_of(s:lines(), "Unpulled from "), "nothing to pull")
    end,
  },
  {
    name = "status tracking: Unpulled from the upstream lists what it has and HEAD lacks",
    fixture = function(s)
      commit(s, "f1", "c1")
      commit(s, "f2", "theirs")
      remote(s, "origin")
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
      s:git({ "reset", "-q", "--hard", "HEAD~1" })
      commit(s, "f3", "ours")
      track(s, "main")
    end,
    run = function(s)
      s:open_status()
      equal(section(s, "Unpushed to origin/main (1)"), { short(s, "HEAD") .. " ours" }, "unpushed")
      equal(section(s, "Unpulled from origin/main (1)"), { short(s, "origin/main") .. " theirs" }, "unpulled")
      local lines = s:lines()
      expect(index_of(lines, "Unpushed to ") < index_of(lines, "Unpulled from "), "unpushed first")
    end,
  },
  {
    name = "status tracking: a triangular push target gets its own sections",
    fixture = function(s)
      for i = 1, 4 do commit(s, "f" .. i, "c" .. i) end
      remote(s, "origin")
      remote(s, "fork")
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD~3" })
      s:git({ "update-ref", "refs/remotes/fork/main", "HEAD~1" })
      track(s, "main")
      s:git({ "config", "remote.pushDefault", "fork" })
      s:git({ "config", "push.default", "current" })
    end,
    run = function(s)
      s:open_status()
      equal(section(s, "Unpushed to fork/main (1)"), { short(s, "HEAD") .. " c4" }, "to the push target")
      equal(#(section(s, "Unpushed to origin/main (3)") or {}), 3, "to the upstream")
      local lines = s:lines()
      expect(index_of(lines, "Unpushed to fork/main") < index_of(lines, "Unpushed to origin/main"), "push target first")
    end,
  },
  {
    name = "status tracking: with no upstream, Unpushed to * lists commits on no remote",
    fixture = function(s)
      commit(s, "f1", "shared")
      remote(s, "origin")
      s:git({ "update-ref", "refs/remotes/origin/other", "HEAD" })
      commit(s, "f2", "local only")
    end,
    run = function(s)
      s:open_status()
      equal(section(s, "Unpushed to * (1)"), { short(s, "HEAD") .. " local only" }, "fallback section")
    end,
  },
  {
    name = "status tracking: <CR> opens the commit, and the section folds",
    fixture = function(s)
      for i = 1, 2 do commit(s, "f" .. i, "c" .. i) end
      remote(s, "origin")
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD~1" })
      track(s, "main")
    end,
    run = function(s)
      s:open_status()
      local _, start = section(s, "Unpushed to origin/main (1)")
      expect(start, "heading")
      s:keys(tostring(start) .. "G")
      s:keys("=")
      s:wait("closed fold", function() return s:eval("vim.fn.foldclosed(" .. start .. ")") == start end)
      s:keys("=")
      s:wait("open fold", function() return s:eval("vim.fn.foldclosed(" .. start .. ")") == -1 end)
      s:keys("j")
      local footer = table.concat(s:lines(), "\n")
      expect(footer:find("open commit", 1, true), "footer offers open commit:\n%s", footer)
      s:keys("<CR>")
      local title = "commit/" .. full(s, "HEAD"):sub(1, 8)
      s:wait("commit view", function() return s:eval("vim.b.currantgit_title") == title end)
    end,
  },
  {
    name = "status tracking: in sync, or detached, no commit sections",
    fixture = function(s)
      commit(s, "f1", "c1")
      remote(s, "origin")
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
      track(s, "main")
    end,
    run = function(s)
      s:open_status()
      expect(not index_of(s:lines(), "Unpushed to ") and not index_of(s:lines(), "Unpulled from "), "in sync")
      s:git({ "checkout", "-q", "--detach" })
      commit(s, "f2", "detached work")
      s:keys("r")
      s:wait("detached status", function() return index_of(s:lines(), "detached") ~= nil end)
      s:settle()
      expect(not index_of(s:lines(), "Unpushed to "), "no sections when detached:\n%s", table.concat(s:lines(), "\n"))
    end,
  },
  {
    -- Status runs on every enter: a repository with no upstream (or a
    -- detached HEAD) must not log a failed Git command each time.
    name = "status tracking: no upstream, or detached, logs no failed command",
    fixture = function(s)
      commit(s, "f1", "c1")
      remote(s, "origin")
    end,
    run = function(s)
      local function failures()
        return s:eval([[vim.tbl_map(function(e) return table.concat(e.argv, " ") end,
          vim.tbl_filter(function(e) return e.code ~= 0 end, require("currantgit").command_log()))]])
      end
      s:open_status()
      equal(failures(), {}, "no failed command without an upstream")
      s:git({ "checkout", "-q", "--detach" })
      s:keys("r")
      s:wait("detached status", function() return index_of(s:lines(), "detached") ~= nil end)
      s:settle()
      equal(failures(), {}, "no failed command when detached")
    end,
  },
}
