# Iteration: three gaps from 0044-0046

## Outcome

- Visual `R` in status and the log no longer hits Vim's E21: it leaves
  Visual mode and says what R does (`visual_R`).
- The "Available actions" list, and status's per-row R keys, follow the
  row shown after `zc`/`zo`/`za`, which change it without CursorMoved
  (`follow_folds`, on SafeState). Status and branches.
- A fold closed inside a closed fold is remembered across a re-render:
  `closed_fold_keys` opens each closed fold one level to look inside, then
  closes it again and restores the view.

## Evidence

- Test-first: tests/e2e/status_gaps.lua (4 scenarios), all failing on the
  unfixed code.
- A false lead worth keeping: the two-window scenario first came back
  with CTRL-O and lost the section fold. That is 'foldopen' "jump" opening
  the fold the cursor lands on, Vim's own behaviour; the test now uses
  `:buffer #`. A per-window restore written for it was removed (docs/gotchas.md).
- Adversarial pass: tests/e2e/status_gaps_edges.lua. Three bugs, each
  with a regression that failed on the unfixed code:
  - hunk fold keys are cached by mode, path and hunk id, and ids restart
    in every commit's `git show`, so closing hunk 1 under one commit closed
    hunk 1 under another after `r`; the key now includes the owning row;
  - other windows on the buffer kept stale folds after a re-render (see
    docs/gotchas.md), so `:foldclose` closed the wrong fold or could not
    reach inside a closed one; they are recomputed with `zX` first, and
    their view restored;
  - the SafeState autocmd outlived `:bwipeout` and piled up; it deletes
    itself once its buffer is gone.
- `scripts/test`: validate, smoke, help (45 mappings), 350 e2e scenarios OK.
- Measured: a capture with 600 hunks and 1203 closed folds takes ~10 ms.
- Known: a closed hunk body fold (inside a hunk) reopens on re-render;
  Select-mode and diff/branches Visual `R` still give Vim's E21 (no R keys
  there).
