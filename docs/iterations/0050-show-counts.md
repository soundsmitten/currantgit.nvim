# 0050: `ui.show_counts = false` hides every heading count

Found by the manual checklist (docs/MANUAL_TESTING.md, G-3): the option only
dropped the count from the "Changes" heading; every section heading kept
its `(N)`.

- Status: the change sections, Unpushed/Unpulled (`256+` included) and the
  rebase plan's `(n done, m to do)` follow the option. The count highlight
  is only added when there is a count.
- Review: with no count, a list cut at 256 commits gave no sign of it (the
  `+` was part of the count). It now ends in a `(more not shown)` row, no
  item, highlighted `CurrantGitCount`. Exactly 256 shows none. Test failed
  first.
- Branches: `branches.render(items, { show_counts = ... })`; `Local` and
  `Remote` follow it. The default (no options) still shows counts.
- Not heading counts, left as they are: a conflict row's `resolved/total`,
  the operation line's `(2/3)`, the activity header's `N commands`.
- Test first: tests/e2e/show_counts.lua; the three "off" scenarios failed
  before the fix, the default scenario passed before and after.
