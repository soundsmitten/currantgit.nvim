-- The rest of docs/issues/0010 for fugitive parity: 2X/3X (checkout
-- --ours/--theirs), re (rebase --edit-todo), and the merged branch's name in
-- the status header. Every verdict reads real Git and the filesystem.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end
local function has_line(s, text) return vim.tbl_contains(s:lines(), text) end
local function mapped(s, lhs) return s:eval("vim.fn.maparg(...)", lhs, "n") ~= "" end
local function unmerged(s) return s:git({ "ls-files", "-u" }) end
local function short(s, rev) return s:git({ "rev-parse", "--short=7", rev }) end
local function exists(s, path) return s:read(path) ~= nil end

local function answer(s, choice)
  s:wait("confirmation prompt", function() return s:mode().mode == "c" end)
  s:keys(choice .. "<CR>")
end

-- f.txt: both sides change line 2 (UU). theirs_gone.txt: we modify, they
-- delete (UD, no stage 3). ours_gone.txt: we delete, they modify (DU, no
-- stage 2). side has a second commit so a rebase has two steps.
local function branches(s)
  s:write("f.txt", "a\nb\nc\n")
  s:write("theirs_gone.txt", "keep\n")
  s:write("ours_gone.txt", "keep\n")
  s:git({ "add", "." })
  s:git({ "commit", "-q", "-m", "base" })
  s:git({ "checkout", "-q", "-b", "side" })
  s:write("f.txt", "a\nTHEIRS\nc\n")
  s:git({ "rm", "-q", "theirs_gone.txt" })
  s:write("ours_gone.txt", "theirs edit\n")
  s:git({ "commit", "-q", "-am", "theirs" })
  s:write("h.txt", "h\n")
  s:git({ "add", "h.txt" })
  s:git({ "commit", "-q", "-m", "side extra" })
  s:git({ "checkout", "-q", "main" })
  s:write("f.txt", "a\nOURS\nc\n")
  s:write("theirs_gone.txt", "ours edit\n")
  s:git({ "rm", "-q", "ours_gone.txt" })
  s:git({ "commit", "-q", "-am", "ours" })
end

local function merging(s)
  branches(s)
  s:git({ "merge", "-q", "side" }, { allow_failure = true })
end

local function rebasing(s)
  branches(s)
  s:git({ "checkout", "-q", "side" })
  s:git({ "rebase", "-q", "main" }, { allow_failure = true })
end

return {
  {
    name = "parity: the header names the merged branch and the rebase target",
    fixture = merging,
    run = function(s)
      s:open_status()
      s:wait("merge header", function() return has_line(s, "Merging side") end)
      s:git({ "merge", "--abort" })
      s:git({ "checkout", "-q", "side" })
      s:git({ "rebase", "-q", "main" }, { allow_failure = true })
      s:keys("r")
      s:wait("rebase header", function() return has_line(s, "Rebasing side onto main (1/2)") end)
    end,
  },
  {
    name = "parity: a merge of a commit no ref points at still shows its SHA",
    fixture = function(s)
      branches(s)
      s:git({ "merge", "-q", "side~1" }, { allow_failure = true })
    end,
    run = function(s)
      s:open_status()
      s:wait("sha header", function() return has_line(s, "Merging " .. short(s, "side~1")) end)
    end,
  },
  {
    name = "parity: 2X takes ours after confirming; the file stays unmerged until s",
    fixture = merging,
    run = function(s)
      local stages = unmerged(s)
      s:write("f.txt", "a\nhalf done\nc\n")
      s:open_status()
      s:search("f.txt")
      s:keys("2X")
      answer(s, "2")
      s:settle()
      equal(s:read("f.txt"), "a\nhalf done\nc\n", "Cancel keeps the edit")
      s:search("f.txt")
      s:keys("2X")
      answer(s, "1")
      s:wait("ours written", function() return s:read("f.txt") == "a\nOURS\nc\n" end)
      equal(unmerged(s), stages, "index untouched: still unmerged")
      s:settle()
      s:search("f.txt")
      s:keys("s")
      s:wait("resolved", function() return s:git({ "ls-files", "-u", "--", "f.txt" }) == "" end)
      equal(s:git({ "show", ":f.txt" }), "a\nOURS\nc", "ours staged")
    end,
  },
  {
    name = "parity: 3X takes theirs and reloads the open buffer",
    fixture = merging,
    run = function(s)
      s:keys(":edit f.txt<CR>")
      s:wait("file open", function() return s:eval("vim.fn.expand('%:t')") == "f.txt" end)
      s:open_status()
      s:search("f.txt")
      s:keys("3X")
      answer(s, "1")
      s:wait("theirs written", function() return s:read("f.txt") == "a\nTHEIRS\nc\n" end)
      s:settle()
      local buffer_lines = s:eval([[vim.api.nvim_buf_get_lines(vim.fn.bufnr("f.txt"), 0, -1, false)]])
      equal(buffer_lines, { "a", "THEIRS", "c" }, "open buffer reloaded")
    end,
  },
  {
    name = "parity: 2X on a file ours deleted removes it; s then stages the deletion",
    fixture = merging,
    run = function(s)
      s:open_status()
      s:search("ours_gone.txt")
      s:keys("2X")
      answer(s, "1")
      s:wait("file removed", function() return not exists(s, "ours_gone.txt") end)
      expect(s:git({ "ls-files", "-u", "--", "ours_gone.txt" }) ~= "", "still unmerged")
      s:settle()
      s:search("ours_gone.txt")
      s:keys("s")
      s:wait("deletion staged", function() return s:git({ "ls-files", "--", "ours_gone.txt" }) == "" end)
    end,
  },
  {
    name = "parity: 3X on a file theirs deleted removes it; 2X on it takes ours",
    fixture = merging,
    run = function(s)
      s:open_status()
      s:search("theirs_gone.txt")
      s:keys("2X")
      answer(s, "1")
      s:wait("ours kept", function() return s:read("theirs_gone.txt") == "ours edit\n" end)
      s:settle()
      s:search("theirs_gone.txt")
      s:keys("3X")
      answer(s, "1")
      s:wait("file removed", function() return not exists(s, "theirs_gone.txt") end)
      expect(s:git({ "ls-files", "-u", "--", "theirs_gone.txt" }) ~= "", "still unmerged")
    end,
  },
  {
    name = "parity: plain X on a conflict row points at 2X/3X and changes nothing",
    fixture = merging,
    run = function(s)
      local stages, before = unmerged(s), s:read("f.txt")
      s:open_status()
      s:search("f.txt")
      s:keys("X")
      s:wait("hint", function() return messages(s):find("2X", 1, true) ~= nil end)
      s:settle()
      equal(unmerged(s), stages, "index untouched")
      equal(s:read("f.txt"), before, "worktree untouched")
    end,
  },
  {
    name = "parity: 2X refuses while the file has unsaved edits in a buffer",
    fixture = merging,
    run = function(s)
      local before = s:read("f.txt")
      s:keys(":edit f.txt<CR>")
      s:wait("file open", function() return s:eval("vim.fn.expand('%:t')") == "f.txt" end)
      s:keys("Gounsaved<Esc>")
      s:wait("modified", function() return s:eval("vim.bo.modified") end)
      s:open_status()
      s:search("f.txt")
      s:keys("2X")
      s:wait("refusal", function() return messages(s):find("unsaved", 1, true) ~= nil end)
      s:settle()
      equal(s:read("f.txt"), before, "worktree untouched")
      s:keys(":bufdo set nomodified<CR>")
    end,
  },
  {
    name = "parity: visual 2X takes ours for every selected conflict, skipping plain changes",
    fixture = function(s)
      merging(s)
      s:write("dirty.txt", "x\n")
      s:git({ "add", "dirty.txt" })
      s:write("dirty.txt", "y\n")
    end,
    run = function(s)
      s:open_status()
      s:keys("ggVG2X")
      answer(s, "1")
      s:wait("ours everywhere", function()
        return s:read("f.txt") == "a\nOURS\nc\n" and not exists(s, "ours_gone.txt")
          and s:read("theirs_gone.txt") == "ours edit\n"
      end)
      s:settle()
      equal(s:read("dirty.txt"), "y\n", "a plain change is not discarded by 2X")
      expect(messages(s):find("dirty.txt", 1, true), "the skipped change is named")
    end,
  },
  {
    name = "parity: re edits the rebase todo in Neovim; Git uses the edit",
    fixture = rebasing,
    run = function(s)
      s:open_status()
      expect(mapped(s, "re"), "re mapped during a rebase")
      s:keys("re")
      s:wait("todo editor", function()
        return s:eval("vim.fn.expand('%:t')") == "git-rebase-todo" and s:mode().mode == "n"
      end)
      s:keys([[:%s/^pick \(\x\+ # side extra\)/drop \1/<CR>:wq<CR>]])
      s:wait("todo rewritten", function()
        local todo = s:read(".git/rebase-merge/git-rebase-todo") or ""
        return todo:find("^drop ") ~= nil
      end)
      s:write("f.txt", "a\nREBASED\nc\n")
      s:git({ "rm", "-q", "--ignore-unmatch", "ours_gone.txt" })
      s:git({ "add", "-A" })
      s:settle()
      s:keys("rr")
      s:wait("commit editor", function() return s:eval("vim.fn.expand('%:t')") == "COMMIT_EDITMSG" end)
      s:keys(":wq<CR>")
      s:wait("rebase finished", function()
        return s:git({ "branch", "--show-current" }) == "side"
          and vim.fn.isdirectory(s:git({ "rev-parse", "--absolute-git-dir" }) .. "/rebase-merge") == 0
      end)
      equal(s:git({ "log", "--format=%s" }), "theirs\nours\nbase", "the dropped commit is gone")
    end,
  },
  {
    name = "parity: re is only offered for a rebase Git can edit the todo of",
    fixture = merging,
    run = function(s)
      s:open_status()
      expect(not mapped(s, "re"), "no re during a merge")
      s:git({ "merge", "--abort" })
      s:git({ "checkout", "-q", "side" })
      s:git({ "rebase", "-q", "--apply", "main" }, { allow_failure = true })
      s:keys("r")
      s:wait("rebase header", function() return has_line(s, "Rebasing side onto main (1/2)") end)
      s:settle()
      expect(mapped(s, "rr"), "rr mapped for the apply backend")
      expect(not mapped(s, "re"), "no re for the apply backend, which has no todo")
    end,
  },
}
