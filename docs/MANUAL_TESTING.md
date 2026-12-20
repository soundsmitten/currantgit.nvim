# Manual testing checklist

A pass over every user-facing CurrantGit feature, by hand, in the practice
repositories. Work top to bottom: later sections assume the state earlier ones
leave, and each section says when to reset. Tick a box when the result matches.
If something doesn't match, note the section and item ID (for example
`S-12`) with what you saw.

Built from `doc/currantgit.txt` (`:help currantgit`), the action registry in
`lua/currantgit/init.lua`, and `~/currantgit-playground/reset.sh`. Screens
quoted below were captured from a scratch copy of the playground; commit IDs
are stable because `reset.sh` pins every author and date, but times and
dates in the activity view will differ.

The [Field Guide](https://claude.ai/artifact/HN4dVQjMvmemtpaFYvDi8Y) is the
guided tour; this file is the exhaustive pass.

## 0. Setup

- [ ] **0-1** Neovim loads CurrantGit from this checkout
  (`~/Repos/currantgit.nvim`, see `lua/nlash/plugins/fugitive.lua` in your
  config). Pull `main` and restart Neovim if it was open.
- [ ] **0-2** Build the practice repositories:

  ```bash
  bash ~/currantgit-playground/reset.sh
  ```

  Expect `Practice repos ready:` naming `shop` and `kitchen`. Run it again any
  time a section says **Reset**. It wipes `shop`, `shop-origin.git`,
  `shop-coupons`, `shop-try` and `kitchen`, and nothing else.
- [ ] **0-3** Start in shop:

  ```bash
  cd ~/currantgit-playground/shop; nvim
  ```

Reminder of what `shop` holds after a reset:

| Path | State |
| --- | --- |
| `README.md` | staged change |
| `config.lua` | staged change (`EUR`) and an unstaged one on top (`75`): two rows |
| `cart.lua` | two unstaged hunks (top comment, `/ 100` near the bottom) |
| `legacy.lua` | deleted, unstaged |
| `todo.txt` | untracked |
| branches | `main` (1 ahead of `origin/main`), `coupons` (3 commits), `old-experiment` (merged), remote `origin/gift-cards` |

## 1. Commands

- [ ] **C-1** `:Git` opens status in the current window:

  ```text
  shop
  Branch: main...origin/main [ahead 1]

  Changes (5)
  Staged changes (2)
  M README.md
  M config.lua
  Unstaged changes (3)
  M cart.lua
  M config.lua
  D legacy.lua
  Untracked files (1)
  ? todo.txt

  Unpushed to origin/main (1)
  1d6384c Document how to run tests

  Available actions
  ...
  ```

- [ ] **C-2** `:Git status` opens (or refreshes) the same surface.
- [ ] **C-3** Window modifiers: `:vertical Git` opens status in a vertical
  split; `:tab Git` in a new tab; `:topleft Git` in a split at the top. A plain
  `:Git` replaces the current window. `gq` in a split or tab closes it.
- [ ] **C-4** `:Git log` opens the log (section 9). `:Git branch` opens the
  branch list (section 13). `:Git worktree` opens the worktree list
  (section 14). `:GitActivity` opens the activity view (section 11).
- [ ] **C-5** `:Git branch -a` and `:Git worktree list` (any argument) run Git
  unchanged and show its plain output in a command buffer, not the special
  surfaces.
- [ ] **C-6** `:Git {args}` runs anything: `:Git log --oneline -2` shows two
  plain `git log --oneline` lines in a command buffer.
- [ ] **C-7** A failing command: `:Git checkout no-such-branch` shows
  `error: pathspec 'no-such-branch' did not match any file(s) known to git`
  and changes nothing.
- [ ] **C-8** `:Git blame cart.lua` (from any buffer in the repo) opens the
  blame column for that file (section 10).
- [ ] **C-9** `:help currantgit` opens the help; `:help currantgit-status`,
  `:help currantgit-fold-state`, `:help currantgit-log-rebase` jump to their
  sections.

## 2. Status: the surface itself

From `:Git` in shop.

- [ ] **S-1** It's a normal read-only buffer: `j`/`k`, `/cart` search, `yy`
  yank, `V` select all work. Typing `i` then text is refused
  (`'modifiable' is off`).
- [ ] **S-2** On the `Branch:` line the "Available actions" list shows only
  the global keys: `r`, `cc`, `ca`, `ce`, `cw`, `cvc`, `cva`, `g?`.
- [ ] **S-3** Move to `? todo.txt`: the list adds `s`, `-`, `<CR>`, `d`, `b`
  and has no `=`, `X` or `D`.
- [ ] **S-4** Move to unstaged `M cart.lua`: `s`, `-`, `=`, `X`, `<CR>`, `d`,
  `b`, `D`.
- [ ] **S-5** Move to staged `M README.md`: `u` instead of `s`, and no `X`.
- [ ] **S-6** Move into the "Available actions" list itself: it stays as it
  is (it isn't rewritten while the cursor is inside it). You can `/` search
  and yank it.
- [ ] **S-7** `g?` opens `:help currantgit-status`. `:q` comes back.
- [ ] **S-8** `r` refreshes; the cursor stays on its row.
- [ ] **S-9** Auto refresh on write: `<CR>` on `todo.txt`, add a line, `:w`,
  `CTRL-O` back. Status shows the new state without `r` (todo.txt still
  untracked, but e.g. `:Git add todo.txt` from the file then `CTRL-O` moves
  it to Staged as `A todo.txt`). Undo with `-` on it.
- [ ] **S-10** Auto refresh on shell command: `:!touch newfile.txt`. Status
  shows `? newfile.txt` under Untracked, count `(2)`. `:!rm newfile.txt`
  removes it again.
- [ ] **S-11** Auto refresh on focus: in another terminal,
  `cd ~/currantgit-playground/shop && git add todo.txt`; switch back to
  Neovim. Status shows `todo.txt` staged. `-` on it to unstage.
- [ ] **S-12** `gq` leaves status and returns to the buffer it replaced.
- [ ] **S-13** Clean repository: in a scratch repo (`mkdir /tmp/cg-clean &&
  cd /tmp/cg-clean && git init -q && git commit -q --allow-empty -m init`)
  `:Git` shows no `Changes` heading at all.

## 3. Status: files

**Reset** first (`bash ~/currantgit-playground/reset.sh`, then `:Git` and
`r`).

- [ ] **F-1** `<CR>` on unstaged `cart.lua` opens the real file. `CTRL-O`
  returns to status, cursor on `cart.lua`.
- [ ] **F-2** `<CR>` on `D legacy.lua` opens `currantgit://deleted/legacy.lua`,
  read-only, with its last committed text (`-- Old pricing code ...`). No
  empty `legacy.lua` appears on disk. `gq` or `CTRL-O` returns.
- [ ] **F-3** `s` on unstaged `cart.lua`: it moves to Staged, counts update.
  `u` on the staged row moves it back.
- [ ] **F-4** `-` on `todo.txt`: staged as `A todo.txt`. `-` again: back to
  Untracked.
- [ ] **F-5** `config.lua` has two rows. `-` on the staged row unstages it
  (one unstaged row left, both changes in it). `-` again stages all of it.
  **Reset** afterwards.
- [ ] **F-6** `X` on unstaged `cart.lua`: a prompt, `1` Discard / `2` Cancel.
  `2` changes nothing. `X` then `1`: cart.lua's changes are gone and its row
  disappears.
- [ ] **F-7** `X` on `D legacy.lua`, `1`: the file is back on disk, the row
  is gone.
- [ ] **F-8** `X` is not offered on staged rows or `todo.txt` (not in the
  list; pressing it does nothing).
- [ ] **F-9** `d` on unstaged `config.lua` opens its worktree-vs-index diff
  (`75`). `CTRL-O`, then `d` on the staged `config.lua` row shows the
  index-vs-HEAD diff (`EUR`).
- [ ] **F-10** `b` on `config.lua` opens blame (section 10).

**Reset**, then Visual mode:

- [ ] **F-11** `V` over the two staged rows (`README.md`, `config.lua`), `u`:
  both move to Unstaged in one go. `:GitActivity` shows one
  `restore --staged -- :(literal)README.md :(literal)config.lua`.
- [ ] **F-12** `V` over all three Unstaged rows, `s`: all staged.
- [ ] **F-13** `V` over a staged and an untracked row, `-`: the staged one
  unstages and the untracked one stages.
- [ ] **F-14** `V` over two unstaged rows, `X`: one prompt listing both
  files; `2` cancels.
- [ ] **F-15** Rows an action doesn't fit are skipped and named: `V` over
  the two staged rows (`README.md`, `config.lua`), `s`. `config.lua` is
  staged (its unstaged part), and the warning says
  `CurrantGit: skipped README.md (item.stage unavailable)`. **Reset**.
- [ ] **F-16** A selection mixing a file row and a hunk line (after `=`, see
  section 4) is refused with a message, nothing changes.

## 4. Status: inline diffs and hunks

**Reset**.

- [ ] **I-1** `=` on unstaged `cart.lua`: its diff opens under the row, with
  `diff --git`, two `@@` hunks, Lua syntax colours and green/red line
  backgrounds. `=` on the row again hides it.
- [ ] **I-2** `=` on a heading (`Unstaged changes (3)`) folds that section;
  `=` again opens it.
- [ ] **I-3** `=` on `? todo.txt`: nothing (not offered).
- [ ] **I-4** `=` on cart.lua, cursor on the `/ 100` line, `s`: only that
  hunk is staged. cart.lua now shows under Staged *and* Unstaged.
  `:Git diff --cached cart.lua` shows only `/ 100`.
- [ ] **I-5** `=` on the new staged `cart.lua` row, `u` on its hunk: back to
  one unstaged row.
- [ ] **I-6** `=` on staged and unstaged `config.lua`: the staged one shows
  `USD`→`EUR`, the unstaged one `50`→`75`. Each row toggles on its own.
- [ ] **I-7** Expanded diffs survive `r` and staging another file. A diff
  whose change went away (stage all of cart.lua with `s` on its row) is
  dropped.
- [ ] **I-8** Visual hunks: `=` on cart.lua, `V` from the first `@@` to the
  end of the second hunk, `s`: both hunks staged as one patch.
- [ ] **I-9** The inline diff is plain text: `/price` finds it, `yy` yanks
  it.

## 5. Status: folds (#43, #48, #49)

**Reset**. These are about folds surviving re-renders.

- [ ] **Z-1** `zc` on `Untracked files (1)`, then `s` on unstaged `cart.lua`,
  then `u` on its staged row: Untracked stays folded through both refreshes.
  Other sections stay open.
- [ ] **Z-2** `zc` on `Staged changes (2)`, `<CR>` on unstaged `cart.lua`,
  edit and `:w`, `:Git`: Staged is still folded.
- [ ] **Z-3** Folds inside folds: `=` on unstaged `cart.lua`, `zc` on that
  row (diff folds), `zc` on `Unstaged changes`. `r`, then `zo` on the
  heading: `cart.lua` is still folded, its diff hidden under it.
- [ ] **Z-4** A hunk fold: `=` on cart.lua, `zc` on the second `@@` row. `r`:
  still closed; the first hunk stays open.
- [ ] **Z-5** A hunk *body* fold (#49): `=` on cart.lua, cursor on the
  `/ 100` line, `zc`. The body folds and the `@@ -17,7 +17,7 @@ end` row
  stays shown above it. `r`: still folded the same way.
- [ ] **Z-6** Both: after Z-5, `zc` on that `@@` row too. `r`, then `zo` on
  the `@@` row: the body is still folded under it.
- [ ] **Z-7** A run of file rows: `zc` on `M cart.lua` (no inline diff open)
  folds the rows under `Unstaged changes`. `r`: still folded.
- [ ] **Z-8** Keys on a closed fold act on the line you see: with
  `Unstaged changes` folded, press `s` on the fold. Nothing is staged (a
  heading has no `s`).
- [ ] **Z-9** The action list follows folds (#48): on unstaged `cart.lua`
  (diff closed) read the list, `zc`. The list shrinks to the global keys
  without the cursor moving. `zo` brings both back.
- [ ] **Z-10** `CTRL-O` opens the fold it lands in: that's Vim's
  `'foldopen'`, not a refresh. Expected, not a bug.
- [ ] **Z-11** Two windows: `:split`, close a section in one window, `s` a
  file in the other. Each window keeps its own folds.

## 6. Status: unpushed and unpulled commits (#44 to #47)

**Reset**. Make `origin` one commit ahead so Unpulled appears:

```bash
cd ~/currantgit-playground && git clone -q -b main shop-origin.git tmp-clone && cd tmp-clone && printf '\nShipping is free over 50.\n' >> README.md && git commit -qam "Note free shipping" && git push -q origin main && cd .. && rm -rf tmp-clone && git -C shop fetch -q
```

- [ ] **U-1** `:Git` (or `r`) shows:

  ```text
  Branch: main...origin/main [ahead 1, behind 1]
  ...
  Unpushed to origin/main (1)
  1d6384c Document how to run tests

  Unpulled from origin/main (1)
  ....... Note free shipping
  ```

  (The unpulled ID differs: the commit has your name and today's date.)
- [ ] **U-2** On the `1d6384c` row the list offers `Ri Rf Rw Rm Rd Ru Rp`,
  `<CR>` (open commit) and `=` (show the commit's diff).
- [ ] **U-3** `<CR>` on it opens the commit (stat and patch). `CTRL-O` back.
- [ ] **U-4** `=` on it: the README hunk `+Run the tests with \`busted\`.`
  opens under the row. `s`, `u`, `-` and `X` on those lines do nothing (it's
  history). `=` on the row hides it. An expanded commit stays expanded after
  `r`.
- [ ] **U-5** `gp`: cursor jumps to the first Unpushed commit, opening its
  fold if closed. `gP`: to the first Unpulled commit.
- [ ] **U-6** `2gp` with only one unpushed commit: lands on that one, no
  error.
- [ ] **U-7** `zc` on `Unpushed to origin/main (1)`: a fold like any section.
- [ ] **U-8** Mappings live only on commit rows: on `M cart.lua` the list has
  no `R...` keys.
- [ ] **U-9** On a commit row, `R` alone (wait past `timeoutlen`) does
  nothing: no Replace mode, no E21.
- [ ] **U-10** `Rd` on the *Unpulled* commit: refused with
  `CurrantGit: not rebasing: <id> is not in the current branch`.
- [ ] **U-11** `Ri` on `1d6384c` with the dirty tree: Git's own refusal is
  shown (`error: cannot rebase: You have unstaged changes.` ...). Nothing
  changes, no todo opens.
- [ ] **U-12** Rebase from status: `:Git stash -u`, `gp`, `Ri`. The todo
  opens in a split listing just `pick ... Document how to run tests`. Delete
  every line, `:wq`: the rebase is cancelled (empty todo). `:Git stash pop`.
- [ ] **U-13** Visual `R` (#48): `V` then `R` on any status row shows
  `CurrantGit: R acts on one row: Ri Rf Ru Rp Rw Rm Rd on a commit, R on a
  conflict`, no error, back in Normal mode. Select mode (#49): `gh` then `R`,
  same message.

## 7. Diff view

**Reset**. `:Git`, `d` on unstaged `cart.lua`.

- [ ] **D-1** A read-only `diff` buffer: header lines dimmed, `@@` rows
  coloured, Lua token colours on the code, line backgrounds.
- [ ] **D-2** `zc` on an `@@` row folds the hunk; `zo` opens it.
- [ ] **D-3** `s` on a line of the first hunk (`Price is in cents`): only
  that hunk is staged and the view refreshes with one hunk left.
- [ ] **D-4** `:Git diff --cached`, `u` on the hunk: it's unstaged, view
  refreshes empty for cart.lua.
- [ ] **D-5** Visual across files: `:Git diff`, `V` from the first hunk to
  the last (across `cart.lua` and `config.lua`), `s`: all staged as one patch.
  **Reset**.
- [ ] **D-6** A closed hunk stays closed after staging another one: `d` on
  cart.lua, `zc` on the second `@@`, `s` on the first hunk. The remaining hunk
  is still folded.
- [ ] **D-7** A hunk body fold (#49): **Reset**, `d` on cart.lua, cursor on
  `/ 100`, `zc`. The body folds and `@@ -17,7 +17,7 @@ end` stays shown. Move
  to `Price is in cents`, `s`. The first hunk goes and the second hunk's body
  is still folded under its `@@` row.
- [ ] **D-8** Visual and Select `R` (#49): `V` `R`, then `gh` `R`: the
  one-line R message each time, no E21, back in Normal mode.
- [ ] **D-9** `CTRL-O` returns to status with the cursor where it was.
- [ ] **D-10** Empty context rows (#50): **Reset**, then in shop
  `:Git config diff.suppressBlankEmpty true`. `:Git`, `d` on cart.lua. The
  blank row under `local M = {}` is truly empty. `zc` on
  `@@ -1,6 +1,6 @@`: the whole hunk folds down to `return cart`, the next
  `@@` row stays shown. `zo`, `s` on the empty row: the comment change is
  staged and `/ 100` is not (`:Git diff --cached`). `V` over the remaining
  hunk, `s`: staged, no "corrupt patch" error. Colours continue past the
  empty row. **Reset** to drop the setting.

## 8. Side-by-side diff (`D`)

**Reset**.

- [ ] **P-1** `D` on staged `config.lua`: a new tab, left `HEAD 1d6384c`,
  right `index`, both read-only, native diff mode (`USD` vs `EUR`). Hatched
  filler, warm/cool tints. `]c`/`[c` move between changes. `gq` closes the
  tab.
- [ ] **P-2** `D` on unstaged `config.lua`: left `index` (read-only), right
  `worktree`, the real file. Cursor on the right, on the `75` line, `do`:
  the line goes back to `50`. `:w`, `gq`: the unstaged `config.lua` row is
  gone.
- [ ] **P-3** `D` on `D legacy.lua`: right pane empty, winbar `(deleted)`.
- [ ] **P-4** `D` is not offered on `todo.txt` or a conflict row.
- [ ] **P-5** After `gq`, the worktree buffer (`config.lua`) no longer maps
  `gq`.

## 9. Log and commit view

`:Git log` in shop (**Reset** first if U-12 left state):

```text
Log
1d6384c3  2026-09-20  Linus Torvalds  Document how to run tests
3672b195  2026-09-10  Grace Hopper  Update tax rate and add legacy pricing
7c5d5b10  2026-09-01  Ada Lovelace  Add cart, config and README
```

- [ ] **L-1** The list on a commit row offers `r`, `Ri Rf Rw Rm Rd Ru Rp`,
  `<CR>` and `g?`.
- [ ] **L-2** `<CR>` on Grace's commit opens the commit view: stat and patch,
  with Lua colours. `gq` leaves it.
- [ ] **L-3** `CTRL-O` from the commit view returns to the log with the
  cursor on Grace's row. `CTRL-SHIFT-I` goes forward to the commit again.
- [ ] **L-4** `r` refreshes and keeps the cursor on the same commit.
- [ ] **L-5** `g?` opens `:help currantgit-log`.
- [ ] **L-6** Filters: `:Git log --author=Grace` (1 row), `:Git log -n 2`
  (2 rows), `:Git log -- cart.lua` (1 row, Ada's), `:Git log HEAD~2..HEAD`
  (2 rows), `:Git log --all` (adds `coupons` and `gift-cards` commits),
  `:Git log --reverse` (oldest first).
- [ ] **L-7** An empty selection: `:Git log --author=Nobody` shows
  `no commits`.
- [ ] **L-8** Output options fall back to plain Git: `:Git log --oneline`
  shows Git's own `1d6384c Document how to run tests` lines (no `Log`
  heading).
- [ ] **L-9** `R` alone on a log row waits and does nothing (no Replace
  mode). `V` `R` and `gh` `R`: the R message.

### Rebase keys from the log

Git refuses to rebase a dirty tree, so do these in the clean `shop-coupons`
worktree. **Reset**, then `:Git branch`, `cw` on `coupons`, `<CR>` to accept
`../shop-coupons`. Then `:Git worktree`, `<CR>` on `shop-coupons`, and
`:Git log` there:

```text
2e1e26d.  Explain coupon values
.......   Add a summer coupon
74bbe31.  Add a welcome coupon
...       (main's history below)
```

- [ ] **L-10** `Rw` on "Add a summer coupon": its message opens in a split.
  Change it, `:wq`. `r`: the new subject, still under "Explain coupon values".
- [ ] **L-11** `Rm` on "Add a welcome coupon": Git stops there. `:Git`
  shows `Rebasing coupons onto ...` and a Rebase plan with `here` on that
  step. `rr` finishes it (section 15 covers the plan in detail).
- [ ] **L-12** `Rd` on "Explain coupon values": a prompt. `2` cancels. `Rd`,
  `1`: it's gone; `:Git reflog` still lists it.
- [ ] **L-13** `Ri` on the oldest coupon commit: the todo opens with the
  coupon commits as `pick` lines. Delete every line, `:wq`: nothing changes.
- [ ] **L-14** `Rf`: make a fixup first. In shop-coupons:
  `:!echo note > notes.txt`, `:Git add notes.txt`,
  `:Git commit -m "fixup! Add a welcome coupon"`. Then `:Git log`, `Rf` on
  "Add a welcome coupon": no todo opens, the fixup commit is gone from the
  log, and `:Git show --stat HEAD~2` (the welcome coupon) now includes
  `notes.txt`.
- [ ] **L-15** `Rp` and `Ru` on `coupons` (no upstream): refused with Git's
  own reason.
- [ ] **L-16** `Rp` in shop: `:Git stash -u`, `:Git log`, `Rp`: the todo
  lists only "Document how to run tests". Empty it, `:wq`. `:Git stash pop`.
- [ ] **L-17** Refusals: open `coupons.lua` in shop-coupons, change a line
  without saving, `:Git log`, `Rw` on any row: refused, naming the unsaved
  file. `:e!` to drop the edit.
- [ ] **L-18** `Rw` on a `main`-only commit while in `coupons`
  (`:Git log --all`): refused as not in the current branch.

## 10. Blame

**Reset**, `:Git`.

- [ ] **B-1** `b` on `config.lua`: a blame column opens to the left. Rows:
  Ada's commit for most lines, Grace's for the `tax_rate` line, `Not
  Committed Yet` for the edited lines. Each same-commit run shows ID, author
  and date on its first row and a coloured `│` below.
- [ ] **B-2** Scrolling or moving in either window keeps them aligned. The
  source window has `nowrap` and folds off while bound.
- [ ] **B-3** `<CR>` on Grace's row shows her commit in the blame window
  (widened). `CTRL-O` returns to blame and it's aligned again.
- [ ] **B-4** `b` again (or `:Git blame` from the blame window) replaces the
  column, not a second one.
- [ ] **B-5** `gq` closes blame; the source window gets its own `wrap` and
  folds back.

## 11. Activity

- [ ] **A-1** `:GitActivity` lists commands newest first, each row
  `✓ HH:MM:SS  NNms  <argv>`, under a repository path heading. Output is
  folded under each row.
- [ ] **A-2** `<CR>` or `=` on a row shows its output; again hides it. `zo`
  and `zc` work too.
- [ ] **A-3** `:Git checkout no-such-branch`, then `:GitActivity`: the top
  row is `✗ ... checkout no-such-branch  exit 1` with the `error: pathspec`
  line already shown.
- [ ] **A-4** `r` refreshes, `g?` opens `:help currantgit-activity`, `gq`
  leaves.
- [ ] **A-5** `V` `R` and `gh` `R`: the R message, no E21 (#49).

## 12. Committing

**Reset**, `:Git`.

- [ ] **K-1** `cc`: Git's message opens in a split. Type a subject on line 1,
  `:wq`. A message like `[main abc1234] Subject` shows and status refreshes:
  Staged is empty, Unpushed lists 2 commits.
- [ ] **K-2** Stage something, `cc`, `:q!`: the commit is aborted (Git's
  empty-message rule). Nothing is committed.
- [ ] **K-3** `ca`: the last message opens prefilled. Change it, `:wq`. The
  subject in Unpushed changes.
- [ ] **K-4** `ce`: amends at once, no editor, message kept.
- [ ] **K-5** `cw`: stage a file first, then `cw`, change the message,
  `:wq`. The message changed and the staged file is still staged.
- [ ] **K-6** `cvc` and `cva`: the message buffer shows the diff below the
  message.
- [ ] **K-7** With nothing staged, `cc`: Git's "nothing to commit" refusal is
  shown as an error, no editor opens.
- [ ] **K-8** Other editor commands: `:Git tag -a v1` opens the tag message;
  `:wq` with a line creates the tag (`:Git tag` lists `v1`).
  `:Git rebase -i HEAD~2` (after `:Git stash -u`) opens the todo as a
  `gitrebase` buffer; emptying it and `:wq` cancels. `:Git stash pop`.

## 13. Branches

**Reset**, `:Git branch`:

```text
Branches

Local (3)
  coupons            2e1e26d  Explain coupon values
* main               1d6384c  [origin/main: ahead 1]  Document how to run tests
  old-experiment     3672b19  Update tax rate and add legacy pricing

Remote (2)
  origin/gift-cards  456a694  Start gift cards
  origin/main        3672b19  Update tax rate and add legacy pricing
```

- [ ] **R-1** On `* main` the list offers `<CR>`, `cb`, `r`, `g?` (no `coo`,
  `X` or `cw` on the current branch).
- [ ] **R-2** `<CR>` on `coupons` opens its log (3 coupon commits on top).
  `CTRL-O` back.
- [ ] **R-3** `coo` on `origin/gift-cards`: you're on a new local
  `gift-cards` tracking it (`*` moves there). `coo` on `main` to go back.
- [ ] **R-4** `coo` refuses while a file has unsaved edits: open `cart.lua`,
  change a line without saving, `:Git branch`, `coo` on `coupons`: refused,
  naming the file. `:e!`. (With the dirty tree Git may also refuse the switch
  itself; that message is shown and nothing changes.)
- [ ] **R-5** `X` on `old-experiment`, `1`: deleted at once (merged); the
  message echoes `Deleted branch old-experiment (was 3672b19)`.
- [ ] **R-6** `X` on `coupons`, `1`, then at the "not fully merged" prompt
  `2`: kept. (`1` there would force it.)
- [ ] **R-7** `cb` on `coupons`, type `coupons-v2`: a new branch at
  `2e1e26d`, you stay on `main`. `cb` with `bad name`: refused.
- [ ] **R-8** `cw` on `coupons`: prompt suggests `../shop-coupons`; `<CR>`
  creates the worktree, `coupons` now shows `+`, and `coo`, `X`, `cw` are no
  longer offered on it.
- [ ] **R-9** `=` on `Local (3)` folds it; `r` keeps it folded and the
  cursor on its branch.
- [ ] **R-10** `g?` opens `:help currantgit-branches`.
- [ ] **R-11** `V` `R` and `gh` `R`: the R message (#49).
- [ ] **R-12** `:Git branch -m coupons-v2 coupons-2` (any argument): plain
  Git, then `:Git branch` shows the rename.

## 14. Worktrees

After R-8 (a `shop-coupons` worktree exists), `:Git worktree`:

- [ ] **W-1** Rows: `* ~/currantgit-playground/shop  1d6384c  [main]  main
  worktree` and `~/currantgit-playground/shop-coupons  2e1e26d  [coupons]`.
- [ ] **W-2** `<CR>` on `shop-coupons`: its status says `Branch: coupons`.
  `CTRL-O` back.
- [ ] **W-3** `cn`, type `../shop-try`: a new worktree on a new branch
  `shop-try`.
- [ ] **W-4** `X` on `shop-try`, `1`: the folder is gone; `:Git branch` still
  lists `shop-try`.
- [ ] **W-5** `X` is not offered on the main worktree or the one you're in.
- [ ] **W-6** Dirty worktree: in shop-coupons create a file
  (`:!touch ../shop-coupons/x.txt`), then `X` on it, `1`: Git refuses
  (untracked files), nothing is removed. `:!rm ../shop-coupons/x.txt`.
- [ ] **W-7** `r` refreshes and keeps the cursor on its worktree; `g?` opens
  `:help currantgit-worktrees`.
- [ ] **W-8** `V` `R` and `gh` `R`: the R message (#49).

## 15. A rebase in progress (plan, `rr`, `rs`, `ra`, `re`)

**Reset**, then `:Git branch`, `cw` on `coupons`, accept. `:Git worktree`,
`<CR>` on `shop-coupons`. Then `:Git rebase -i main`.

- [ ] **O-1** The todo opens in a split with three `pick` lines. Change the
  second to `edit` (`cw`, or `CTRL-A` to cycle), `:wq`. Git stops after
  "Add a summer coupon".
- [ ] **O-2** `:Git`: under `Branch: detached` is
  `Rebasing coupons onto main (2/3)`, and below it

  ```text
  Rebase plan (2 done, 1 to do)
    done  pick 74bbe31 Add a welcome coupon
    here  edit ....... Add a summer coupon
          pick ....... Explain coupon values
  ```

- [ ] **O-3** The list now offers `rr`, `rs`, `ra`, `re`.
- [ ] **O-4** `<CR>` on the `here` step opens its commit. `CTRL-O` back.
- [ ] **O-5** `re`: the remaining todo opens in a split. Add a line
  `exec true` above the last pick, `:wq`, `r`: the plan shows the `exec`
  step.
- [ ] **O-6** `rr`: continues; the rebase finishes and the operation line
  goes away.
- [ ] **O-7** Start again (`:Git rebase -i main`, `edit` the second), then
  `rs`: skips the stopped commit.
- [ ] **O-8** Start again, then `ra`: a prompt. `2` cancels, `ra` `1`
  aborts: `Branch: coupons`, everything as before.
- [ ] **O-9** Outside a rebase `rr`, `rs`, `ra`, `re` are not mapped: the
  list doesn't offer them, and `r` refreshes at once (no wait for a second
  key).

## 16. Conflicts (kitchen)

**Reset**, then `cd ~/currantgit-playground/kitchen; nvim -c Git`:

```text
kitchen
Branch: main
Merging spicy

Changes (4)
Conflicts (4)
UU hours.txt  0/1, 1 suggested
UU menu.md  0/1
UD old_menu.txt  deleted by them
UU recipe.lua  0/2
```

- [ ] **X-1** The list offers `rr` and `ra` (no `rs` for a merge) and `]x`,
  `[x`.
- [ ] **X-2** `gg` then `]x` four times walks the four conflict rows; it
  stops at the last. `[x` walks back and stops at the first.
- [ ] **X-3** On `recipe.lua` the list offers `2X`, `3X`, `R`, `s`, `-`, `d`,
  `b`, `<CR>` (resolver). No `u`.
- [ ] **X-4** `X` on `recipe.lua`: `CurrantGit: use 2X to take ours or 3X to
  take theirs for recipe.lua`, nothing changes.
- [ ] **X-5** `s` on `recipe.lua`: `recipe.lua still has conflict markers
  (line 3); resolve them, or :Git add to stage it anyway`.
- [ ] **X-6** `d` on a conflict row shows its diff; `b` its blame.
- [ ] **X-7** `:Git diff` during the merge shows `diff --cc` and `@@@` hunks.
  They fold, but `s` on one says `action unavailable: hunk.stage` (#50).
- [ ] **X-8** `3X` on `menu.md`, `1`: the file is spicy's (`- Garlic bread`)
  but still `UU` until `s`. `R` on it, `1`: the conflict is back (`0/1`).
- [ ] **X-9** `2X` on `old_menu.txt` keeps main's file; `3X` (deleted by
  them) deletes it from the worktree; `s` then stages the deletion. **Reset**
  kitchen afterwards (`reset.sh` rebuilds both repos).

### The resolver

`<CR>` on `recipe.lua`.

- [ ] **X-10** A new tab with three panes: `ours · main ...` (left, read-only),
  the real `recipe.lua` (middle, winbar `recipe.lua — 0 of 2 resolved`),
  `theirs · spicy ...` (right, read-only). Ours lines tinted cool, theirs
  warm, markers dimmed with labels.
- [ ] **X-11** In the middle pane `gg`, `]x`: cursor on the first region.
  `]x` again: the second. `[x`: back.
- [ ] **X-12** `co` on region 1: replaced by `recipe.name = "Creamy tomato
  soup"`, labelled `✓ ours`, winbar `1 of 2`. `u`: markers back. `co` again.
- [ ] **X-13** `]x`, `ct`: spices from spicy, `✓ theirs`, `2 of 2`. `u`, then
  try `cb` (both, ours first), `u`, `cB` (theirs first), `u`, `c0` (base:
  `{ "salt", "pepper" }`), `u`, `ct`.
- [ ] **X-14** Outside a region, `cb` is Vim's change-back-a-word.
- [ ] **X-15** `cm` in a recipe region: `CurrantGit: no suggested merge for
  this region: both sides change the same lines`.
- [ ] **X-16** `gb` shows the merge base under the result; `gb` hides it.
- [ ] **X-17** `gl` switches to the result pane alone; keys and counts still
  work; `gl` back to three panes.
- [ ] **X-18** `:w`, `gq`: back in status, `recipe.lua  2/2` without `r`.
- [ ] **X-19** `<CR>` on `hours.txt`, `gg` `]x`: under the region a preview
  `cm takes the suggested merge:` with `Tue: 11-9 (soup night)` and
  `Wed: 11-11 (late kitchen)`. `cm`: both lines, no markers, `1 of 1`. `u`
  takes it back; `cm` again, `:w`, `gq`.
- [ ] **X-20** `<CR>` on `menu.md`, `gl` (single pane), `gg` `]x` `c0`:
  `- Bread`. `:w`, `gq`.
- [ ] **X-21** `s` on `hours.txt`, `recipe.lua`, `menu.md`, `old_menu.txt`:
  the Conflicts section disappears; all four under Staged.
- [ ] **X-22** `rr`: the merge message opens (`Merge branch 'spicy'`), `:wq`.
  The `Merging spicy` line goes away; `:Git log` shows the merge.
- [ ] **X-23** **Reset**, then `ra`: `2` cancels, `ra` `1` aborts. Everything
  is back to before the merge.

## 17. Navigation

- [ ] **N-1** Status, `:Git log`, `<CR>` on a commit, then `CTRL-O` twice
  returns to status; `CTRL-SHIFT-I` twice goes forward again, cursor and
  scroll restored each time.
- [ ] **N-2** At the start of CurrantGit history `CTRL-O` falls through to
  Neovim's normal jump list.
- [ ] **N-3** `gq` from any surface (status, diff, log, commit, activity,
  deleted view, blame, `D` tab, resolver) returns to the buffer it replaced.

## 18. Configuration

In a scratch Neovim with this checkout on the runtimepath
(`nvim --clean --cmd "set rtp^=~/Repos/currantgit.nvim"`), in shop:

- [ ] **G-1** `:lua require("currantgit").setup({ ui = { title = "My Git" } })`
  then `:Git`: the header is prefixed with `My Git`.
- [ ] **G-2** `ui.icons = { modified = "~" }`: modified rows show `~`.
- [ ] **G-3** `ui.show_counts = false`: no heading has a count. Status shows
  `Changes`, `Staged changes`, `Unstaged changes`, `Untracked files`,
  `Unpushed to origin/main`; `:Git branch` shows `Local` and `Remote`; during
  a rebase (section 15) the plan heading is just `Rebase plan`. `=` and `zc`
  on them still fold, and folds survive `r`. (A list cut at 256 commits ends
  in a `(more not shown)` row instead of `256+`; the e2e suite covers it.) Per-file conflict counts
  (`0/2`) are not heading counts and stay.
- [ ] **G-4** `conflict = { layout = "single" }`: in kitchen, `<CR>` on a
  conflict opens the result pane alone; `gl` gives three.
- [ ] **G-5** Highlight overrides: `:hi CurrantGitHeading guifg=red` before
  `:Git`: headings are red.

## 19. Integration API

In shop status:

- [ ] **Q-1** `:lua =require("currantgit").discovery()` on a file row lists
  entries with `id`, `key`, `label`, `desc` matching the action list.
- [ ] **Q-2** `:lua =require("currantgit").which_key()` returns a mapping
  table for the row.
- [ ] **Q-3** Both return `{}` in an ordinary buffer.

## Done

Run `bash ~/currantgit-playground/reset.sh` to leave the playground clean.
