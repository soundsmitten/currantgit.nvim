# Iteration: paths containing a newline

## Outcome

- Status no longer fails to render when any path contains a newline (Git
  allows any byte but NUL in a name). Rows show it as `\n`; the item keeps
  the real path, so `s`, `u`, `X` and friends act on the right file.
- `<CR>`, `D` (diff split), `b` (blame) and the conflict resolver open such
  files by their literal name (`panes.edit`), which also keeps `%` and `#`
  in a name from expanding.

## Seam

- `display_path` in status rendering; `panes.edit(cmd, path)` replaces
  `vim.cmd("edit " .. fnameescape(...))` at all four call sites.

## Evidence

- Found by the adversarial pass of iteration 0037 (status crashed with
  "'replacement string' item contains newlines").
- tests/e2e/unusual_paths.lua: written first; the first scenario failed on
  the unfixed status, the second was checked to fail with the old `:edit`.
- `scripts/test`: full suite OK.

## Drift check

- Not covered: the activity ledger and command surface show Git's own
  output, which quotes such paths itself; branch and log rows already
  replace control characters.
