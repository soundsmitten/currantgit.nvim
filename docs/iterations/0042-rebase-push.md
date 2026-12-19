# Iteration: Rp, rebase onto the push target (Fugitive's rp)

## Outcome

- On `:Git log`, `Rp` runs `git rebase -i` onto `@{push}`: the commits
  `git push` has not sent yet. In a triangular workflow
  (`remote.pushDefault`, `branch.<name>.pushRemote`) that differs from `Ru`.
  It is Fugitive's `rp` under `R` (docs/decisions/0018).

## Item/action seam

- Action `rebase.push`; `rebase_from(item, "push")` shares one path with
  `Ru` (`rebase.upstream`).
- Both now resolve the ref with `rev-parse --symbolic-full-name`, pin it to
  a full commit ID, and use that one ID for the merge check and the rebase.
  When Git resolves no ref, its own reason is the refusal (detached HEAD,
  no upstream, `push.default=nothing`, a `simple` push it cannot name). A
  ref that was never fetched gets a clearer message than Git's "ambiguous
  argument". CurrantGit never works out a push destination itself.

## Evidence

- Test-first: tests/e2e/rebase_push.lua (3 scenarios), all failing on the
  unfixed code for the right reason (no todo, no refusal, no footer entry).
- Git behavior checked on 2.50.1: `@{push}` under push.default simple,
  current, upstream, nothing; triangular via remote.pushDefault and
  branch.<name>.pushRemote; never-pushed and detached cases
  (docs/gotchas.md).
- Adversarial pass by an independent reviewing agent:
  tests/e2e/rebase_push_edges.lua (22 scenarios): pushRemote over
  pushDefault, push.default simple/nothing/upstream/matching, never-fetched
  and pruned refs, detached HEAD, a branch and a tag shadowing the push
  ref's short name, merges above and below @{push}, HEAD at/behind/diverged
  from @{push}, a non-commit @{push}, a merge in progress, unsaved buffers,
  a dirty worktree, an emptied todo. Each checks HEAD, every ref and the
  rebase-merge directory. No bugs found; the missing-ref message now also
  fits a pruned upstream.
- `scripts/test`: validate, smoke, 257 e2e scenarios OK.

## Drift check

- `Ru` changed with `Rp`: it now names Git's reason (was "no upstream" for
  every failure) and rebases onto the full ID resolved at the keypress.
- Not done: rebase keys from status. Status has no commit rows yet; the
  next slice adds Fugitive's Unpushed/Unpulled sections.
