# Iteration: suggested merges and rerere (issue 0010, slice 4)

## Outcome

- `cm` in the resolver's result pane takes a suggested merge for the
  region under the cursor. Git conflicts on edits that touch or neighbour
  each other (ours changes line 2, theirs line 3); when the two sides' line
  edits against the base never change the same lines, the suggestion is the
  base with both applied. The region under the cursor previews it as
  virtual lines; it is one undoable buffer edit and never touches the
  file on disk or the index. Otherwise `cm` says why there is none.
- Status rows count suggestions (`0/2, 1 suggested`) and name files Git's
  rerere resolved (`resolved by rerere`), which are still unmerged until `s`.
- Works with Git's default merge-style markers: the base is rebuilt from a
  diff3 merge of the same stages (docs/decisions/0017).
- Older bugs fixed on the way: CRLF conflicts counted as resolved;
  `conflict-marker-size` was ignored (both affected the `n/m` counts).

## Item/action seam

- New action `conflict.take_suggestion` (`cm`), the `c`-prefixed family of
  docs/decisions/0014: outside a region it is Vim's own `c` + motion.
- Region items gain `suggestion` / `no_suggestion`; stage regions gain
  `derived_base`; conflict-file items gain `suggested`, `rerere`,
  `marker_size`. `M.suggest` and `M.derive_bases` are public and pure.
- `same_sides` now compares the base too when both regions carry one.

## Bugs found

- During implementation: none beyond the design (verified merge-file
  styles, vim.diff indices, rerere outputs first).
- Adversarial pass (independent context), all fixed:
  - Merge style splits conflicts at shared runs, so a region could take a
    look-alike later conflict's base and suggest a wrong merge; regions
    are now anchored by position.
  - diff3 and zdiff3 markers gave different suggestions (a line both sides
    add at a region edge was doubled under diff3); ambiguous cases offer
    none.
  - Two conflicts with identical sides: after resolving one, `cm` on the
    other took the first one's merge. Twins with different suggestions
    now offer none.
  - rerere credited hand resolutions when `MERGE_RR` was missing (rerere
    turned on mid-merge, or `rerere clear`).
  - CRLF conflicts counted `1/1` (vim.system text mode strips `\r`).
  - `conflict-marker-size` was ignored (fixed after the pass: check-attr,
    `--marker-size`, sized parsing everywhere).
  - Repeated lines gave algorithm-dependent merges (49 in 20,000 random
    cases); suggestions now require histogram, myers and patience to agree.

## Evidence

- Test-first: tests/e2e/conflict_suggest.lua (7 scenarios); 6 failed on
  the unfixed code, the hand-resolution one already passed.
- tests/conflict_suggest.lua: hand cases, regressions, a 150-case property
  test across all three marker styles.
- tests/e2e/conflict_suggest_edges.lua (20 scenarios, adversarial).
- `scripts/test`: 148 e2e scenarios OK.

## Drift check

- Known gap: rerere turned on mid-merge followed by a manual `git rerere`
  creates `MERGE_RR` without the hand-resolved file, which is then
  credited to rerere.
- Not done: word-level suggestions; `git rerere forget` from status.
- Found, out of scope: status errors for any path containing a newline
  (`'replacement string' item contains newlines`); filed as the next fix.
- Cost: the collision check is quadratic and runs on every status
  refresh (about 0.5 s for a 40k-line region with 10k edits per side).
