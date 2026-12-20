-- ui.show_counts = false hides the count on every heading, not only
-- "Changes" (docs/iterations/0050): the change sections, Unpushed and
-- Unpulled, the rebase plan and the branch list's sections. Headings keep
-- working as headings: folds, `=` and remembered folds.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function line_of(s, needle)
  for index, line in ipairs(s:lines()) do
    if line == needle then return index end
  end
end

local function commit(s, name, text, subject)
  s:write(name, text)
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", subject })
end

local function no_counts(s) s:eval("(function() require('currantgit').setup({ ui = { show_counts = false } }) end)()") end

-- Staged, unstaged and untracked files; one commit to push, one to pull.
local function busy(s)
  commit(s, "a.txt", "a\n", "base")
  s:git({ "init", "-q", "--bare", s.dir .. "/origin.git" })
  s:git({ "remote", "add", "origin", s.dir .. "/origin.git" })
  s:git({ "push", "-q", "origin", "main" })
  s:git({ "branch", "-q", "--set-upstream-to=origin/main" })
  commit(s, "b.txt", "b\n", "theirs")
  s:git({ "push", "-q", "origin", "main" })
  s:git({ "reset", "-q", "--hard", "HEAD~1" })
  commit(s, "c.txt", "c\n", "ours")
  s:write("a.txt", "a changed\n")
  s:write("d.txt", "d\n")
  s:git({ "add", "d.txt" })
  s:write("e.txt", "e\n")
end

local function rebasing(s)
  commit(s, "a.txt", "a\n", "base")
  s:git({ "checkout", "-q", "-b", "side" })
  commit(s, "a.txt", "a\nside 1\n", "side 1")
  commit(s, "a.txt", "a\nside 1\nside 2\n", "side 2")
  s:git({ "checkout", "-q", "main" })
  commit(s, "m.txt", "m\n", "main")
  s:git({ "checkout", "-q", "side" })
  s:git({ "-c", "sequence.editor=sed -i.bak 1s/^pick/edit/", "rebase", "-q", "-i", "main" }, { allow_failure = true })
end

return {
  {
    name = "show counts off: status headings have no counts, and still fold and toggle",
    fixture = busy,
    run = function(s)
      no_counts(s)
      s:open_status()
      for _, heading in ipairs({ "Changes", "Staged changes", "Unstaged changes", "Untracked files",
        "Unpushed to origin/main", "Unpulled from origin/main" }) do
        expect(line_of(s, heading), heading .. " shown without a count: " .. vim.inspect(s:lines()))
      end
      for _, line in ipairs(s:lines()) do
        if line == "Available actions" then break end
        expect(not line:match("%(%d+%+?%)$"), "no count on " .. line)
      end
      local heading = line_of(s, "Untracked files")
      s:keys(heading .. "G=")
      s:wait("folded by =", function() return s:eval("vim.fn.foldclosed(" .. heading .. ")") == heading end)
      s:press("r")
      s:settle()
      heading = line_of(s, "Untracked files")
      equal(s:eval("vim.fn.foldclosed(" .. heading .. ")"), heading, "still folded after r")
    end,
  },
  {
    name = "show counts off: the rebase plan heading has no count",
    fixture = rebasing,
    run = function(s)
      no_counts(s)
      s:open_status()
      expect(line_of(s, "Rebase plan"), "a bare Rebase plan heading: " .. vim.inspect(s:lines()))
    end,
  },
  {
    name = "show counts off: the branch list's headings have no count",
    fixture = function(s)
      commit(s, "a.txt", "a\n", "base")
      s:git({ "branch", "other" })
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD" })
    end,
    run = function(s)
      no_counts(s)
      s:keys(":Git branch<CR>")
      s:wait("branches", function() return s:eval("vim.b.currantgit_title") == "branches" end)
      s:settle()
      expect(line_of(s, "Local"), "Local without a count: " .. vim.inspect(s:lines()))
      expect(line_of(s, "Remote"), "Remote without a count")
      local heading = line_of(s, "Local")
      s:keys(heading .. "G=")
      s:wait("folded by =", function() return s:eval("vim.fn.foldclosed(" .. heading .. ")") == heading end)
    end,
  },
  {
    -- With no count there is no "256+" to say the list was cut short, so a
    -- row says so instead; exactly the cap needs none.
    name = "show counts off: a commit list cut at 256 says so in a row of its own",
    fixture = function(s)
      commit(s, "f0", "f0\n", "base")
      local tree = s:git({ "rev-parse", "HEAD^{tree}" })
      local parent = s:git({ "rev-parse", "HEAD" })
      for i = 1, 260 do
        parent = s:git({ "commit-tree", tree, "-p", parent, "-m", "n" .. i })
      end
      s:git({ "update-ref", "refs/heads/main", parent })
      s:git({ "config", "remote.origin.url", s.dir .. "/origin.git" })
      s:git({ "config", "remote.origin.fetch", "+refs/heads/*:refs/remotes/origin/*" })
      s:git({ "config", "branch.main.remote", "origin" })
      s:git({ "config", "branch.main.merge", "refs/heads/main" })
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD~256" })
    end,
    run = function(s)
      no_counts(s)
      s:open_status()
      local function rows()
        local lines, start = s:lines(), line_of(s, "Unpushed to origin/main")
        assert(start, "Unpushed heading: " .. vim.inspect(vim.list_slice(lines, 1, 6)))
        local out = {}
        for index = start + 1, #lines do
          if lines[index] == "" then break end
          out[#out + 1] = lines[index]
        end
        return out
      end
      equal(#rows(), 256, "exactly 256: all of them")
      expect(not rows()[256]:find("not shown", 1, true), "exactly the cap: no note")
      s:git({ "update-ref", "refs/remotes/origin/main", "HEAD~257" })
      s:press("r")
      s:settle()
      local shown = rows()
      equal(#shown, 257, "256 commits and the note")
      equal(shown[257], "  (more not shown)", "the note")
      expect(type(s:eval("vim.b.currantgit_line_items[" .. (line_of(s, "Unpushed to origin/main") + 257) .. "]")) ~= "table",
        "the note is not an item")
    end,
  },
  {
    name = "show counts on (the default): headings keep their counts",
    fixture = busy,
    run = function(s)
      s:open_status()
      for _, heading in ipairs({ "Changes (3)", "Staged changes (1)", "Unstaged changes (1)", "Untracked files (1)",
        "Unpushed to origin/main (1)", "Unpulled from origin/main (1)" }) do
        expect(line_of(s, heading), heading .. " shown: " .. vim.inspect(s:lines()))
      end
    end,
  },
}
