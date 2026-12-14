---
name: pr-drafts-not-artifacts
description: Show PR, commit and Slack drafts in the terminal or as a file path, never as a hosted page, and delete superseded one-off pages. Exception - for an explicitly named stack of PRs Aaron may waive the draft preview.
type: feedback
tags: [pr, drafts, workflow, external-communications, stacked-prs]
status: active
---

PR bodies are approved in the terminal or from draft files on disk. Never turn them into a hosted page.

**Why:** Aaron, after seven stacked PR drafts were published as a page: "why is the pr body a artifact? thats a waste" and "i dont need an artifact for pr drafts". He also asked for superseded pages to be cleaned up: "cleanup the old arifacts also if you created a new version".

**How to apply:**
- PR, commit or Slack drafts: show the title and body in the terminal, or point to the draft files, and wait for approval.
- When a hosted page is superseded by a newer one, or was a one-off review aid that has done its job, delete it (for example with the artifact tool's delete action). Keep only the current one.
- The review walkthrough is still a page (see [[junior-walkthrough-is-an-artifact-page]]). This rule is about drafts of text bound for elsewhere.
- Exception, only when Aaron said so for a specific stack: once the branches of an approved series of increments are pushed and verified, create the PRs as a stack with `gh pr create`, each based on the previous branch, without a preview round. The drafts were pure latency because the work had already been walked through and approved increment by increment, and a PR can be edited afterwards. It overrides the draft-approval rule for those PRs only.
  - Still follow the PR writing rules: describe what the branch adds, no decision-history narrative, no checked-box test plan, no session link anywhere, and end the body with the attribution line the environment requires.
  - Merging, closing and force-pushing are never done on his behalf. Creating the PRs and pushing the feature branches is allowed.
  - Report the PR URLs and the stack order afterwards, plus anything a reviewer must know that does not fit a description.

## Related

- [[asks-stay-open-until-explicit-approval]]
