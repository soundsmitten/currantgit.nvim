-- Conflict resolution, issue 0010 slice 4: a suggested merge for regions
-- where the two sides change different lines, and files rerere already
-- resolved. Suggestions only ever edit the result buffer, on `cm`.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local function messages(s) return s:eval("vim.api.nvim_exec2('messages', { output = true }).output") end
local function has_message(s, text) return messages(s):find(text, 1, true) ~= nil end
local function unmerged(s) return s:git({ "ls-files", "-u" }) end

local function find_line(s, pattern)
  for _, line in ipairs(s:lines()) do
    if line:match(pattern) then return line end
  end
end

-- f.txt: ours changes line 2, theirs line 3, so Git conflicts on adjacent
-- lines that never overlap. g.txt: both change the same line.
local function conflicted(style)
  return function(s)
    if style then s:git({ "config", "merge.conflictStyle", style }) end
    s:write("f.txt", "1\n2\n3\n4\n5\n")
    s:write("g.txt", "x\n")
    s:git({ "add", "." })
    s:git({ "commit", "-q", "-m", "base" })
    s:git({ "checkout", "-q", "-b", "side" })
    s:write("f.txt", "1\n2\nT\n4\n5\n")
    s:write("g.txt", "theirs\n")
    s:git({ "commit", "-q", "-am", "theirs" })
    s:git({ "checkout", "-q", "main" })
    s:write("f.txt", "1\nA\n3\n4\n5\n")
    s:write("g.txt", "ours\n")
    s:git({ "commit", "-q", "-am", "ours" })
    s:git({ "merge", "-q", "side" }, { allow_failure = true })
  end
end

local function open_resolver(s, path)
  s:open_status()
  s:search(path)
  s:keys("<CR>")
  s:wait("resolver for " .. path, function()
    return s:eval("vim.b.currantgit_conflict_pane") == "result" and s:eval("vim.fn.expand('%:t')") == path
  end)
  s:keys("gg]x")
  s:wait("cursor on the region", function() return s:line():match("^<<<<<<<") ~= nil end)
end

-- Text of every virtual line CurrantGit drew in the result buffer.
local function preview(s)
  return s:eval([[(function()
    local ns = vim.api.nvim_create_namespace("currantgit_conflict")
    local out = {}
    for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(0, ns, 0, -1, { details = true })) do
      for _, chunks in ipairs(mark[4].virt_lines or {}) do
        local text = {}
        for _, chunk in ipairs(chunks) do text[#text + 1] = chunk[1] end
        out[#out + 1] = table.concat(text)
      end
    end
    return out
  end)()]])
end

local function suggestion_case(style)
  return function(s)
    local stages = unmerged(s)
    local on_disk = s:read("f.txt")
    open_resolver(s, "f.txt")
    local shown = table.concat(preview(s), "\n")
    expect(shown:find("cm", 1, true), "preview names the key: %s", shown)
    expect(shown:find("A", 1, true) and shown:find("T", 1, true), "preview shows both changes: %s", shown)
    s:keys("cm")
    s:wait("suggestion taken", function()
      return vim.deep_equal(s:lines(), { "1", "A", "T", "4", "5" })
    end)
    equal(s:read("f.txt"), on_disk, "nothing written to disk")
    equal(unmerged(s), stages, "index untouched")
    expect(s:eval("vim.wo.winbar"):find("1 of 1 resolved", 1, true), "region counted as resolved")
    s:keys("u")
    s:wait("one u brings the markers back", function() return find_line(s, "^<<<<<<<") ~= nil end)
  end
end

-- f.txt resolved once and recorded, then the merge is replayed: rerere
-- writes the resolution into the worktree and leaves the index unmerged.
local function rerere_replayed(s)
  conflicted()(s)
  s:git({ "merge", "--abort" })
  s:git({ "config", "rerere.enabled", "true" })
  s:git({ "merge", "-q", "side" }, { allow_failure = true })
  s:write("f.txt", "1\nA\nT\n4\n5\n")
  s:git({ "add", "f.txt" })
  s:git({ "rerere" })
  s:git({ "merge", "--abort" })
  s:git({ "merge", "-q", "side" }, { allow_failure = true })
  assert(s:read("f.txt") == "1\nA\nT\n4\n5\n", "rerere did not replay the resolution")
  assert(unmerged(s):find("f.txt", 1, true), "f.txt should still be unmerged")
end

return {
  {
    name = "suggest: status counts regions with a suggested merge",
    fixture = conflicted(),
    run = function(s)
      s:open_status()
      s:wait("conflict rows", function() return find_line(s, "f%.txt") ~= nil end)
      expect(find_line(s, "f%.txt.*0/1, 1 suggested"), "f.txt row counts its suggestion")
      local g = find_line(s, "g%.txt")
      expect(g:find("0/1", 1, true) and not g:find("suggested", 1, true), "g.txt has none")
    end,
  },
  {
    name = "suggest: cm takes the suggested merge into the buffer only (merge-style markers)",
    fixture = conflicted(),
    run = suggestion_case(),
  },
  {
    name = "suggest: the same suggestion from diff3 markers",
    fixture = conflicted("diff3"),
    run = suggestion_case(),
  },
  {
    name = "suggest: the same suggestion from zdiff3 markers",
    fixture = conflicted("zdiff3"),
    run = suggestion_case(),
  },
  {
    name = "suggest: cm explains when both sides change the same lines",
    fixture = conflicted(),
    run = function(s)
      open_resolver(s, "g.txt")
      local before = s:lines()
      equal(preview(s), {}, "no preview")
      s:keys("cm")
      s:wait("explanation", function() return has_message(s, "no suggested merge") end)
      s:settle()
      equal(s:lines(), before, "buffer unchanged")
    end,
  },
  {
    name = "suggest: rerere's replayed resolution is named in status and can be staged",
    fixture = rerere_replayed,
    run = function(s)
      s:open_status()
      s:wait("f.txt row", function() return find_line(s, "f%.txt") ~= nil end)
      expect(find_line(s, "f%.txt.*resolved by rerere"), "f.txt row says rerere resolved it")
      expect(not find_line(s, "g%.txt.*rerere"), "g.txt is a plain conflict")
      s:search("f.txt")
      s:keys("s")
      s:wait("f.txt staged", function() return not unmerged(s):find("f.txt", 1, true) end)
    end,
  },
  {
    name = "suggest: a hand resolution with rerere on is not credited to rerere",
    fixture = function(s)
      conflicted()(s)
      s:git({ "merge", "--abort" })
      s:git({ "config", "rerere.enabled", "true" })
      s:git({ "merge", "-q", "side" }, { allow_failure = true })
      s:write("f.txt", "1\nA\nT\n4\n5\n")
    end,
    run = function(s)
      s:open_status()
      s:wait("f.txt row", function() return find_line(s, "f%.txt") ~= nil end)
      local row = find_line(s, "f%.txt")
      expect(row:find("1/1", 1, true) and not row:find("rerere", 1, true), "hand resolution: %s", row)
    end,
  },
}
