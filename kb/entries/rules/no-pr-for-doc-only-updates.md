---
name: no-pr-for-doc-only-updates
description: Doc-only and agent-instruction-only changes go on their branch as ONE commit and are pushed; do not open a PR for them and do not split them into phase commits.
type: feedback
tags: [pull-requests, documentation, agent-instructions, git, commits]
status: active
---

For doc-only updates (agent instruction files, skills, rules, docs, comment cleanups), make a single commit on the branch and push it, but do not open a pull request. Aaron: "don't open pr for doc updates" and, about a split history, "should have squashed into one commit".

**Why:** Aaron handles doc changes himself; a PR for them is unwanted noise. With no PR there is no review that benefits from phase-by-phase commits (verbatim move, compression, reference cleanup), so separate commits are just history noise.

**How to apply:**
- Stage everything and make one commit for the whole doc update, then push and report the branch. Do not run `gh pr create` and do not offer to.
- If more doc changes follow on the same branch before it is handed back, amend or squash them into that commit and push with `--force-with-lease`. Phase snapshots for self-verification go in the scratchpad, not in commits.
- If a branch mixes code and docs, the normal PR flow applies; ask if unclear.

## Related

- [[follow-documented-flow-dont-ask]]
- [[no-agents-md-refs-in-code-or-docs]]
