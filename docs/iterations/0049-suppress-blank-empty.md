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
  The patch each hunk carries is built as before; the tests check it.
- `diff_syntax` treats an empty row the parser counted into a hunk as
  context.
- Test first: `tests/e2e/blank_context.lua`. With the setting on, the two
  fold scenarios, `s` on an empty row, and the colours failed before the
  fix. Staging (one hunk, the last hunk ending on a blank, Visual, then `u`
  from the staged diff) runs with the setting on and off and compares the
  index with the expected file. The 0048 edge test that pinned the cut
  body now expects one body fold. The gotchas.md entry is removed.
