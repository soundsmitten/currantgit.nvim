-- The rebase plan (docs/iterations/0040): while a rebase with a todo is in
-- progress, status shows Git's done and remaining steps as a foldable
-- section; <CR> on a step with a commit opens that commit.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function find_line(s, text)
  for number, line in ipairs(s:lines()) do
    if line:find(text, 1, true) then return line, number end
  end
end

local function short(s, rev) return s:git({ "rev-parse", "--short=7", rev }) end

-- c1..c5 on main, side at c4.
local function commits(s)
  for i = 1, 5 do
    s:write("f" .. i .. ".txt", i .. "\n")
    s:git({ "add", "." })
    s:git({ "commit", "-q", "-m", "c" .. i })
  end
  s:git({ "branch", "side", "HEAD~1" })
end

-- Stopped at `edit` on c3, with exec, break and update-ref still to do.
local function editing(s, config)
  commits(s)
  local editor = [[sed -i.bak -e '2s/^pick/edit/' -e '2s/^p /e /' -e '3i\
exec true\
break
']]
  local args = vim.list_extend(vim.deepcopy(config or {}), { "rebase", "-q", "-i", "--update-refs", "HEAD~4" })
  s:git(args, { env = { GIT_SEQUENCE_EDITOR = editor } })
  s.stopped = { c2 = short(s, "HEAD~1"), c3 = short(s, "HEAD"), c4 = short(s, "main~1"), c5 = short(s, "main") }
end

return {
  {
    name = "rebase plan: status lists done and remaining steps while a rebase is stopped",
    fixture = editing,
    run = function(s)
      s:open_status()
      local heading = find_line(s, "Rebase plan")
      equal(heading, "Rebase plan (2 done, 5 to do)", "heading counts done and remaining steps")
      local ids = s.stopped
      expect(find_line(s, "  done  pick " .. ids.c2 .. " c2"), "done step")
      expect(find_line(s, "  here  edit " .. ids.c3 .. " c3"), "the step Git stopped at")
      expect(find_line(s, "        exec true"), "exec step")
      expect(find_line(s, "        break"), "break step")
      expect(find_line(s, "        pick " .. ids.c4 .. " c4"), "pick to do")
      expect(find_line(s, "        update-ref refs/heads/side"), "update-ref step")
      expect(find_line(s, "        pick " .. ids.c5 .. " c5"), "last pick")
      local _, plan_at = find_line(s, "Rebase plan")
      local _, changes_at = find_line(s, "Rebasing ")
      expect(changes_at < plan_at, "plan comes after the operation line")
    end,
  },
  {
    name = "rebase plan: the section is a native fold",
    fixture = editing,
    run = function(s)
      s:open_status()
      local row = "        pick " .. s.stopped.c5 .. " c5"
      s:wait("plan drawn", function() return find_line(s, row) ~= nil end)
      s:settle()
      local _, last = find_line(s, row)
      s:search("Rebase plan (")
      s:keys("zc")
      -- Through the blank line after it, as the Changes sections fold.
      s:wait("plan folds through its last step", function()
        return s:eval("vim.fn.foldclosed('.')") ~= -1 and s:eval("vim.fn.foldclosedend('.')") == last + 1
      end)
    end,
  },
  {
    name = "rebase plan: <CR> on a step opens its commit",
    fixture = editing,
    run = function(s)
      s:open_status()
      s:search(" c4")
      s:keys("<CR>")
      local full = s:git({ "rev-parse", "main~1" })
      s:wait("commit c4", function() return s:eval("vim.b.currantgit_title") == "commit/" .. full:sub(1, 8) end)
    end,
  },
  {
    name = "rebase plan: a rebase run with abbreviated commands and another comment character",
    fixture = function(s)
      editing(s, { "-c", "rebase.abbreviateCommands=true", "-c", "core.commentChar=;" })
    end,
    run = function(s)
      s:open_status()
      equal(find_line(s, "Rebase plan"), "Rebase plan (2 done, 5 to do)", "same steps")
      expect(find_line(s, "  here  edit " .. s.stopped.c3 .. " c3"), "e read as edit")
      expect(find_line(s, "        pick " .. s.stopped.c5 .. " c5"), "p read as pick")
    end,
  },
  {
    name = "rebase plan: r after the todo changes shows the new plan",
    fixture = editing,
    run = function(s)
      s:open_status()
      local todo = s:git({ "rev-parse", "--git-path", "rebase-merge/git-rebase-todo" })
      if not todo:match("^/") then todo = s.dir .. "/" .. todo end
      local file = assert(io.open(todo, "w"))
      -- Written by hand: an abbreviated command, a comment and a blank line.
      file:write("; a comment\n\nd " .. s:git({ "rev-parse", "main" }) .. " # c5\n")
      file:close()
      s:keys("r")
      s:wait("new plan", function() return find_line(s, "Rebase plan") == "Rebase plan (2 done, 1 to do)" end)
      expect(find_line(s, "        drop " .. s.stopped.c5 .. " c5"), "the edited step")
    end,
  },
  {
    name = "rebase plan: none outside a rebase or for an --apply rebase",
    fixture = function(s)
      commits(s)
      s:git({ "checkout", "-q", "side" })
      s:write("f5.txt", "conflict\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-am", "side change" })
      s:git({ "rebase", "-q", "--apply", "main" }, { allow_failure = true })
    end,
    run = function(s)
      s:open_status()
      expect(find_line(s, "Rebasing "), "the apply rebase is shown")
      expect(not find_line(s, "Rebase plan"), "but no plan")
      s:git({ "rebase", "--abort" })
      s:keys("r")
      s:wait("operation gone", function() return find_line(s, "Rebasing ") == nil end)
      expect(not find_line(s, "Rebase plan"), "no plan outside a rebase")
    end,
  },
}
