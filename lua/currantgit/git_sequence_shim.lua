-- Git runs this as GIT_SEQUENCE_EDITOR for Rw, Rm, Rd and Rf (see
-- git_editor.sequence): `nvim --headless --clean -l <this file> <verb>
-- <commit> <todo>`. It changes the first step of the todo from pick to
-- <verb>, and only if that step picks <commit>; otherwise it exits 1, and
-- Git stops before doing anything ("there was a problem with the editor").
-- The verb "keep" hands the todo back unchanged (Rf: autosquash as Git
-- planned it).

local verb, commit, file = arg[1], arg[2], arg[3]
local function fail(message)
  io.stderr:write("CurrantGit: " .. message .. "\n")
  os.exit(1)
end
if not verb or not commit or not file then fail("the sequence editor was started without a todo") end
if verb == "keep" then os.exit(0) end

local handle = io.open(file, "rb")
if not handle then fail("could not read " .. file) end
local text = handle:read("*a")
handle:close()

-- The first line is the first step: Git writes the commands first, its
-- help comments after.
local first, rest = text:match("^([^\n]*)(.*)$")
local eol = first:match("\r$") or ""
first = first:gsub("\r$", "")
local word, sha, tail = first:match("^(%a+)%s+(%x+)(.*)$")
if (word ~= "pick" and word ~= "p") or not sha or #sha < 4 or commit:sub(1, #sha) ~= sha then
  fail("the rebase did not start with the commit expected (" .. commit:sub(1, 7) .. "); nothing was changed")
end

-- The full SHA, not Git's abbreviation: Git resolves the word like rev-parse,
-- and a short SHA that is also a branch name names the branch.
handle = io.open(file, "wb")
if not handle then fail("could not write " .. file) end
handle:write(verb .. " " .. commit .. tail .. eol .. rest)
handle:close()
os.exit(0)
