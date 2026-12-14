---
name: keep-no-unneeded-files-on-disk
description: Standing rule - do not leave irrelevant or unneeded files on disk; delete the working files a task made (temp run folders, scratch tests, old results, superseded notes) when they are no longer needed, without asking. Cleanup after a merge needs no question.
type: feedback
tags: [cleanup, disk, git, worktrees, process, standing-rule]
status: active
---

Aaron (2026-12-14): "cleanup is always after merge no need to ask me. Dont keep irrelevant or unnecessary files on disk".

**Why:** Leftover test folders, result files, snapshots and worktrees pile up and nobody goes back to remove them.

**How to apply:**
- After an approved merge, the push, `git worktree remove`, `git branch -d` and `git worktree prune` are part of the merge. Do not ask about each step.
- Before a task is reported done, delete what it made and no longer needs: temp run folders, scratch scripts and logs, superseded result files, migration snapshots.
- Keep what a record points to (for example a result file that a note cites) and what a running agent still reads.
- Look at the target first. Ask only when the files are not the task's own, or may be the only copy of something.
- Report what was removed in one or two lines.
