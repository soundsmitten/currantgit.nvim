-- Adversarial cases for 2X/3X, re and the operation header (docs/issues/0010
-- parity slice). Verdicts come from real Git and the filesystem only.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end
local function has_line(s, text) return vim.tbl_contains(s:lines(), text) end
local function exists(s, path) return s:read(path) ~= nil end
local function index(s) return s:git({ "ls-files", "-s" }) end

local function answer(s, choice)
  s:wait("confirmation prompt", function() return s:mode().mode == "c" end)
  s:keys(choice .. "<CR>")
end

-- Each path conflicts UU on line 2; `deleted` paths are DU (ours deleted).
local function conflicts(s, paths, deleted)
  deleted = deleted or {}
  for _, path in ipairs(paths) do s:write(path, "a\nb\nc\n") end
  for _, path in ipairs(deleted) do s:write(path, "keep\n") end
  s:git({ "add", "-A" })
  s:git({ "commit", "-q", "-m", "base" })
  s:git({ "checkout", "-q", "-b", "side" })
  for _, path in ipairs(paths) do s:write(path, "a\nTHEIRS\nc\n") end
  for _, path in ipairs(deleted) do s:write(path, "theirs edit\n") end
  s:git({ "commit", "-q", "-am", "theirs" })
  s:git({ "checkout", "-q", "main" })
  for _, path in ipairs(paths) do s:write(path, "a\nOURS\nc\n") end
  for _, path in ipairs(deleted) do s:git({ "rm", "-q", "--", path }) end
  s:git({ "commit", "-q", "-am", "ours" })
  s:git({ "merge", "-q", "side" }, { allow_failure = true })
end

return {
  {
    name = "parity edge: 2X refuses after the conflict was resolved outside Neovim",
    fixture = function(s) conflicts(s, { "f.txt" }, { "gone.txt" }) end,
    run = function(s)
      s:open_status()
      s:write("f.txt", "a\nMINE\nc\n")
      s:git({ "add", "f.txt", "gone.txt" })
      local before = index(s)
      s:search("gone.txt")
      s:keys("2X")
      answer(s, "1")
      s:wait("refusal", function() return messages(s):find("changed since status was drawn", 1, true) ~= nil end)
      s:settle()
      expect(exists(s, "gone.txt"), "the resolved file was not deleted")
      s:search("f.txt")
      s:keys("2X")
      answer(s, "1")
      s:settle()
      equal(s:read("f.txt"), "a\nMINE\nc\n", "the resolved file was not overwritten")
      equal(index(s), before, "index untouched")
    end,
  },
  {
    name = "parity edge: 3X on a glob-named path touches only that path",
    fixture = function(s)
      conflicts(s, { "[ab].txt", "a.txt", "-x y é.txt" })
      s:write("untracked.txt", "u\n")
    end,
    run = function(s)
      local before_index = index(s)
      local a, dash = s:read("a.txt"), s:read("-x y é.txt")
      s:open_status()
      s:search("[ab].txt")
      s:keys("3X")
      answer(s, "1")
      s:wait("theirs written", function() return s:read("[ab].txt") == "a\nTHEIRS\nc\n" end)
      s:settle()
      equal(s:read("a.txt"), a, "a.txt untouched")
      equal(s:read("-x y é.txt"), dash, "dash path untouched")
      equal(s:read("untracked.txt"), "u\n", "untracked untouched")
      equal(index(s), before_index, "index untouched")
      s:search("-x y é.txt")
      s:keys("2X")
      answer(s, "1")
      s:wait("ours written", function() return s:read("-x y é.txt") == "a\nOURS\nc\n" end)
      equal(s:read("a.txt"), a, "a.txt still untouched")
    end,
  },
  {
    name = "parity edge: a count from a visual motion is not read as 2X/3X",
    fixture = function(s) conflicts(s, { "a.txt", "b.txt", "c.txt", "d.txt" }) end,
    run = function(s)
      local before = { s:read("a.txt"), s:read("b.txt"), s:read("c.txt"), s:read("d.txt") }
      s:open_status()
      s:search("a.txt")
      s:keys("V3jX")
      s:settle()
      local prompted = s:mode().mode == "c"
      if prompted then s:keys("2<CR>") end
      s:settle()
      expect(not prompted, "plain visual X after V3j must not prompt to take a side")
      equal({ s:read("a.txt"), s:read("b.txt"), s:read("c.txt"), s:read("d.txt") }, before, "worktree untouched")
    end,
  },
  {
    name = "parity edge: 1X and 4X on a conflict row change nothing",
    fixture = function(s) conflicts(s, { "f.txt" }, { "gone.txt" }) end,
    run = function(s)
      local before, stages = s:read("f.txt"), s:git({ "ls-files", "-u" })
      s:open_status()
      for _, keys in ipairs({ "1X", "4X", "23X" }) do
        s:search("gone.txt")
        s:keys(keys)
        s:settle()
        if s:mode().mode == "c" then s:keys("<Esc>") end
        s:settle()
        expect(exists(s, "gone.txt"), keys .. " must not delete")
        s:search("f.txt")
        s:keys(keys)
        s:settle()
        if s:mode().mode == "c" then s:keys("<Esc>") end
        s:settle()
        equal(s:read("f.txt"), before, keys .. " must not rewrite")
      end
      equal(s:git({ "ls-files", "-u" }), stages, "index untouched")
    end,
  },
  {
    name = "parity edge: visual 2X refuses all when one selected conflict went stale",
    fixture = function(s) conflicts(s, { "a.txt", "b.txt" }, { "gone.txt" }) end,
    run = function(s)
      local a = s:read("a.txt")
      s:open_status()
      s:write("b.txt", "a\nMINE\nc\n")
      s:git({ "add", "b.txt" })
      s:keys("ggVG2X")
      answer(s, "1")
      s:wait("refusal", function() return messages(s):find("changed since status was drawn", 1, true) ~= nil end)
      s:settle()
      equal(s:read("a.txt"), a, "a.txt untouched")
      expect(exists(s, "gone.txt"), "gone.txt not deleted")
      equal(s:read("b.txt"), "a\nMINE\nc\n", "b.txt untouched")
    end,
  },
  {
    name = "parity edge: 2X deletion does not follow a symlinked parent directory out of the repo",
    fixture = function(s)
      conflicts(s, {}, { "d/f.txt" })
      -- After the merge stops: replace d/ with a symlink to a directory
      -- outside the repository holding a same-named file.
      local outside = s.dir .. "-outside"
      vim.fn.mkdir(outside, "p")
      vim.fn.writefile({ "precious" }, outside .. "/f.txt")
      vim.fn.delete(s.dir .. "/d", "rf")
      vim.uv.fs_symlink(outside, s.dir .. "/d")
      s.outside = outside
    end,
    run = function(s)
      expect(s:git({ "ls-files", "-u", "--", "d/f.txt" }) ~= "", "still unmerged")
      expect(vim.uv.fs_stat(s.outside .. "/f.txt") ~= nil, "outside file present before 2X")
      s:open_status()
      s:search("d/f.txt")
      s:keys("2X")
      if s:mode().mode == "c" or pcall(function()
        s:wait("prompt", function() return s:mode().mode == "c" end)
      end) then
        s:keys("1<CR>")
      end
      s:settle()
      expect(vim.uv.fs_stat(s.outside .. "/f.txt") ~= nil,
        "a file outside the repository was deleted through a symlinked directory")
      local said = s:eval("vim.api.nvim_exec2('messages', { output = true }).output")
      expect(said:find("d is a symbolic link", 1, true), "the refusal says why: %s", said)
    end,
  },
  {
    name = "parity edge: 3X on a submodule conflict takes theirs or refuses",
    fixture = function(s)
      local src = s.dir .. "-subsrc"
      local function g(dir, args)
        local r = vim.system(vim.list_extend({ "git", "-C", dir }, args), {
          env = { GIT_CONFIG_GLOBAL = "/dev/null", GIT_CONFIG_NOSYSTEM = "1", GIT_AUTHOR_NAME = "a",
            GIT_AUTHOR_EMAIL = "a@b", GIT_COMMITTER_NAME = "a", GIT_COMMITTER_EMAIL = "a@b" },
          text = true,
        }):wait()
        assert(r.code == 0, r.stderr)
        return vim.trim(r.stdout)
      end
      vim.fn.mkdir(src, "p")
      g(src, { "init", "-q", "-b", "main" })
      g(src, { "commit", "-q", "--allow-empty", "-m", "1" })
      g(src, { "branch", "a" })
      g(src, { "branch", "b" })
      g(src, { "checkout", "-q", "a" })
      g(src, { "commit", "-q", "--allow-empty", "-m", "a" })
      g(src, { "checkout", "-q", "b" })
      g(src, { "commit", "-q", "--allow-empty", "-m", "b" })
      s.theirs = g(src, { "rev-parse", "b" })
      s.ours = g(src, { "rev-parse", "a" })
      g(src, { "checkout", "-q", "main" })
      s:git({ "-c", "protocol.file.allow=always", "submodule", "add", "-q", src, "m" })
      s:git({ "commit", "-q", "-m", "base" })
      s:git({ "checkout", "-q", "-b", "side" })
      g(s.dir .. "/m", { "checkout", "-q", s.theirs })
      s:git({ "commit", "-q", "-am", "side" })
      s:git({ "checkout", "-q", "main" })
      g(s.dir .. "/m", { "checkout", "-q", s.ours })
      s:git({ "commit", "-q", "-am", "ours" })
      s:git({ "merge", "-q", "side" }, { allow_failure = true })
      s.g = g
    end,
    run = function(s)
      expect(s:git({ "ls-files", "-u", "--", "m" }) ~= "", "submodule conflict")
      s:open_status()
      s:search(" m")
      s:keys("3X")
      if pcall(function() s:wait("prompt", function() return s:mode().mode == "c" end) end) then
        s:keys("1<CR>")
      end
      s:settle()
      local head = s.g(s.dir .. "/m", { "rev-parse", "HEAD" })
      local msgs = messages(s):lower()
      local warned = msgs:find("submodule", 1, true) ~= nil or msgs:find("unavailable", 1, true) ~= nil
      expect(head == s.theirs or warned,
        "3X on a submodule neither moved it to theirs nor refused (HEAD is ours: %s)", tostring(head == s.ours))
    end,
  },
  {
    name = "parity edge: during a rebase 2X takes the onto side, 3X the replayed commit",
    fixture = function(s)
      conflicts(s, { "f.txt" })
      s:git({ "merge", "--abort" })
      s:git({ "checkout", "-q", "side" })
      s:git({ "rebase", "-q", "main" }, { allow_failure = true })
    end,
    run = function(s)
      s:open_status()
      s:search("f.txt")
      s:keys("2X")
      answer(s, "1")
      s:wait("onto side", function() return s:read("f.txt") == "a\nOURS\nc\n" end)
      s:settle()
      s:search("f.txt")
      s:keys("3X")
      answer(s, "1")
      s:wait("replayed side", function() return s:read("f.txt") == "a\nTHEIRS\nc\n" end)
    end,
  },
  {
    name = "parity edge: 3X on add/add and on a binary conflict",
    fixture = function(s)
      s:write("base.txt", "x\n")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "base" })
      s:git({ "checkout", "-q", "-b", "side" })
      s:write("new.txt", "theirs\n")
      s:write("bin.dat", "T\0heirs")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "theirs" })
      s:git({ "checkout", "-q", "main" })
      s:write("new.txt", "ours\n")
      s:write("bin.dat", "O\0urs")
      s:git({ "add", "." })
      s:git({ "commit", "-q", "-m", "ours" })
      s:git({ "merge", "-q", "side" }, { allow_failure = true })
    end,
    run = function(s)
      s:open_status()
      s:search("new.txt")
      s:keys("3X")
      answer(s, "1")
      s:wait("theirs", function() return s:read("new.txt") == "theirs\n" end)
      s:settle()
      s:search("bin.dat")
      s:keys("3X")
      answer(s, "1")
      s:wait("binary theirs", function() return s:read("bin.dat") == "T\0heirs" end)
      expect(s:git({ "ls-files", "-u", "--", "bin.dat" }) ~= "", "still unmerged")
    end,
  },
  {
    name = "parity edge: re refuses after the rebase ended outside Neovim",
    fixture = function(s)
      conflicts(s, { "f.txt" })
      s:git({ "merge", "--abort" })
      s:git({ "checkout", "-q", "side" })
      s:git({ "rebase", "-q", "main" }, { allow_failure = true })
    end,
    run = function(s)
      s:open_status()
      local head = s:git({ "rev-parse", "HEAD" })
      s:git({ "rebase", "--abort" })
      s:keys("re")
      s:wait("refusal", function() return messages(s):find("changed since status was drawn", 1, true) ~= nil end)
      s:settle()
      expect(s:eval("vim.fn.expand('%:t')") ~= "git-rebase-todo", "no todo editor")
      expect(head ~= s:git({ "rev-parse", "HEAD" }), "abort moved HEAD back as Git did")
    end,
  },
  {
    name = "parity edge: header with a tag and branch of the same name, and an onto no ref names",
    fixture = function(s)
      conflicts(s, { "f.txt" })
      s:git({ "merge", "--abort" })
      s:git({ "tag", "side", "side" })
      s:git({ "merge", "-q", "side" }, { allow_failure = true })
    end,
    run = function(s)
      s:open_status()
      local header
      for _, line in ipairs(s:lines()) do if line:match("^Merging ") then header = line end end
      expect(header == "Merging heads/side" or header == "Merging side", "header: %s", tostring(header))
      s:git({ "merge", "--abort" })
      s:git({ "checkout", "-q", "side" })
      s:git({ "rebase", "-q", "--onto", "main~0", "main" }, { allow_failure = true })
      s:keys("r")
      s:wait("rebase header", function() return has_line(s, "Rebasing side onto main (1/1)") end)
    end,
  },
  {
    name = "parity edge: an octopus merge names every merged head, in MERGE_HEAD order",
    fixture = function(s)
      s:write("f.txt", "a\nb\nc\n")
      s:write("x.txt", "x\n")
      s:git({ "add", "-A" })
      s:git({ "commit", "-q", "-m", "base" })
      s:git({ "checkout", "-q", "-b", "x" })
      s:write("x.txt", "x changed\n")
      s:git({ "commit", "-q", "-am", "x" })
      s:git({ "checkout", "-q", "-b", "y", "main" })
      s:write("f.txt", "a\nTHEIRS\nc\n")
      s:git({ "commit", "-q", "-am", "y" })
      s:git({ "checkout", "-q", "main" })
      s:write("f.txt", "a\nOURS\nc\n")
      s:git({ "commit", "-q", "-am", "ours" })
      s:git({ "merge", "-q", "x", "y" }, { allow_failure = true })
    end,
    run = function(s)
      local heads = vim.split(s:read(".git/MERGE_HEAD") or "", "\n", { trimempty = true })
      equal(#heads, 2, "Git recorded both heads")
      s:open_status()
      s:wait("octopus header", function() return has_line(s, "Merging x, y") end)
    end,
  },
}
