# Gotchas

Concrete Git and Neovim landmines discovered the hard way while building
CurrantGit — verified empirically, not from memory. Check here before you
re-derive one of these from scratch, and add to it when you find a new one.
This is a knowledge base, not a policy: for the rules that follow from these,
see [`AGENTS.md`](../AGENTS.md) and [`development.md`](development.md)'s Git
safety doctrine. For the specific decisions made in response to some of
these, see [`decisions/`](decisions/).

## Git

- **`git restore --staged <path>` on an unmerged path exits 0 and silently
  "resolves" it**: all three conflict stages are replaced by HEAD's version
  at stage 0, the markers stay in the worktree, and the file leaves `git
  status`'s unmerged list (shows as ` M`). A status toggle that unstages
  anything with a non-space X code did exactly this on `UU` rows. Conflict
  XY codes are not a staged/unstaged pair; never route them to unstage.
  Verified on git 2.50.1; regression in tests/e2e/operations.lua.

- **Conflict markers are not always 7 characters.** The
  `conflict-marker-size` attribute (`git help gitattributes`) sets their
  length, longer or shorter. Read it with `git check-attr -z
  conflict-marker-size -- <paths>` (literal paths; output `path NUL attr NUL
  value NUL`, value `unspecified` means 7) instead of hardcoding 7. A
  hardcoded check let a file with 9-character markers be staged.

- **`git cherry-pick --continue` and `git revert --continue` commit without
  opening an editor**, unlike `rebase --continue` and `merge --continue`
  (git 2.50.1, `GIT_EDITOR` set to a recorder: never called).


- **`git rebase -i` todo lines are `pick <sha> # <subject>` in Git 2.50**,
  with the subject as a comment. Older Git wrote `pick <sha> <subject>`.
  Don't parse the subject out of a todo line; if you must match one, allow
  both forms. Verified with `GIT_SEQUENCE_EDITOR` printing the todo.
  The `#` before the subject is a literal `#` whatever `core.commentChar`
  is (`;` and `core.commentString=//` both still wrote `# c2`), but comment
  *lines* use the comment character, and that can be a letter: with
  `core.commentChar=x`, Git reads `x note` as a comment, not `exec note`
  (git 2.50.1). "A line not starting with a letter is a comment" is wrong.

- **A todo line's commit is a whole revision word, resolved like `git
  rev-parse`.** Git takes everything up to the first whitespace and runs
  `get_oid` on it, so a hand-edited `pick abc1234~1` picks the parent, and a
  short hex word that is also a branch name picks the branch (verified: a
  branch named like c4's 7-char SHA made `pick <that word>` apply c1). Don't
  match `%x+` and call the rest the subject.
  This holds for the todo Git writes itself, too: with a branch named like
  c2's short SHA, an untouched `git rebase -i` picked the branch's commit
  ("warning: refname ... is ambiguous") and stopped on an empty pick (git
  2.50.1). `git -c core.abbrev=no rebase -i` writes full SHAs, which Git
  resolves as objects. The R keys use it for every todo nobody reads
  (tests/e2e/rebase_keys_edges.lua); Ri, Ru and `:Git rebase -i` still
  show Git's short ones.

- **`git rebase` deletes an in-progress merge whose index is clean.** After
  `git merge --no-commit -s ours side`, `git rebase -i` ran without a word
  and removed `MERGE_HEAD` (git 2.50.1); only a dirty index stops it.
  Check for an operation in progress yourself before starting a rebase.

- **`git rebase -i --root` never empties a branch.** Dropping the only
  commit "Successfully rebased" onto Git's squash-onto commit: an empty
  tree with no message, now the branch tip. And in a shallow clone the
  boundary commit shows no parents (`%P` is empty), so `--root` turns it
  into a real root, cut off from the history it had (git 2.50.1).

- **`git show <rev>` fails if `<rev>` is also a file in the worktree**:
  `fatal: ambiguous argument 'c378533': both revision and filename`. End the
  revisions with `--` (git 2.50.1).

- **Staging during an open commit message does not change that commit.**
  `git commit` takes no `index.lock` while its editor is open (git 2.50.1):
  `git add` from elsewhere succeeds, the commit records the index as it was
  when the editor opened, and the newly staged file stays staged for the
  next commit. Verified in tests/e2e/commit_edges.lua's adversarial run.

- **`git status --short` renders a rename as one line**, `R  old -> new`.
  Slicing the path out of that line naively gives you the literal string
  `"old -> new"`, not a path. Use `git status --porcelain=v1 -z` instead —
  in `-z` output, a rename/copy entry is `to\0from\0` (destination first,
  `->` omitted, field order reversed from the human format) per
  `git help status`. See [`decisions/0004`](decisions/0004-status-parsing-uses-nul-delimited-porcelain.md).

- **A `---`/`+++` unified-diff header path is not always the raw filename.**
  Two independent Git mechanisms can transform it: (1) `core.quotePath`
  (default on) C-quotes/octal-escapes a path with "unusual" bytes -- and per
  `git help config`, double-quotes/backslash/control characters are
  *always* escaped this way regardless of that setting, while any byte above
  0x80 (i.e. any non-ASCII/unicode path) is escaped only under the default;
  (2) independently, a path containing a literal space gets exactly one
  literal trailing tab character appended (verified empirically: one tab
  regardless of how many embedded spaces), to disambiguate the path from a
  possible trailing text field in strict unified-diff format. Both can
  combine. There is no `-z`-equivalent for these header lines specifically —
  `-z` only changes `--raw`/`--numstat`/`--name-only`/`--name-status`
  output, not `diff --git`/`---`/`+++` lines (per `git help diff`). A parser
  extracting a hunk's real path from `+++ b/<path>` must undo both
  transformations, not assume the text after `b/` is the literal filename.
  See [`decisions/0011`](decisions/0011-unusual-path-diff-header-parsing.md).

- **Git's C-quoting of "unusual" path bytes uses the FULL C string-literal
  control-character escape set, not just `\t`/`\n`.** Verified empirically
  against real Git for every one of: `\a` (bell), `\b` (backspace), `\f`
  (form feed), `\n`, `\r` (carriage return), `\t`, `\v` (vertical tab) — plus
  `\"` and `\\`. A control byte with no named escape (e.g. 0x01) falls back
  to the 3-digit octal form (`\001`). An unquoting implementation that only
  special-cases the escapes its own test fixtures happened to exercise (a
  real mistake made and caught by independent review — see
  [`decisions/0011`](decisions/0011-unusual-path-diff-header-parsing.md)'s
  revision) will silently mangle a filename containing one of the others:
  `\r` decoding to the bare letter `r` instead of a carriage-return byte is
  exactly the kind of corruption of a stable identity field
  (`AGENTS.md` rule 6) this class of bug produces.

- **`-z` output is unquoted; the human format is not.** By default
  (`core.quotePath=true`), `git status`/`git diff` C-quote and
  octal-escape filenames containing tabs, newlines, quotes, backslashes, or
  most non-ASCII bytes in their human-readable output. `-z` output performs
  no quoting at all — raw bytes, NUL-terminated. If you're parsing Git
  porcelain output for real filenames, use `-z`, not string unescaping.

- **Non-conflict status codes can be built from the same letters as
  conflict codes.** The real "unmerged" codes are exactly `DD`, `AU`, `UD`,
  `UA`, `DU`, `AA`, `UU`. A pattern like `[DAU][DAU]` also matches `AD`
  (staged-add, then worktree-delete — a real, common, non-conflict state).
  Match the exact set, not a character class. See
  [`decisions/0007`](decisions/0007-exact-unmerged-status-code-set.md).

- **Git's default pathspec matching treats `*`, `?`, `[` as glob wildcards**,
  even for a plain literal filename you got back from `git status` (see
  `gitglossary(7)`, PATHSPECS). `git restore --worktree -- "a*file.txt"`
  against a repo containing both `afile.txt` and `a*file.txt` reverts both.
  Prefix a pathspec CurrantGit constructs itself with `:(literal)` to force
  an exact match. Do **not** apply this blanket rule to `:Git`'s raw
  user-typed arguments — that's an intentional escape hatch. See
  [`decisions/0002`](decisions/0002-literal-pathspecs-for-constructed-arguments.md).

- **`git blame`'s path argument is not a pathspec.** Its usage is
  `git blame [<rev-opts>] [<rev>] [--] <file>` — a single exact file, no
  glob expansion, no pathspec magic parsing at all. Prepending `:(literal)`
  to it *breaks* it (`fatal: no such path ':(literal)x' in HEAD`). Don't
  literal-guard blame's argument the way you would `add`/`restore`/`diff`.

- **`git blame --line-porcelain`'s per-line "group size" field is only on
  the first line of a same-commit run.** A parser that requires it on every
  line silently drops every subsequent line in that run. See
  [`decisions/0005`](decisions/0005-blame-porcelain-group-count-is-optional.md).

- **`git diff <rev>` and `git diff <rev1> <rev2>` are not "working tree
  diffs" for staging purposes**, even though neither passes `--cached`.
  Only a bare `git diff` (working tree vs index) or bare `git diff --cached`
  (index vs HEAD) is safe to build a `git apply --cached` action from. A
  historical two-revision diff can look identical to a live one and, if its
  "old" side happens to match the current index, silently create a phantom
  staged change when you "stage" one of its hunks. See
  [`decisions/0003`](decisions/0003-diff-mode-classification-for-hunk-mutation.md).

- **`git rev-parse --show-toplevel` (and any Git subprocess) without an
  explicit `cwd` uses the live process/editor working directory**, not
  whatever repository a buffer was originally opened against. If an action
  is scoped to a specific buffer/surface, pass its already-known root as an
  explicit `cwd`; don't re-resolve it from ambient state. See
  [`decisions/0001`](decisions/0001-buffer-scoped-actions-reuse-captured-root.md).

- **`git apply` is atomic by default.** `git help apply`: "For atomicity,
  git apply by default fails the whole patch and does not touch the working
  tree when some of the hunks do not apply." Verified this also holds for
  `--cached` (index-only) application: a patch whose context no longer
  matches the current index fails outright (non-zero exit, clear stderr) and
  leaves the index byte-for-byte unchanged — never a partial application.
  This only holds without `--reject`; CurrantGit's `stage_hunk`/`unstage_hunk`
  never pass `--reject`, so this guarantee applies to them.

- **`git apply --cached` only ever compares against the INDEX, never the
  working tree.** A hunk's patch text is generated once, when a diff is
  rendered. If the working tree changes again afterward but the index is
  still untouched, staging that (now visually stale) hunk still succeeds —
  it stages exactly what the diff showed at render time, not whatever the
  worktree contains now. This is correct, well-defined `git apply --cached`
  behavior, not data loss (the worktree's later edit is left completely
  alone) — but it means a CurrantGit diff buffer can go stale relative to
  the worktree without becoming stale relative to what it will actually
  stage. See
  [`decisions/0010`](decisions/0010-hunk-apply-edge-cases-verified-safe.md).

- **The bare `:<path>` object-specifier shorthand is ambiguous for a
  filename that itself starts with a digit 0-3 followed by a colon.**
  `git help gitrevisions`: `:[<n>:]<path>` optionally reads a leading stage
  number (0-3) and a colon before the path. For a real file named
  `2:file.txt`, `git show :2:file.txt` is parsed by Git itself as "stage 2,
  path `file.txt`" — not "stage 0, path `2:file.txt`" — and fails with a
  misleading "path does not exist" error. Use the explicit `:0:<path>` form
  instead: Git only strips one stage-number prefix, not a repeated one, so
  it resolves correctly even when the path itself starts with a
  digit-colon sequence. The `<rev>:<path>` form (e.g. `HEAD:<path>`) has no
  equivalent ambiguity — it takes everything after the first colon as the
  path unconditionally, regardless of what the path itself contains. See
  [`decisions/0012`](decisions/0012-open-deleted-explicit-index-stage.md).

- **A linked worktree's or a submodule's `.git` is a FILE, not a
  directory**, containing `gitdir: <path>`, pointing into the main
  repository's `.git/worktrees/<name>` (worktrees) or
  `.git/modules/<name>` (submodules). `git rev-parse --show-toplevel` run
  from inside either still correctly resolves to that worktree's/
  submodule's OWN working-directory root, not the main repository's --
  verified empirically, no special-casing needed in `repository_root()`.
  A submodule is a fully independent repository from Git's perspective:
  status/diff/stage all operate on it directly when run from inside it.

- **A submodule with uncommitted changes inside it cannot be staged from
  the parent repository at all, even though `git status` in the parent
  shows it as `M <name>`.** This is normal Git behavior, not a bug: the
  parent only ever tracks a submodule by its recorded commit SHA (the
  "gitlink"), and `git add <submodule-path>` has nothing to stage unless
  that recorded commit actually changed. A "dirty" submodule (uncommitted
  changes, same commit checked out) has no staged representation at the
  parent level -- staging only becomes possible once a real commit is made
  *inside* the submodule, which changes the gitlink the parent tracks. Don't
  mistake a silent, exit-0 no-op `git add` on a dirty submodule for a
  CurrantGit stage-action bug. See
  [`decisions/0013`](decisions/0013-worktrees-and-submodules-verified-safe.md).

- **A multi-file diff's *last* file having no `@@` hunk** (binary, pure
  mode/chmod change, 100%-similarity rename, empty file add/delete) is a
  normal, valid diff shape, not an edge case. A parser that assumes the
  last file always has a hunk will crash on it. See
  [`decisions/0006`](decisions/0006-diff-parse-tolerates-trailing-hunkless-file.md).

- **`git rev-parse --show-toplevel` itself fails cleanly (exit 128, `fatal:
  this operation must be run in a work tree`) inside a bare repository.**
  This means CurrantGit's `repository_root()` already refuses a bare
  repository before any status/diff/log/blame command is even attempted —
  no special bare-repo detection needed on top of the existing
  `repository_root()` failure check. Don't add redundant
  `--is-bare-repository` probing; verify first that the existing failure
  path doesn't already cover the case (see
  [`decisions/0009`](decisions/0009-bare-detached-unborn-verified-safe.md)).

- **`## HEAD (no branch)` and `## No commits yet on <branch>` are real,
  valid `git status --porcelain=v1 -z --branch` header lines** for detached
  HEAD and an unborn branch respectively — not malformed input. CurrantGit's
  status parser already passes them through as the branch display string
  as-is; no special-casing was needed once verified.

- **`git log`/`git blame` on an unborn branch (zero commits) fail with a
  real Git error** (`fatal: your current branch '<name>' does not have any
  commits yet` / `fatal: no such ref: HEAD`, both exit 128) rather than
  returning empty output. `git diff` on the same repo just succeeds with
  empty output (nothing to compare). All three are ordinary Git behavior a
  caller must be ready to see, not edge cases specific to this codebase.

- **The number of conflict regions depends on `merge.conflictStyle`.** The
  default `merge` style pulls lines both sides agree on out of a conflict and
  can coalesce two nearby conflicts into one region; `diff3` and `zdiff3`
  keep them as two (verified with real `git merge` and `git merge-file`). Any
  "resolved/total" count must re-merge with the repository's own style --
  `git merge-file` honors `merge.conflictStyle` from config -- or it will
  disagree with the markers Git actually wrote. `git merge-file` exits with
  the conflict count (capped at 127), and above 127 on error such as binary
  content.

- **Merge style also splits a conflict, so its regions are not a
  coarsening of diff3's.** Besides joining nearby conflicts, the default
  `merge` style cuts one diff3 region at runs of lines both sides share
  (verified with `git merge-file`, git 2.50.1): ours `P q c1..c4 o2`
  against theirs `p Q c1..c4 t2` over base `b` became two regions. The
  first half then had the same ours and theirs as a later, genuine `p q`
  conflict, and matching on sides alone gave it that conflict's base.
  Anchor regions by position as well: taking ours in every region yields
  the same file in every style.

- **`git rerere remaining` only knows paths recorded in `MERGE_RR`.** With
  rerere turned on after the merge started, or after `git rerere clear`,
  there is no `MERGE_RR` and `remaining` prints nothing at all, not even
  files that still have markers (git 2.50.1). A replayed resolution is
  dropped from `MERGE_RR` (which stays, possibly empty), so "absent from
  `remaining`" means "rerere resolved it" only while `MERGE_RR` exists.
- **`git worktree remove` deletes ignored files and nested worktrees.** It
  refuses only when `git status` in the worktree shows modified or
  untracked files. Ignored files (`.env`, build output) go with the
  directory, and so does another worktree nested under an ignored
  directory, uncommitted work included; Git then lists the nested one as
  prunable (git 2.50.1). CurrantGit's `X` refuses when another worktree is
  at or inside the one being removed. Regression in
  tests/e2e/worktrees_edges.lua.

- **`git worktree add <path>` with no branch runs `git branch --quiet
  <basename> HEAD` without `--`.** A directory named `-D` ran `git branch
  -D HEAD` and deleted `refs/heads/HEAD` (GIT_TRACE, git 2.50.1). Refuse a
  basename starting with "-".

- **`git worktree add <path> <name>` does not take `<name>` literally.**
  `-` means `@{-1}`; a branch named `HEAD` (only creatable with
  `update-ref`) gives a detached worktree at the commit HEAD; a name that
  is no longer a branch falls through to a tag or commit of that name,
  detached. A branch wins over a tag of the same name.

- **With `diff.suppressBlankEmpty=true` an empty line inside a hunk is a
  row, not padding** (git-config(1), git 2.50.1: a blank context line is
  printed empty). Code that trimmed trailing empty lines off a hunk body
  dropped a hunk's last row when it was blank context, and `git apply`
  rejected the whole Visual `s` patch as "corrupt patch". A hunk's patch is
  exactly the rows its `@@` header counts (plus `\ No newline`); never trim
  it further. Regression in tests/e2e/blank_context_edges.lua.

- **Combined diffs start with `diff --cc <path>`, not `diff --git`, and use
  `@@@` headers** (git-diff(1), COMBINED DIFF FORMAT; `git diff` shows one
  for every conflicted path during a merge). The format "was not meant to be
  applied": `git apply` answers "No valid patches in input". A parser that
  knows only `diff --git` folds the next file's header into the previous
  hunk, and an `@@@` header has no `-a,b +c,d` to parse. Regression in
  tests/e2e/blank_context_edges.lua.

## Neovim / test harness

- **`vim.system(..., { text = true })` turns CRLF into LF**
  (`:help vim.system()`), so Git output read that way has no `\r`, while
  the same content read with `io.open` keeps it. Conflict regions from
  `git merge-file` and markers parsed from the raw worktree file then never
  match, and a CRLF file's `=======\r` is not a marker at all: status
  counted an untouched CRLF conflict as `1/1` resolved.

- **A deferred RPC request (`nvim_exec_lua`, `nvim_buf_get_lines`, ...) hangs
  while the target Neovim is blocked waiting for input**, e.g. after an
  unmapped operator such as `ca` left it in operator-pending mode
  (`nvim_get_mode()` returns `{ mode = "no", blocking = true }`). `:help
  api-fast` documents it: deferred requests are queued with normal input.
  Check `nvim_get_mode()` (a fast call) before a deferred request, as
  `tests/e2e/harness.lua` does, or a test hangs instead of failing.

- **While the default `vim.ui.select` prompt is waiting for an answer,
  `nvim_get_mode()` reports `{ mode = "c", blocking = false }`, not
  `blocking = true`.** The default implementation uses `inputlist()`. An
  embedder (tests/e2e) that waits for `blocking` before answering will time
  out. Wait for mode `c`, then type the choice (`1<CR>`). Verified on
  Neovim 0.12.4.

- **A valid buffer ID does not make a saved cursor or window view valid after
  that buffer is reused.** A refreshed status, diff, or log projection may
  contain fewer or shorter lines than it did when `winsaveview()` and
  `nvim_win_get_cursor()` captured it. Before calling `winrestview()` or
  `nvim_win_set_cursor()`, clamp the saved line, byte column, and view fields
  against the buffer's current contents. Skip history entries whose buffers
  are no longer valid.

- **A Lua `nvim_create_user_command` callback's `args` field is the raw,
  unprocessed `<args>` text, not quote-aware.** `:help nvim_create_user_command()`
  documents `args` as "Args passed to the command, if any. `<args>`" — the
  quote-aware forms are the *separate* `<q-args>` (whole remainder as one
  expression-quoted string) and `<f-args>` (whitespace-split, individually
  quoted) escape sequences, neither of which a Lua callback receives. A
  plain `vim.fn.split(args, [[\s\+]], true)` on `command.args` will happily
  split `commit -m "two words"` into `{"commit", "-m", "\"two", "words\""}`.
  See [`decisions/0008`](decisions/0008-git-command-quote-aware-argument-splitting.md).

- **A synchronous `vim.notify(msg, ERROR)` (or `WARN`) inside a user-command
  callback re-raises as a Vim error (`E5108`) when that command is invoked
  through `vim.cmd()`/`nvim_exec2()`, but not when invoked through real
  cmdline key input (`nvim_feedkeys(":Cmd<CR>", "x", false)`).** This is an
  artifact of `nvim_exec2`'s error propagation for the invocation path, not
  of `vim.notify` itself or of how a real `:Cmd<CR>` keypress behaves. A test
  that drives a command expected to synchronously `vim.notify(ERROR)` should
  dispatch it via `nvim_feedkeys`, not `vim.cmd()`, or the test will see an
  uncaught Lua error instead of the graceful notification the real user
  sees.

- **Waiting on a buffer's `filetype`/a `vim.b` flag after triggering an
  async refresh can return before the refresh actually ran**, if the same
  buffer is being reused and already had that flag set from its *previous*
  render. This isn't just a test-authoring nitpick: it hid a real
  `.git/index.lock` collision, because two async Git processes ended up
  running against the same repository at once once an unrelated
  performance fix removed a blocking delay that had been accidentally
  masking the race. Wait on something that can only become true once the
  specific action finished — a buffer's `changedtick` increasing, a genuine
  buffer switch, or a semantic value changing — not a flag a stale render
  can already satisfy.

- **A valid buffer (`nvim_buf_is_valid` true) can still be unloaded**
  (`:bunload` without `!`, or any plugin freeing memory the same way), and
  `nvim_buf_line_count`/`nvim_buf_get_lines` report it as having 0 lines
  until something reloads it. `nvim_win_set_buf(window, buffer)` triggers
  that reload as a side effect. Reading line count/content to reconcile a
  saved cursor *before* switching the window to the buffer therefore
  measures the wrong (0-line) state; switch first, then reconcile against
  the now-loaded buffer.

- **`vim.b[buffer].some_table` returns a fresh copy on every index, not a
  live reference.** Mutating it in place (`local t = vim.b[buf].x; t.k =
  v`, or even the chained `vim.b[buf].x.k = v`) silently discards the
  change — confirmed empirically, it round-trips through the same
  serialize/deserialize boundary as any other `vim.b`/`vim.g`/`vim.w`
  access. To persist a change, build the new table value and assign it
  back with a direct `vim.b[buffer].x = new_table`.

- **A literal embedded NUL byte (`\0`) written directly into a Lua pattern
  string silently truncates the pattern**, even though the *subject* string
  being matched handles embedded NULs fine (e.g. `entry:sub(4)` on `-z`
  porcelain output). `("a\0b"):match("^(.-)\0(.*)$")` returns `("", nil)`
  instead of `("a", "b")` — confirmed empirically. Use the `%z` pattern
  class instead: `("a\0b"):match("^(.-)%z(.*)$")` correctly returns
  `("a", "b")`. This only affects the *pattern* argument; `\0` inside the
  string being searched, or inside a plain (non-pattern) `string.find`
  call, is unaffected.

- **A sparse Lua array stored in `vim.b`/`vim.g`/`vim.w` comes back with
  `vim.NIL` in its holes.** `vim.b.x = { [1] = "a", [3] = "c" }` reads back
  as `{ "a", vim.NIL, "c" }` (confirmed, Neovim 0.12.4). `vim.NIL` is
  truthy and `~= nil`, so `t[2] == nil` and `vim.deep_equal` against the
  original both fail. This bit the conflict `stages` table, which is sparse
  for a delete/modify conflict (`DU` has stages 1 and 3): a stale-state
  check compared it with a fresh `ls-files -u` parse and refused every
  `DU` row. Normalize `vim.NIL` to nil (or compare key by key) when a table
  read back from a buffer variable can have holes.

- **`actions.register` silently replaces an action with the same ID.** That
  is deliberate (setup may run twice), but it means a second module
  registering an ID that already exists wins without a warning, and every
  key bound to the first one dispatches to the second, typically as
  "action unavailable" because `applies_to` no longer matches. The
  resolver's region actions own `conflict.*`; file-level conflict actions
  live under `conflict-file.*`. Check `rg 'id = "<id>"'` and the tables
  in lua/currantgit/conflict.lua before choosing a new ID.

- **`git branch <name>` expands `@{-N}` inside the name, and
  `check-ref-format --branch` accepts it.** In Git 2.50.1, with `main` as
  the previously checked-out branch, `git branch -- '@{-1}x' main` created
  `mainx` (`@{-1}` is the previous branch), and
  `git check-ref-format --branch '@{-1}x'` exits 0 and prints the expanded
  name. A bare `@` is a legal branch name (`refs/heads/@`), but
  `git switch @` means HEAD. To create exactly the typed name, compare
  `check-ref-format --branch`'s output with the input
  (docs/decisions/0016).

- **`git switch --track <refname>` names the local branch wrongly for a
  remote whose name contains `/`.** With remote `a/b`,
  `git switch --track refs/remotes/a/b/feat` created `b/feat` (Git 2.50.1),
  though `git help switch` says the name comes from the refspec (`feat`).
  Derive the name and pass `-c <name>`.

- **A branch name starting with `-` can exist, and `git switch` reads it as
  an option even after `--`.** `git branch` refuses such names, but
  `update-ref` and fetches create them. `git switch -- --orphan=x` started
  an orphan branch and emptied the index and work tree; `git switch -- -`
  is `@{-1}`. `git branch -d -- <name>` is safe, `git switch` is not.

- **Which lines a diff pairs up is a choice, and merges built on it differ.**
  With repeated lines, myers, patience and histogram (`vim.diff`'s
  `algorithm`) can all give valid but different edit lists: base `{a,c,a}`,
  ours `{a,a}`, theirs `{a,a,c,a1}` gives a merge that keeps the `c` ours
  deleted under myers and drops it under patience (49 of 20,000 random
  triples differed). Anything that merges edits should not trust a single
  algorithm; suggested merges require all three to agree.

- **`conflict-marker-size` changes what a marker is, and `git merge-file`
  does not read it.** A file with the attribute set to 9 is written with
  `<<<<<<<<<`; a parser fixed at 7 sees no markers and counts the file as
  resolved. Read the attribute with `git check-attr` and pass
  `--marker-size` to `merge-file`.

- **`fnameescape()` does not make a newline safe in an Ex command.** Git
  allows a newline in a path; `vim.cmd("edit " .. vim.fn.fnameescape(p))`
  splits at it and runs the rest as a second command (E94). Open files
  with `nvim_cmd({ cmd = "edit", args = { p }, magic = { file = false } })`
  (`panes.edit`), which also stops `%` and `#` in a name from expanding.
  Buffer lines cannot hold a newline either (`nvim_buf_set_lines` errors),
  so a rendered path must be escaped for display and never parsed back.

- **`@{push}` fails where `git push` succeeds: a `simple` push in a
  triangular workflow.** With `push.default` unset (`simple`) and
  `remote.pushDefault` or `branch.<name>.pushRemote` naming another remote,
  `git push` pushes the branch to that remote, but `git rev-parse @{push}`
  dies with "cannot resolve 'simple' push to a single destination" (Git
  2.50.1): for `simple` it requires the push ref to equal the upstream.
  With `push.default=current` it names `refs/remotes/<pushremote>/<branch>`.
  A push ref that was never fetched fails as "ambiguous argument
  '@{push}'". Don't recompute the destination; show Git's refusal.
  Related, on the same version: with `push.default=upstream`, `@{push}` is
  `@{upstream}` even when `remote.pushDefault` names another remote; with
  no push remote it falls back to the upstream's remote; an upstream on
  `.` fails ("has no local tracking branch"); and `rev-parse --verify -q`
  on a missing tracking ref exits 1 silently. A tag or local branch named
  `fork/main` wins over `refs/remotes/fork/main` for the short name, so
  resolve `--symbolic-full-name` and use the full ID.

- **`rev-parse --symbolic-full-name @{u}` fails loudly, and prints the
  literal on stdout.** With no upstream it exits 128 and prints `@{u}` on
  stdout (Git 2.50.1), so check the exit code, not the output. Anything run
  on every status render must not fail routinely, or the activity log fills
  with red rows: `for-each-ref --format=%(HEAD)%00%(upstream)%00%(push)
  refs/heads` always exits 0, has no `*` row on a detached or unborn HEAD,
  and its `%(upstream)`/`%(push)` are empty exactly when `@{upstream}`/
  `@{push}` cannot resolve. They are not empty for a ref that was pruned or
  never fetched, so resolve with rev-parse after them.

- **The cursor can sit on a hidden line inside a closed fold.**
  `nvim_win_get_cursor()` and `line('.')` give the real line, not the
  fold's first line, after `zc` closes a fold around the cursor or a
  re-render moves lines under it (Neovim 0.12). An action that reads the
  item from the cursor line then targets a row the user cannot see. Resolve
  it with `foldclosed()` first (`cursor_row`). Also: a buffer variable
  cannot hold a string with a NUL, and a sparse list read back from `b:`
  has `vim.NIL` in its gaps, not `nil`.
  `zc`/`zo` change the row shown without moving the cursor and fire no
  CursorMoved (0.12.4): anything synced on CursorMoved goes stale.
  `follow_folds` re-checks the row shown on SafeState; status's `R` also
  re-checks when pressed (`status_R`). A fold closed inside a closed fold
  is invisible to `foldclosed()`; `closed_fold_keys` opens each closed fold
  one level to look, then closes it again. And a jump (CTRL-O, `G`, `'x`)
  opens the fold it lands in, by the default 'foldopen': a test that comes
  back with CTRL-O sees folds open for that reason, not a CurrantGit bug.
  Other windows on a buffer compute their folds at `nvim_buf_set_lines`
  time, from whatever `b:` fold levels exist then, and keep old closed
  flags; set_buffer assigns the new levels after the lines, so those
  windows hold stale folds until `zX` recomputes them. And a stale SafeState
  autocmd outlives `:bwipeout` (it is global): return true to delete it.

- **`bufwinid()` is the first window in the tab showing the buffer, not
  the current one.** With status in two splits, reading the cursor through
  `bufwinid()` acted on the other window's row: `s` staged a file the user
  was not on. Prefer the current window when it shows the buffer
  (`surface_window`). Folds are per window too: replacing a buffer's lines
  reopens folds in every window on it, so each is snapshotted.
  `nvim_win_call()` returns one value; wrap several in a table.
