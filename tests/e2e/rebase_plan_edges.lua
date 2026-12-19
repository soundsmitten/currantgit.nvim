-- Adversarial cases for the rebase plan (docs/iterations/0040): todos Git
-- really writes (--rebase-merges, fixup -C, exec, noop), todos edited by hand
-- (short or ambiguous SHAs, CRLF, tabs, no final newline, a letter as the
-- comment character), stops on a conflict or a failed exec, a racing Git
-- process, inline diffs beside the plan, a linked worktree and a huge todo.
-- Verdicts come from real Git and the filesystem only.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function find_line(s, text)
  for number, line in ipairs(s:lines()) do
    if line:find(text, 1, true) then return line, number end
  end
end
local function has_line(s, text) return vim.tbl_contains(s:lines(), text) end
local function short(s, rev) return s:git({ "rev-parse", "--short=7", rev }) end
local function full(s, rev) return s:git({ "rev-parse", rev }) end
local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end

local function git_path(s, path)
  local found = s:git({ "rev-parse", "--git-path", path })
  if not found:match("^/") then found = s.dir .. "/" .. found end
  return found
end

local function write_file(path, text)
  local file = assert(io.open(path, "wb"))
  file:write(text)
  file:close()
end

-- c1..c5 on main, one file each.
local function commits(s, count)
  for i = 1, count or 5 do
    s:write("f" .. i .. ".txt", i .. "\n")
    s:git({ "add", "." })
    s:git({ "commit", "-q", "-m", "c" .. i })
  end
end

-- Runs `git rebase -i <args>` with the todo replaced by `todo(s)`.
local function rebase_with(s, args, todo, opts)
  local file = s.dir .. ".todo"
  write_file(file, todo)
  local command = vim.list_extend({ "rebase", "-q", "-i" }, args)
  return s:git(command, {
    env = { GIT_SEQUENCE_EDITOR = "cp '" .. file .. "'" },
    allow_failure = opts and opts.allow_failure,
  })
end

-- Stopped at `edit c2`, with c3..c5 still to pick.
local function editing(s)
  commits(s)
  rebase_with(s, { "HEAD~4" }, table.concat({
    "edit " .. full(s, "HEAD~3") .. " # c2",
    "pick " .. full(s, "HEAD~2") .. " # c3",
    "pick " .. full(s, "HEAD~1") .. " # c4",
    "pick " .. full(s, "HEAD") .. " # c5",
  }, "\n") .. "\n")
  s.ids = {}
  for i, rev in ipairs({ "main~4", "main~3", "main~2", "main~1", "main" }) do
    s.ids["c" .. i] = full(s, rev)
  end
end

local function opened_commit(s)
  local first = s:eval("vim.api.nvim_buf_get_lines(0, 0, 1, false)[1]")
  return first and first:match("^commit (%x+)")
end

local function open_row(s, text)
  s:search(text)
  s:keys("<CR>")
  s:wait("a commit opens from " .. text, function()
    return (s:eval("vim.b.currantgit_title") or ""):match("^commit/") ~= nil and opened_commit(s) ~= nil
  end)
  return opened_commit(s)
end

return {
  {
    name = "rebase plan edge: --rebase-merges shows label, reset and merge, and <CR> opens the merge's commit",
    fixture = function(s)
      commits(s, 1)
      s:git({ "checkout", "-q", "-b", "side" })
      s:write("s.txt", "s\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "s1" })
      s:git({ "checkout", "-q", "main" })
      s:write("f2.txt", "2\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "c2" })
      s:git({ "merge", "-q", "--no-ff", "side", "-m", "merge side" })
      s:write("f3.txt", "3\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "c3" })
      s.merge = full(s, "main~1")
      -- Stop at once: a break in front of Git's own --rebase-merges todo.
      s:git({ "rebase", "-q", "-i", "--rebase-merges", "main~3" },
        { env = { GIT_SEQUENCE_EDITOR = [[sed -i.bak -e '1i\
break
']] } })
    end,
    run = function(s)
      s:open_status()
      expect(find_line(s, "  here  break"), "stopped at the break")
      expect(find_line(s, "        label onto"), "label row")
      expect(find_line(s, "        reset onto"), "reset row")
      local merge_row = find_line(s, "        merge -C ")
      equal(merge_row, "        merge -C " .. s.merge:sub(1, 7) .. " side # merge side",
        "the merge row abbreviates its commit like the other rows")
      equal(open_row(s, "merge -C "), s.merge, "<CR> opens the merge commit")
      -- Back in status, <CR> on a label (no commit) does nothing.
      s:keys(":Git<CR>")
      s:wait("status again", function() return s:eval("vim.b.currantgit_title") == "status" end)
      s:settle()
      s:search("        label onto")
      s:keys("<CR>")
      s:settle()
      equal(s:eval("vim.b.currantgit_title"), "status", "<CR> on a label stays in status")
    end,
  },
  {
    name = "rebase plan edge: fixup -C, exec with # and ;, drop, and a break as the last step",
    fixture = function(s)
      commits(s)
      rebase_with(s, { "HEAD~4" }, table.concat({
        "edit " .. full(s, "HEAD~3") .. " # c2",
        "fixup -C " .. full(s, "HEAD~2") .. " # c3",
        [[exec printf '%s\n' "a # b ; c" >/dev/null]],
        "drop " .. full(s, "HEAD~1") .. " # c4",
        "pick " .. full(s, "HEAD") .. " # c5",
        "break",
      }, "\n") .. "\n")
      s.c3, s.c4 = full(s, "main~2"), full(s, "main~1")
    end,
    run = function(s)
      s:open_status()
      equal(find_line(s, "Rebase plan"), "Rebase plan (1 done, 5 to do)", "heading")
      expect(has_line(s, "        fixup -C " .. s.c3:sub(1, 7) .. " c3"), "fixup -C row")
      expect(has_line(s, [[        exec printf '%s\n' "a # b ; c" >/dev/null]]), "exec keeps its # and ;")
      expect(has_line(s, "        drop " .. s.c4:sub(1, 7) .. " c4"), "drop row")
      expect(has_line(s, "        break"), "break row")
      equal(open_row(s, "fixup -C "), s.c3, "<CR> on fixup -C opens the commit, not the option")
      s:keys(":Git<CR>")
      s:wait("status again", function() return s:eval("vim.b.currantgit_title") == "status" end)
      s:settle()
      s:keys("rr")
      s:wait("stopped at the last step", function() return find_line(s, "Rebase plan") == "Rebase plan (6 done, 0 to do)" end)
      expect(has_line(s, "  here  break"), "the break is where Git stopped")
      s:keys("rr")
      s:wait("rebase finished", function() return vim.uv.fs_stat(s.dir .. "/.git/rebase-merge") == nil end)
      equal(s:git({ "log", "--format=%s" }), "c5\nc3\nc1", "Git ran the plan shown")
    end,
  },
  {
    name = "rebase plan edge: an empty rebase stopped before its noop",
    fixture = function(s)
      commits(s, 2)
      rebase_with(s, { "HEAD" }, "break\nnoop\n")
    end,
    run = function(s)
      s:open_status()
      equal(find_line(s, "Rebase plan"), "Rebase plan (1 done, 1 to do)", "heading")
      expect(has_line(s, "  here  break"), "break row")
      expect(has_line(s, "        noop"), "noop row")
      s:search("        noop")
      s:keys("<CR>")
      s:settle()
      equal(s:eval("vim.b.currantgit_title"), "status", "<CR> on noop stays in status")
    end,
  },
  {
    name = "rebase plan edge: a hand-edited todo with CRLF, tabs, a short SHA and no final newline",
    fixture = editing,
    run = function(s)
      local short5 = s.ids.c4:sub(1, 5)
      write_file(git_path(s, "rebase-merge/git-rebase-todo"), table.concat({
        "\tpick " .. short5 .. "\r",
        "  exec  echo\ta\r",
        "reword " .. s.ids.c5 .. " # c5",
      }, "\n"))
      s:open_status()
      equal(find_line(s, "Rebase plan"), "Rebase plan (1 done, 3 to do)", "heading")
      expect(has_line(s, "        pick " .. short5), "the short SHA, with no subject")
      expect(has_line(s, "        exec echo a"), "the tab is shown as a space")
      expect(has_line(s, "        reword " .. s.ids.c5:sub(1, 7) .. " c5"), "the last line without a newline")
      equal(open_row(s, "pick " .. short5), s.ids.c4, "<CR> resolves the short SHA")
    end,
  },
  {
    name = "rebase plan edge: a subject written without # keeps its first character",
    fixture = editing,
    run = function(s)
      -- Git 2.50 writes "pick <sha> # <subject>" whatever core.commentChar
      -- is; older Git, and people, write "pick <sha> <subject>".
      write_file(git_path(s, "rebase-merge/git-rebase-todo"), table.concat({
        "pick " .. s.ids.c3 .. " [WIP] c3",
        "pick " .. s.ids.c4 .. " (c4)",
        "pick " .. s.ids.c5 .. " # c5",
      }, "\n") .. "\n")
      s:open_status()
      expect(has_line(s, "        pick " .. s.ids.c3:sub(1, 7) .. " [WIP] c3"), "the [ stays")
      expect(has_line(s, "        pick " .. s.ids.c4:sub(1, 7) .. " (c4)"), "the ( stays")
      expect(has_line(s, "        pick " .. s.ids.c5:sub(1, 7) .. " c5"), "Git's # goes")
    end,
  },
  {
    name = "rebase plan edge: a revision like <sha>~1 is not read as <sha>",
    fixture = editing,
    run = function(s)
      local word = s.ids.c5:sub(1, 7) .. "~1"
      write_file(git_path(s, "rebase-merge/git-rebase-todo"), "pick " .. word .. "\n")
      s:open_status()
      -- Git picks c4 here. Showing it as c5 with " ~1" as its subject, and
      -- opening c5 on <CR>, would be the wrong commit.
      expect(has_line(s, "        pick " .. word), "the revision as written")
      s:search("        pick " .. word)
      s:keys("<CR>")
      s:settle()
      equal(s:eval("vim.b.currantgit_title"), "status", "<CR> opens no commit it cannot name")
    end,
  },
  {
    name = "rebase plan edge: <CR> on a hex word that is also a branch opens what Git will pick",
    fixture = editing,
    run = function(s)
      local word = s.ids.c4:sub(1, 7)
      s:git({ "branch", word, s.ids.c1 })
      write_file(git_path(s, "rebase-merge/git-rebase-todo"), "pick " .. word .. " # c4\n")
      s:open_status()
      -- Git's sequencer reads the word with get_oid, as `git show` does: the
      -- branch wins over the abbreviated object name.
      equal(open_row(s, "pick " .. word), s.ids.c1, "<CR> opens the commit Git resolves the word to")
    end,
  },
  {
    name = "rebase plan edge: <CR> opens a short SHA that is also a file name",
    fixture = editing,
    run = function(s)
      local word = s.ids.c5:sub(1, 7)
      s:write(word, "a file named like the commit\n")
      write_file(git_path(s, "rebase-merge/git-rebase-todo"), "pick " .. word .. " # c5\n")
      s:open_status()
      equal(open_row(s, "pick " .. word), s.ids.c5, "<CR> opens the commit, not an ambiguity error")
    end,
  },
  {
    name = "rebase plan edge: a letter as core.commentChar is a comment, not a command",
    fixture = function(s)
      editing(s)
      s:git({ "config", "core.commentChar", "x" })
      write_file(git_path(s, "rebase-merge/git-rebase-todo"), "x note to self\npick " .. s.ids.c5 .. " # c5\n")
    end,
    run = function(s)
      s:open_status()
      -- Git: parse_insn_line checks comment_line_str before the commands, so
      -- with commentChar=x "x note to self" is a comment (verified: Git 2.50
      -- accepts this todo and runs no exec).
      equal(find_line(s, "Rebase plan"), "Rebase plan (1 done, 1 to do)", "the comment is not a step")
      expect(not find_line(s, "exec note"), "no exec row")
    end,
  },
  {
    name = "rebase plan edge: a plain rebase stopped on a conflict, rs skips the step and the plan follows",
    fixture = function(s)
      commits(s, 1)
      s:git({ "checkout", "-q", "-b", "side" })
      s:write("f1.txt", "side\n")
      s:git({ "commit", "-q", "-am", "side conflict" })
      s:write("g.txt", "g\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "side clean" })
      s:git({ "checkout", "-q", "main" })
      s:write("f1.txt", "main\n")
      s:git({ "commit", "-q", "-am", "main change" })
      s:git({ "checkout", "-q", "side" })
      s.conflicting = full(s, "side~1")
      -- Not -i: the merge backend keeps a todo for a plain rebase too.
      s:git({ "rebase", "-q", "main" }, { allow_failure = true })
    end,
    run = function(s)
      expect(s:git({ "ls-files", "-u" }) ~= "", "Git stopped on a conflict")
      s:open_status()
      equal(find_line(s, "Rebase plan"), "Rebase plan (1 done, 1 to do)", "heading")
      expect(has_line(s, "  here  pick " .. s.conflicting:sub(1, 7) .. " side conflict"), "the conflicting step")
      expect(find_line(s, "Conflicts (1)"), "the conflict is still listed")
      s:keys("rs")
      s:wait("rebase finished", function() return vim.uv.fs_stat(s.dir .. "/.git/rebase-merge") == nil end)
      equal(s:git({ "log", "--format=%s" }), "side clean\nmain change\nc1", "the conflicting step was skipped")
      s:keys("r")
      s:wait("plan gone", function() return find_line(s, "Rebase plan") == nil end)
    end,
  },
  {
    name = "rebase plan edge: a failed exec as the last step is where Git stopped",
    fixture = function(s)
      commits(s, 2)
      rebase_with(s, { "HEAD~1" }, "pick " .. full(s, "HEAD") .. " # c2\nexec false\n", { allow_failure = true })
    end,
    run = function(s)
      expect(vim.uv.fs_stat(s.dir .. "/.git/rebase-merge") ~= nil, "the rebase stopped")
      s:open_status()
      equal(find_line(s, "Rebase plan"), "Rebase plan (2 done, 0 to do)", "heading")
      expect(has_line(s, "  here  exec false"), "the failed exec")
    end,
  },
  {
    name = "rebase plan edge: rebase-merge with its plan files empty or missing (a racing Git)",
    fixture = editing,
    run = function(s)
      write_file(git_path(s, "rebase-merge/git-rebase-todo"), "")
      os.remove(git_path(s, "rebase-merge/done"))
      s:open_status()
      expect(find_line(s, "Rebasing "), "the rebase is shown")
      expect(not find_line(s, "Rebase plan"), "no plan when there are no steps")
      os.remove(git_path(s, "rebase-merge/git-rebase-todo"))
      write_file(git_path(s, "rebase-merge/done"), "")
      s:keys("r")
      s:settle()
      expect(find_line(s, "Rebasing "), "still shown")
      expect(not find_line(s, "Rebase plan"), "still no plan")
      write_file(git_path(s, "rebase-merge/done"), "edit " .. s.ids.c2 .. " # c2")
      s:keys("r")
      s:wait("plan from done alone", function() return find_line(s, "Rebase plan") == "Rebase plan (1 done, 0 to do)" end)
    end,
  },
  {
    name = "rebase plan edge: inline diffs, s/u and folds in Changes still work beside the plan",
    fixture = function(s)
      editing(s)
      s:write("f1.txt", "one changed\n")
      s:write("f2.txt", "two changed\n")
    end,
    run = function(s)
      s:open_status()
      s:search("M f1.txt")
      s:press("=", "inline diff open")
      s:wait("inline hunk", function() return has_line(s, "+one changed") end)
      -- The plan's fold closes alone.
      s:search("Rebase plan (")
      local plan_at = s:eval("vim.fn.line('.')")
      s:keys("zc")
      s:wait("plan folded", function() return s:eval("vim.fn.foldclosed(" .. plan_at .. ")") == plan_at end)
      local _, unstaged_at = find_line(s, "Unstaged changes")
      equal(s:eval("vim.fn.foldclosed(" .. unstaged_at .. ")"), -1, "Changes stays open")
      local _, hunk_at = find_line(s, "+one changed")
      equal(s:eval("vim.fn.foldclosed(" .. hunk_at .. ")"), -1, "the inline diff stays open")
      s:keys("zo")
      -- Fold levels below the plan are what they are without one: the file
      -- row opens a level-2 fold, its hunk nests deeper. (The diff's header
      -- lines are level 0 with or without a plan: a hole in fold_levels.)
      local _, file_at = find_line(s, "M f1.txt")
      local _, step_at = find_line(s, "        pick " .. s.ids.c5:sub(1, 7))
      local _, at_at = find_line(s, "@@ -1 +1 @@")
      equal(s:eval("vim.fn.foldlevel(" .. step_at .. ")"), 1, "plan rows are level 1")
      equal(s:eval("vim.fn.foldlevel(" .. file_at .. ")"), 2, "the expanded file row is level 2")
      equal(s:eval("vim.fn.foldlevel(" .. hunk_at .. ")"), 4, "its hunk nests inside it")
      s:keys(hunk_at .. "Gzc")
      s:wait("hunk folds", function() return s:eval("vim.fn.foldclosed(" .. hunk_at .. ")") > at_at - 1 end)
      equal(s:eval("vim.fn.foldclosed(" .. plan_at .. ")"), -1, "the plan stays open")
      s:keys("zo")
      -- s and u on the file rows.
      s:search("M f2.txt")
      s:keys("s")
      s:wait("f2 staged", function() return s:git({ "diff", "--cached", "--name-only" }) == "f2.txt" end)
      s:settle()
      expect(find_line(s, "Rebase plan (1 done, 3 to do)"), "the plan survives the refresh")
      expect(has_line(s, "+one changed"), "the inline diff survives the refresh")
      s:search("M f2.txt")
      s:keys("u")
      s:wait("f2 unstaged", function() return s:git({ "diff", "--cached", "--name-only" }) == "" end)
      s:settle()
      equal(s:git({ "diff", "--name-only" }), "f1.txt\nf2.txt", "both changes remain in the worktree")
    end,
  },
  {
    name = "rebase plan edge: s, u, -, X and = on plan rows touch nothing",
    fixture = function(s)
      editing(s)
      s:write("f1.txt", "changed\n")
    end,
    run = function(s)
      s:open_status()
      local head = s:git({ "rev-parse", "HEAD" })
      for _, key in ipairs({ "s", "u", "-", "X" }) do
        s:search("        pick " .. s.ids.c4:sub(1, 7))
        s:keys(key)
        s:settle()
        expect(s:mode().mode == "n", "no prompt after " .. key)
      end
      s:search("  here  edit")
      s:keys("s")
      s:settle()
      equal(s:git({ "diff", "--cached", "--name-only" }), "", "nothing staged")
      equal(s:git({ "diff", "--name-only" }), "f1.txt", "the change is still there")
      equal(s:git({ "rev-parse", "HEAD" }), head, "HEAD unchanged")
      expect(vim.uv.fs_stat(s.dir .. "/.git/rebase-merge") ~= nil, "the rebase goes on")
      s:search("Rebase plan (")
      local at = s:eval("vim.fn.line('.')")
      s:keys("=")
      s:wait("= folds the plan", function() return s:eval("vim.fn.foldclosed(" .. at .. ")") == at end)
      s:keys("=")
      s:wait("= opens it again", function() return s:eval("vim.fn.foldclosed(" .. at .. ")") == -1 end)
    end,
  },
  {
    name = "rebase plan edge: each worktree shows its own rebase plan",
    fixture = function(s)
      commits(s)
      local wt = s.dir .. "-wt"
      s:git({ "worktree", "add", "-q", "-b", "wt", wt, "main" })
      s.worktree = wt
      -- The main checkout stops at a break; the linked one at edit c3.
      rebase_with(s, { "HEAD~1" }, "break\npick " .. full(s, "HEAD") .. " # c5\n")
      local file = s.dir .. ".wt-todo"
      write_file(file, "edit " .. full(s, "main~2") .. " # c3\npick " .. full(s, "main~1") .. " # c4\n")
      local result = vim.system({ "git", "-C", wt, "rebase", "-q", "-i", "main~3" }, {
        env = { GIT_SEQUENCE_EDITOR = "cp '" .. file .. "'", GIT_CONFIG_GLOBAL = "/dev/null",
          GIT_COMMITTER_NAME = "e2e", GIT_COMMITTER_EMAIL = "e2e@currantgit.invalid" },
      }):wait()
      assert(result.code == 0, result.stderr)
    end,
    run = function(s)
      s:open_status()
      equal(find_line(s, "Rebase plan"), "Rebase plan (1 done, 1 to do)", "main checkout's plan")
      expect(has_line(s, "  here  break"), "main stopped at its break")
      expect(not find_line(s, " c3"), "nothing from the linked worktree")
      s:keys(":cd " .. vim.fn.fnameescape(s.worktree) .. "<CR>")
      s:open_status()
      s:wait("linked worktree's plan", function() return find_line(s, "Rebase plan") == "Rebase plan (1 done, 1 to do)" end)
      expect(find_line(s, "  here  edit "), "the linked worktree stopped at its edit")
      expect(not find_line(s, "  here  break"), "not the main checkout's break")
    end,
  },
  {
    name = "rebase plan edge: a todo of 5000 steps renders and folds",
    fixture = editing,
    run = function(s)
      local lines = {}
      for i = 1, 5000 do lines[i] = "pick " .. s.ids.c5 .. " # step " .. i end
      write_file(git_path(s, "rebase-merge/git-rebase-todo"), table.concat(lines, "\n") .. "\n")
      local started = vim.uv.hrtime()
      s:open_status()
      local elapsed = (vim.uv.hrtime() - started) / 1e6
      equal(find_line(s, "Rebase plan"), "Rebase plan (1 done, 5000 to do)", "heading")
      expect(find_line(s, " step 5000"), "last step")
      expect(elapsed < 3000, "status took %d ms", elapsed)
      s:search("Rebase plan (")
      s:keys("zc")
      s:wait("plan folds", function() return s:eval("vim.fn.foldclosed('.')") ~= -1 end)
      local _, last = find_line(s, " step 5000")
      equal(s:eval("vim.fn.foldclosedend('.')"), last + 1, "one fold over every step")
    end,
  },
  {
    name = "rebase plan edge: rr refuses when the rebase moved on behind the plan",
    fixture = function(s)
      commits(s)
      rebase_with(s, { "HEAD~2" }, "break\npick " .. full(s, "HEAD~1") .. " # c4\nbreak\npick " .. full(s, "HEAD") .. " # c5\n")
    end,
    run = function(s)
      s:open_status()
      equal(find_line(s, "Rebase plan"), "Rebase plan (1 done, 3 to do)", "heading")
      -- Outside Neovim: continue to the second break.
      s:git({ "rebase", "--continue" })
      local head = s:git({ "rev-parse", "HEAD" })
      s:keys("rr")
      s:wait("refusal", function() return messages(s):find("changed since status was drawn", 1, true) ~= nil end)
      s:settle()
      equal(s:git({ "rev-parse", "HEAD" }), head, "nothing continued")
      s:keys("r")
      s:wait("plan redrawn", function() return find_line(s, "Rebase plan") == "Rebase plan (3 done, 1 to do)" end)
      s:keys("rr")
      s:wait("rebase finished", function() return vim.uv.fs_stat(s.dir .. "/.git/rebase-merge") == nil end)
      equal(s:git({ "log", "-1", "--format=%s" }), "c5", "finished")
    end,
  },
}
