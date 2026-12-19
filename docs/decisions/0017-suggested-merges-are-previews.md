# 0017: Suggested merges are previews, computed from a verified base

## Context

Issue 0010 slice 4 asks for "suggested auto-merge of non-overlapping edits
within one region (suggest, never apply silently)". Git's merge (xdiff)
reports a conflict when the two sides' edits touch or neighbour each other,
not only when they overlap: ours changing line 2 and theirs changing line 3
is a conflict. A suggestion needs the region's base, but Git's default
`merge` conflict style writes none, and that style also joins neighbouring
conflicts (and the unchanged lines between them) into one region, so
regions do not line up one to one with a diff3 merge of the same stages.

## Decision

- The suggestion is computed, never applied: the region under the cursor
  shows it as virtual lines, and only `cm` puts it in the buffer, as one
  undoable change. Nothing writes the file or the index.
- Line edits come from `vim.diff` (xdiff, `result_type = "indices"`) of
  base→ours and base→theirs. A suggestion exists only when no ours edit
  and theirs edit change the same base lines, insert at the same position,
  or insert strictly inside the other's range. Identical edits count once.
- With merge-style markers, the base is rebuilt from `git merge-file
  --diff3` of the same stages: consecutive diff3 regions plus their gap
  lines, accepted only if the rebuilt ours and theirs both equal the
  region's exactly (a one-sided change in a gap breaks one of them). It is
  stored as `derived_base` and used only for suggestions. `c0` keeps
  requiring a real base from the markers.
- The rebuild is also anchored by position: a region and its first diff3
  part must start at the same line of the "ours everywhere" file, which is
  the same file in every marker style. Merge style also splits conflicts
  at shared runs, and sides alone matched a region to a look-alike.
- No suggestion when it is not unique: when diff3 and zdiff3 readings of
  lines both sides share at a region's edges disagree; when histogram,
  myers and patience disagree; when the live region no longer matches the
  stages (base section included); or when two merge-style regions have the
  same sides, one is resolved, and their suggestions differ.

## Consequences

- With the default conflict style, `cm` works without the user setting
  `merge.conflictStyle`.
- A suggestion is a line-level guess and can be semantically wrong (two
  edits to neighbouring lines of one statement). That is why it is a
  preview behind an explicit key, not an automatic resolution.
- One extra `git merge-file` runs per conflicted text file when its regions
  lack a base.

## Revisit when

Git exposes a merge level that resolves adjacent edits, or users want
word-level suggestions.
