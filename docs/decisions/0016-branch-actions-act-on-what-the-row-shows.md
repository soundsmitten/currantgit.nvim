# 0016: Branch actions act on exactly what the row shows

## Context

The branch surface (`:Git branch`, iteration 0036) is the first surface whose
mutations target refs rather than paths. Two Git behaviors make a naive
`git branch` call act on something other than what the user saw:

- `git branch <name>` expands `@{-N}` inside the name: in Git 2.50.1,
  `git branch -- '@{-1}x' main` created `mainx`. `git check-ref-format
  --branch` accepts the same input and prints the expanded name.
- A branch can move between drawing the list and confirming `X`; deleting by
  name then removes a tip the user never saw. The branch's own reflog goes
  with it, so after `-D` its commits are reachable only through HEAD's
  reflog, and only if they were ever checked out.

## Decision

- `X` re-reads the ref (`rev-parse --verify -q <refname>`) after the
  confirmation and again before `-D`; if it no longer equals the row's commit,
  nothing is deleted and the user is told to refresh. `-d` always runs first,
  and `-D` needs a second confirmation that says the branch is unmerged.
- `cb` runs `check-ref-format --branch <name>` first and refuses (WARN) when
  it fails or when its output differs from what was typed. Only then does it
  run `git branch -- <name> <refname>`.
- `cb` re-reads its start ref the same way before creating.
- `cw` (check the branch out in a new worktree, iteration 0039) follows the
  same rule: `check-ref-format --branch` must print the name back unchanged
  (`git worktree add <path> <name>` reads `-` as the previous branch and
  `HEAD` as a commit), and the ref must still be at the row's commit, or a
  deleted branch would fall through to a tag of the same name.
- Rows and actions carry the full refname. A local row switches by name with
  `--no-guess`, so `coo` never silently creates a tracking branch. A local
  name starting with "-" is refused: `git switch` reads it as an option
  even after `--` (`--orphan=x` empties the work tree). `git branch -d/-D`
  get `--` before the name.
- A remote row names its local branch itself: the refname minus the
  longest `refs/remotes/<remote>/` prefix among `git remote`, then
  `git switch --track -c <name> <refname>`. Git's own derivation turned
  `refs/remotes/a/b/feat` into `b/feat` for a remote named `a/b`.

## Consequences

- There is a small window between the re-read and `git branch -d/-D` (or
  `git branch` for `cb`).
  `git branch` has no "expected old value" option; `git update-ref -d <ref>
  <old>` does, but skips the merged and worktree checks that make `-d` safe.
  The window was accepted.
- A branch literally named `@` can be listed, created and deleted, but `coo`
  on it fails in Git (`switch @` means HEAD). Git's error is shown.

## Revisit when

Git grows an old-value check for `git branch -d`, or a branch action needs
to run on many rows at once (one re-read per row would then be worth
batching).
