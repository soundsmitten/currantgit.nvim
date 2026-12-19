-- Paths with control characters (docs/iterations/0038). Git allows any
-- byte but NUL and "/" in a path; buffer lines cannot hold a newline, so
-- rows show it escaped while actions keep using the real path.

local h = require("e2e.harness")
local expect, equal = h.expect, h.equal

local NAME = "a\nb.txt"

local function find_line(s, text)
  for _, line in ipairs(s:lines()) do
    if line:find(text, 1, true) then return line end
  end
end

return {
  {
    name = "unusual paths: a newline in a file name shows escaped and stages the real file",
    fixture = function(s)
      s:git({ "commit", "-q", "--allow-empty", "-m", "init" })
      s:write(NAME, "x\n")
      s:write("tab\there.txt", "y\n")
    end,
    run = function(s)
      s:open_status()
      s:wait("escaped row", function() return find_line(s, [[a\nb.txt]]) ~= nil end)
      expect(find_line(s, "tab\there.txt"), "a tab stays a tab")
      s:search([[a\nb.txt]])
      s:keys("s")
      s:wait("staged", function()
        return s:git({ "diff", "--cached", "--name-only", "-z" }):find(NAME, 1, true) ~= nil
      end)
      s:wait("row moved to Staged", function()
        local staged = false
        for _, line in ipairs(s:lines()) do
          if line:match("^Staged") then staged = true end
          if staged and line:find([[a\nb.txt]], 1, true) then return true end
        end
        return false
      end)
      s:keys(":GitActivity<CR>")
      s:wait("activity opens", function() return s:eval("vim.b.currantgit_title") == "activity" end)
    end,
  },
  {
    name = "unusual paths: <CR>, D and b open a tracked file whose name has a newline",
    fixture = function(s)
      s:write(NAME, "x\n")
      s:git({ "add", "-A" })
      s:git({ "commit", "-q", "-m", "init" })
      s:write(NAME, "x2\n")
    end,
    run = function(s)
      local function from_status(key, check, what)
        s:open_status()
        s:search([[a\nb.txt]])
        s:keys(key)
        s:wait(what, check)
        s:keys(":tabonly | only<CR>")
      end
      from_status("<CR>", function()
        return s:eval("vim.api.nvim_buf_get_name(0)"):sub(-#NAME) == NAME and s:lines()[1] == "x2"
      end, "the real file opened")
      from_status("D", function()
        return #s:eval("vim.api.nvim_tabpage_list_wins(0)") == 2 and s:eval("vim.wo.diff")
      end, "side-by-side diff")
      from_status("b", function()
        return s:eval("vim.b.currantgit_title") ~= nil and s:eval("vim.api.nvim_buf_get_name(0)"):find("blame", 1, true) ~= nil
      end, "blame")
    end,
  },
}
