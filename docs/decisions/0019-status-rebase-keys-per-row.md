# 0019: The R rebase keys on status commit rows, mapped per row

## Context

Status lists Unpushed/Unpulled commits (iteration 0043). Fugitive's
rebase keys work from those rows. On the log they are `Ri Rf Ru Rp Rw Rm
Rd` (decision 0018). In status, plain `R` is restore-conflict: a
buffer-local `Ri` would make every `R` wait out 'timeoutlen' first (300 ms
in the maintainer's config).

Checked before choosing, with the maintainer's real config loaded
(lazy.nvim, VeryLazy fired, status open): no global or buffer mapping
starts with `R` or `r`; `gr` is taken (Neovim's LSP defaults `grn` `gra`
`grr` `gri` `grt` `grx`, and a References map), so a `gr` prefix was out.
Vim's own `R` (Replace mode) does nothing in a read-only buffer.

## Decision

- The same keys as the log, `Ri Rf Ru Rp Rw Rm Rd`, on status commit
  rows, with the same checks and refusals (`rebase_from`).
- They are mapped only while the cursor is on a commit row
  (`sync_status_rebase_keys`, on attach and CursorMoved). There, `R` alone
  is `<Nop>`, as on the log. On every other row the R keys are unmapped
  and `R` is restore-conflict, with no prefix to wait for.
- `Ru` and `Rp` are offered on commit rows only, not on every status row.

## Consequences

- One set of rebase keys to learn, the log's.
- A commit row and a conflict row never need the same key.
- Mappings that change with the cursor row are new in CurrantGit. Status
  already maps `rr`/`rs`/`ra`/`re` only during an operation.

## Revisit if

- CurrantGit moves refresh off `r` (decision 0018), or restore-conflict
  off `R`.
