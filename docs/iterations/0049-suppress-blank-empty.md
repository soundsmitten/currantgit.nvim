# 0049: hunks with empty context rows (diff.suppressBlankEmpty)

Slice: the gap iteration 0048's adversarial pass logged.

- Git fact (git-config(1), checked with git 2.50.1): with
  `diff.suppressBlankEmpty=true` a blank context line is printed as an
  empty line, not a single space. `git apply` takes such a line as context.
- The parser gave an empty line level 0 and no item, so a hunk's fold ended
  at its first blank context row, `s` on that row did nothing, and
  `diff_syntax` stopped colouring the hunk there.
- `diff.parse` now counts a hunk's rows from its `@@ -a,b +c,d @@` header
  (`-` takes one old row, `+` one new, anything but `\` one of each); while
  rows remain, every line, empty or not, is level 2 and the hunk's. After
  the count, the old rule applies (`\ No newline` and the trailing blank).
  Each hunk's patch is now exactly those counted rows (plus a `\ No
  newline` right after them), so the patch and the counted body agree.
- `diff_syntax` treats an empty row the parser counted into a hunk as
  context.
- Test first: `tests/e2e/blank_context.lua`. With the setting on, the two
  fold scenarios, `s` on an empty row, and the colours failed before the
  fix. Staging (one hunk, the last hunk ending on a blank, Visual, then `u`
  from the staged diff) runs with the setting on and off and compares the
  index with the expected file. The 0048 edge test that pinned the cut
  body now expects one body fold. The gotchas.md entry is removed.

Adversarial pass:

- Bug: Visual `s`/`u` joins hunks with `combined_hunk_patch`, which trimmed
  every trailing empty line off each hunk's patch. With the setting on, a
  hunk ending on a blank context row lost that row and `git apply` failed
  the whole patch ("corrupt patch"); nothing was staged. Already the case
  before this slice. Fix: the patch is the counted rows, and only the empty
  string its final newline leaves is dropped.
- Bug (older than this slice): during a merge, `:Git diff` shows combined
  diffs. `diff --cc` was not a file header, so it and its `index`/`---`/
  `+++` rows folded into the previous hunk, and an `@@@` hunk had no
  `old_start`: Visual `s` over two of them crashed sorting nil. Fix:
  `diff --cc`/`diff --combined` start a file; `@@@` hunks are not counted
  and are historical, so `s`/`u` skip them with a warning.
- Checked and fine: per-hunk and all-hunks staging matched the setting-off
  result in a randomized probe (blank-heavy files, `\ No newline` on either
  side, -U0 to -U3); `@@ -1 +1 @@`, new and deleted files, binary, rename,
  mode change, `git show` commit diffs, `--stat -p`, `--summary -p`.
- Limits left: `git diff -U0` (or `diff.context=0`) loses a newline-at-EOF
  change on the new side, so staging all of its hunks does not reproduce
  the worktree; the patch is Git's own output. `--word-diff` output is not
  unified diff; its folds are approximate (historical, no staging).
- Tests first: `tests/e2e/blank_context_edges.lua`; the Visual scenarios
  with the setting on and both combined-diff scenarios failed before the
  fix.
