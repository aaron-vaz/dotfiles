# Git Rules

## Plain `git` vs `git -C`

- **CWD is repo** → use plain `git status`, `git add`, `git commit`
- **CWD elsewhere** → use `git -C <path> status`, `git -C <path> add`
- **Never** use `git -C` when already in target repo — unnecessary noise

## Commit Format

```bash
git commit -m "$(cat <<'EOF'
feat: add new feature

Description of changes.

Co-Authored-By: Claude Sonnet 4.6 <noreply@anthropic.com>
EOF
)"
```

## Worktrees — Check Whenever a Branch Is Mentioned

Trigger: any mention of a branch name, "our branch", "the feature branch", diff/review requests ("what did we change", "show me the diff"), or "continue work on X" — not diff-review alone.

1. Run `git worktree list` first
2. If worktrees exist, identify which one holds the named/feature branch (branch name is the clue)
3. Operate (diff/read/edit/commit) from that worktree — NOT the main working tree

Reason: most worktree workflows exist precisely because the branch isn't checked out in the main tree — operating on the main repo when the branch lives in a worktree returns wrong/empty results or edits the wrong checkout.

## Worktree Cleanup

A worktree is removable when it is clean (no changes, no untracked files) and merged: HEAD reaches the default branch through a merge's side parent. A HEAD on its first-parent line (the tip, or a stale start point) has no commits of its own, so Git alone does not prove that it is merged: a merged PR does. Aaron's standing permission: remove those without asking, with `git worktree remove <path>` then `git branch -d <branch>` (never `-D`, never `--force`) and `git worktree prune`.
- `git worktree remove` also deletes ignored files, so check `git status --ignored` for anything worth keeping.
- Do it when a PR merges and when the SessionStart hook `stale-worktrees-suggest.sh` lists them. A gone upstream, or a squash, rebase or fast-forward merge, is not proof by itself: run `gh pr list --state merged --head <branch>`, remove if it shows a merged PR, else ask.
- Ask first for dirty, unpushed or unknown ones. Never remove the current session's worktree or the main checkout. KB: `remove-merged-clean-worktrees`.

## Anti-Patterns

- **No `cd` chaining** — use `git -C <path>` or subshell `(cd path && git ...)`
- **No `git -C` in repo** — plain `git` cleaner
- **Always check status/diff before commit**
- **Never act on a branch without first checking `git worktree list`** — feature work is almost always in a worktree
- **Never leave a clean, merged worktree behind** — see Worktree Cleanup
