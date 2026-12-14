---
name: review-against-base-branch
description: Review a change against its current base branch, and fetch first.
type: feedback
tags: [review, git, stale-code]
status: active
date: 2026-12-05
---

Review a change against its current base branch. Fetch first.

**Why:** A stale local base shows changes that are not part of the work, or hides conflicts with what has since merged. Approved 2026-12-05.

**How to apply:**
- Run `git fetch` before reading the diff.
- Find the base from the PR itself (`gh pr view <number> --json baseRefName`). Do not assume the default branch.
- Diff against the fetched base, for example `git diff origin/<base>...<branch>`.

## Related

- [[fetch-before-reading-another-repo]]
- [[surface-review-gaps-before-merge]]
