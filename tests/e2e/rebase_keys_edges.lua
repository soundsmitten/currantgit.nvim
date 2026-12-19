-- Adversarial pass over the log's R rebase keys (tests/e2e/rebase_keys.lua):
-- configuration that changes the todo, ambiguous commit names, repository
-- states where a rebase would rewrite the wrong thing or stop halfway, and
-- the recovery path after a conflict. Every Git fact is read back with the
-- driver's own git.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end
local function has_message(s, text) return messages(s):find(text, 1, true) ~= nil end
local function full(s, rev) return s:git({ "rev-parse", rev }) end
local function subjects(s, rev) return s:git({ "log", "--format=%s", rev or "HEAD" }) end
local function git_path(s, name)
  local path = s:git({ "rev-parse", "--git-path", name })
  if not path:match("^/") then path = s.dir .. "/" .. path end
  return path
end
local function rebasing(s) return vim.uv.fs_stat(git_path(s, "rebase-merge")) ~= nil end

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

local function commit(s, path, text, subject)
  s:write(path, text)
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", subject })
end

local function commits(s)
  for i = 1, 3 do commit(s, "f" .. i .. ".txt", i .. "\n", "c" .. i) end
end

local function open_log(s, args)
  s:keys(":Git log" .. (args and " " .. args or "") .. "<CR>")
  s:wait("log", function() return s:eval("vim.b.currantgit_title") == "log" end)
  s:settle()
end

local function on_commit(s, subject)
  s:search("  " .. subject)
end

-- Waits for a refusal, then proves nothing moved.
local function refused(s, text, head)
  s:wait("refusal: " .. text, function() return has_message(s, text) end)
  s:settle()
  expect(not rebasing(s), "no rebase started")
  equal(full(s, "HEAD"), head, "HEAD unchanged")
end

return {
  {
    -- Git resolves a todo word like `git rev-parse`: a short SHA that is
    -- also a branch name picks the branch (docs/gotchas.md). Rw must still
    -- reword c2, and c3 must still be replayed, not c1.
    name = "rebase keys edges: Rw rewords the row's commit when short SHAs are also branch names",
    fixture = function(s)
      commits(s)
      s:git({ "branch", s:git({ "rev-parse", "--short", "HEAD~1" }), "HEAD~2" })
      s:git({ "branch", s:git({ "rev-parse", "--short", "HEAD" }), "HEAD~2" })
    end,
    run = function(s)
      local c1 = full(s, "HEAD~2")
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      equal(s:lines()[1], "c2", "c2's message is the one being reworded")
      s:keys("ccsecond<Esc>:wq<CR>")
      s:wait("rebase finished", function() return not rebasing(s) end)
      equal(subjects(s), "c3\nsecond\nc1", "c2 reworded, c3 replayed")
      equal(full(s, "HEAD~2"), c1, "c1 untouched")
      equal(s:read("f3.txt"), "3\n", "c3's change kept")
    end,
  },
  {
    name = "rebase keys edges: Rd drops the row's commit when its short SHA is a branch name",
    fixture = function(s)
      commits(s)
      s:git({ "branch", s:git({ "rev-parse", "--short", "HEAD" }), "HEAD~2" })
    end,
    run = function(s)
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rd")
      answer(s, "1")
      s:wait("rebase finished", function() return subjects(s) == "c3\nc1" end)
      expect(not rebasing(s), "rebase done")
      equal(s:read("f3.txt"), "3\n", "c3 replayed, not c1 again")
    end,
  },
  {
    -- Without a server the Git editor is `false`: the todo shim would still
    -- start the rebase, and the reword would then stop it halfway.
    name = "rebase keys edges: without a server name, R keys refuse instead of stopping halfway",
    fixture = commits,
    run = function(s)
      local before = full(s, "HEAD")
      open_log(s)
      s:eval("vim.fn.serverstop(vim.v.servername)")
      equal(s:eval("vim.v.servername"), "", "server stopped")
      on_commit(s, "c2")
      s:keys("Rw")
      refused(s, "no Neovim server", before)
      s:keys("Ri")
      s:settle()
      expect(not rebasing(s), "Ri started nothing either")
      equal(full(s, "HEAD"), before, "HEAD unchanged after Ri")
    end,
  },
  {
    -- `rebase -i --root` with only a drop leaves Git's empty, message-less
    -- squash-onto commit on the branch.
    name = "rebase keys edges: Rd on the only commit is refused",
    fixture = function(s) commit(s, "f1.txt", "1\n", "only") end,
    run = function(s)
      local before = full(s, "HEAD")
      open_log(s)
      on_commit(s, "only")
      s:keys("Rd")
      refused(s, "only commit", before)
      equal(s:read("f1.txt"), "1\n", "file kept")
    end,
  },
  {
    name = "rebase keys edges: Rd on the root commit keeps the rest of the branch",
    fixture = commits,
    run = function(s)
      open_log(s)
      on_commit(s, "c1")
      s:keys("Rd")
      answer(s, "1")
      s:wait("dropped", function() return subjects(s) == "c3\nc2" end)
      equal(s:git({ "rev-list", "--max-parents=0", "HEAD" }), full(s, "HEAD~1"), "c2 is the new root")
      equal(s:git({ "log", "--format=%s", "-1", "HEAD~1" }), "c2", "no empty commit underneath")
      equal(s:read("f1.txt"), nil, "c1's file gone")
    end,
  },
  {
    -- A shallow clone's boundary commit shows no parents; --root would cut
    -- the branch off from its real history.
    name = "rebase keys edges: Rw on a shallow clone's boundary commit is refused",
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
    end,
    run = function(s)
      local before = full(s, "HEAD")
      equal(s:git({ "rev-parse", "--is-shallow-repository" }), "true", "shallow fixture")
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rw")
      refused(s, "shallow", before)
      equal(s:git({ "rev-list", "--count", "HEAD" }), "2", "history unchanged")
    end,
  },
  {
    name = "rebase keys edges: Rw works in a SHA-256 repository",
    fixture = function(s)
      vim.fn.delete(s.dir .. "/.git", "rf")
      s:git({ "init", "-q", "--object-format=sha256", "-b", "main" })
      commits(s)
    end,
    run = function(s)
      equal(#full(s, "HEAD"), 64, "SHA-256 fixture")
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      s:keys("ccsecond<Esc>:wq<CR>")
      s:wait("reworded", function() return subjects(s) == "c3\nsecond\nc1" end)
      expect(not rebasing(s), "rebase done")
    end,
  },
  {
    -- A merge with a clean index does not stop `git rebase`: it ran and
    -- deleted MERGE_HEAD, losing the merge the user was in the middle of.
    name = "rebase keys edges: a merge in progress with a clean index is refused",
    fixture = function(s)
      commits(s)
      s:git({ "checkout", "-q", "-b", "side", "HEAD~2" })
      commit(s, "s.txt", "s\n", "side")
      s:git({ "checkout", "-q", "main" })
      s:git({ "merge", "-q", "--no-commit", "-s", "ours", "side" })
    end,
    run = function(s)
      local before = full(s, "HEAD")
      expect(vim.uv.fs_stat(git_path(s, "MERGE_HEAD")), "merge in progress")
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rw")
      refused(s, "in progress", before)
      expect(vim.uv.fs_stat(git_path(s, "MERGE_HEAD")), "the merge is still in progress")
    end,
  },
  {
    name = "rebase keys edges: a stopped rebase is refused before Git is asked",
    fixture = commits,
    run = function(s)
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rm")
      s:wait("stopped at c2", function() return rebasing(s) end)
      s:settle()
      local stopped = full(s, "HEAD")
      open_log(s)
      on_commit(s, "c1")
      s:keys("Rw")
      s:wait("refusal", function() return has_message(s, "in progress") end)
      s:settle()
      equal(full(s, "HEAD"), stopped, "still stopped where it was")
      expect(rebasing(s), "the first rebase is still there")
    end,
  },
  {
    -- Every setting here would change the outcome if it leaked in: a
    -- configured sequence.editor that drops everything, autoSquash
    -- moving the fixup, abbreviated commands, a 4-character abbrev,
    -- another comment character, and a custom instruction format.
    name = "rebase keys edges: todo-shaping config does not change what Rd drops",
    fixture = function(s)
      commits(s)
      commit(s, "f3.txt", "3 fixed\n", "fixup! c3")
      s:write("drop-all.sh", "#!/bin/sh\nprintf 'noop\\n' > \"$1\"\n")
      vim.uv.fs_chmod(s.dir .. "/drop-all.sh", 493)
      s:git({ "add", "drop-all.sh" })
      s:git({ "commit", "-q", "--amend", "--no-edit" })
      for key, value in pairs({
        ["sequence.editor"] = s.dir .. "/drop-all.sh",
        ["rebase.autoSquash"] = "true",
        ["rebase.abbreviateCommands"] = "true",
        ["rebase.missingCommitsCheck"] = "error",
        ["rebase.instructionFormat"] = "%an <%s>",
        ["core.abbrev"] = "4",
        ["core.commentChar"] = ";",
      }) do
        s:git({ "config", key, value })
      end
    end,
    run = function(s)
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rd")
      answer(s, "1")
      s:wait("dropped", function() return subjects(s) == "fixup! c3\nc3\nc1" end)
      expect(not rebasing(s), "rebase done")
      equal(s:read("f2.txt"), nil, "c2's file gone")
      equal(s:read("f3.txt"), "3 fixed\n", "the fixup kept, unsquashed")
    end,
  },
  {
    name = "rebase keys edges: updateRefs and autoStash keep other worktrees and dirty files",
    fixture = function(s)
      commits(s)
      s:git({ "branch", "side", "HEAD~1" })
      s:git({ "branch", "tip", "HEAD" })
      s:git({ "worktree", "add", "-q", s.dir .. ".wt", "side" })
      s:git({ "config", "rebase.updateRefs", "true" })
      s:git({ "config", "rebase.autoStash", "true" })
      s:write("f1.txt", "dirty\n")
    end,
    run = function(s)
      local side = full(s, "side")
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      s:keys("ccsecond<Esc>:wq<CR>")
      s:wait("reworded", function() return subjects(s) == "c3\nsecond\nc1" end)
      s:wait("rebase done", function() return not rebasing(s) end)
      s:settle()
      equal(full(s, "side"), side, "side, checked out elsewhere, not moved")
      equal(full(s, "tip"), full(s, "HEAD"), "tip updated with the branch")
      equal(s:read("f1.txt"), "dirty\n", "the dirty change came back")
      equal(s:git({ "stash", "list" }), "", "no stash left behind")
    end,
  },
  {
    name = "rebase keys edges: Rw then :q! keeps the message and finishes the rebase",
    fixture = commits,
    run = function(s)
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      s:keys("ccdiscarded<Esc>:q!<CR>")
      s:wait("rebase finished", function() return not rebasing(s) end)
      equal(subjects(s), "c3\nc2\nc1", "message unchanged")
    end,
  },
  {
    -- An empty message aborts the commit (Git's rule), which leaves the
    -- reword stopped. Status must show it and ra must get back to the start.
    name = "rebase keys edges: Rw with an emptied message stops, and ra recovers",
    fixture = commits,
    run = function(s)
      local before = full(s, "HEAD")
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      s:keys("ggdG:wq<CR>")
      s:wait("git's message", function() return has_message(s, "empty commit message") end)
      s:settle()
      expect(rebasing(s), "rebase stopped, as Git does")
      s:open_status()
      s:wait("operation line", function() return s:lines()[2] and s:eval("vim.b.currantgit_operation") ~= nil end)
      s:keys("ra")
      answer(s, "1")
      s:wait("aborted", function() return not rebasing(s) end)
      equal(full(s, "HEAD"), before, "back where it started")
    end,
  },
  {
    name = "rebase keys edges: Rm then rr from status finishes the rebase",
    fixture = commits,
    run = function(s)
      local before = full(s, "HEAD")
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rm")
      s:wait("stopped", function() return rebasing(s) end)
      s:settle()
      s:write("f2.txt", "2 amended\n")
      s:git({ "commit", "-q", "-a", "--amend", "--no-edit" })
      s:open_status()
      s:keys("rr")
      s:wait("continued", function() return not rebasing(s) end)
      equal(subjects(s), "c3\nc2\nc1", "same commits")
      equal(s:git({ "show", "HEAD~1:f2.txt" }), "2 amended", "the amend is in c2")
      expect(full(s, "HEAD") ~= before, "history rewritten from c2")
      equal(s:read("f3.txt"), "3\n", "c3 replayed")
    end,
  },
  {
    name = "rebase keys edges: Rd with a dependent commit stops on the conflict, and ra restores",
    fixture = function(s)
      commits(s)
      commit(s, "f2.txt", "2\nmore\n", "c4 extends f2")
    end,
    run = function(s)
      local before = full(s, "HEAD")
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rd")
      answer(s, "1")
      s:wait("conflict reported", function() return has_message(s, "CONFLICT") end)
      s:settle()
      expect(rebasing(s), "rebase stopped on the conflict")
      s:open_status()
      s:wait("rebase on the operation line", function()
        local op = s:eval("vim.b.currantgit_operation")
        return type(op) == "table" and op.kind == "rebase"
      end)
      s:keys("ra")
      answer(s, "1")
      s:wait("aborted", function() return not rebasing(s) end)
      equal(full(s, "HEAD"), before, "branch restored")
      equal(s:read("f2.txt"), "2\nmore\n", "worktree restored")
    end,
  },
  {
    name = "rebase keys edges: Rf with nothing to squash, or a fixup below the base, changes nothing",
    fixture = function(s)
      commits(s)
      commit(s, "f1.txt", "1 fixed\n", "fixup! c1")
    end,
    run = function(s)
      local before = full(s, "HEAD")
      open_log(s)
      on_commit(s, "c3")
      s:keys("Rf")
      s:settle()
      expect(not rebasing(s), "no rebase left")
      equal(full(s, "HEAD"), before, "nothing to squash: HEAD unchanged")
      on_commit(s, "c2")
      s:keys("Rf")
      s:settle()
      expect(not rebasing(s), "no rebase left")
      equal(full(s, "HEAD"), before, "fixup! c1 is below the base: HEAD unchanged")
    end,
  },
  {
    name = "rebase keys edges: a stale log row is refused once HEAD has moved",
    fixture = commits,
    run = function(s)
      open_log(s)
      s:git({ "reset", "-q", "--hard", "HEAD~1" })
      s:git({ "commit", "-q", "--amend", "-m", "c2 amended" })
      local head = full(s, "HEAD")
      on_commit(s, "c3")
      s:keys("Rw")
      refused(s, "not in the current branch", head)
      on_commit(s, "c2")
      s:keys("Rd")
      refused(s, "not in the current branch", head)
    end,
  },
  {
    name = "rebase keys edges: Rw on a detached HEAD rewrites HEAD only",
    fixture = function(s)
      commits(s)
      s:git({ "checkout", "-q", "--detach" })
    end,
    run = function(s)
      local main = full(s, "main")
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      s:keys("ccsecond<Esc>:wq<CR>")
      s:wait("reworded", function() return subjects(s) == "c3\nsecond\nc1" end)
      equal(full(s, "main"), main, "main not moved")
      local _, code = s:git({ "symbolic-ref", "-q", "HEAD" }, { allow_failure = true })
      expect(code ~= 0, "HEAD still detached")
    end,
  },
  {
    name = "rebase keys edges: Ru without an upstream is refused",
    fixture = commits,
    run = function(s)
      local before = full(s, "HEAD")
      open_log(s)
      s:keys("Ru")
      refused(s, "no upstream", before)
    end,
  },
  {
    -- R alone is Vim's Replace mode; after 'timeoutlen' an unfinished R
    -- prefix must not edit the log or raise an error.
    name = "rebase keys edges: R then waiting leaves the log untouched, and the footer lists the keys",
    fixture = commits,
    run = function(s)
      open_log(s)
      on_commit(s, "c2")
      local timeout = s:eval("vim.o.timeoutlen")
      local footer = table.concat(s:lines(), "\n")
      for _, key in ipairs({ "Ri", "Rf", "Ru", "Rw", "Rm", "Rd" }) do
        expect(footer:find(key, 1, true), "footer lists %s:\n%s", key, footer)
      end
      local before = s:lines()
      s:keys("R")
      vim.wait(timeout + 300)
      s:keys("<Esc>")
      s:settle()
      equal(s:lines(), before, "log unchanged")
      equal(s:eval("vim.bo.modified"), false, "not modified")
      expect(not rebasing(s), "no rebase")
    end,
  },
  {
    -- The second Rd lands on a stale row: it must not drop a second commit.
    name = "rebase keys edges: Rd pressed twice drops one commit",
    fixture = commits,
    run = function(s)
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rd")
      answer(s, "1")
      -- Pressed before the first rebase ran, so its checks may pass; the
      -- todo shim (or Git's own lock) must still stop it.
      s:keys("Rd")
      answer(s, "1")
      s:wait("dropped", function() return subjects(s) == "c3\nc1" end)
      s:settle()
      equal(subjects(s), "c3\nc1", "only c2 dropped")
      expect(has_message(s, "no longer in the current branch") or has_message(s, "did not start with the commit expected")
        or has_message(s, "rebase-merge directory"),
        "the second rebase was stopped:\n%s", messages(s))
      expect(not rebasing(s), "no rebase left")
      equal(s:read("f3.txt"), "3\n", "c3 kept")
    end,
  },
  {
    -- The in-progress check reads this worktree's own Git directory.
    name = "rebase keys edges: a merge in another worktree does not block Rw here",
    fixture = function(s)
      commits(s)
      s:git({ "worktree", "add", "-q", "-b", "side", s.dir .. ".wt", "HEAD" })
      s:git({ "-C", s.dir .. ".wt", "commit", "-q", "--allow-empty", "-m", "on side" })
      s:git({ "merge", "-q", "--no-commit", "-s", "ours", "side" })
    end,
    run = function(s)
      local main = full(s, "main")
      s:keys(":cd " .. s.dir .. ".wt<CR>")
      open_log(s)
      on_commit(s, "c2")
      s:keys("Rw")
      wait_for_editor(s, "gitcommit", "COMMIT_EDITMSG")
      s:keys("ccsecond<Esc>:wq<CR>")
      s:wait("reworded", function() return subjects(s, "side") == "on side\nc3\nsecond\nc1" end)
      equal(full(s, "main"), main, "main not moved")
      expect(vim.uv.fs_stat(git_path(s, "MERGE_HEAD")), "the main worktree's merge is untouched")
    end,
  },
}
