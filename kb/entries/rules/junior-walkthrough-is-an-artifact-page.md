---
name: junior-walkthrough-is-an-artifact-page
description: The junior-review-walkthrough for anything beyond a small change is a private Artifact HTML page (diagrams, before/after, collapsible code), not terminal text; "context is tight" is not a reason to downgrade.
type: feedback
tags: [junior-review-walkthrough, artifact, process, walkthrough]
status: active
---

When the `junior-review-walkthrough` skill runs on a non-trivial deliverable (more than a small change, and certainly multiple branches), the output is a private HTML page published with the Artifact tool, in the skill's seven-section order, written in the first person as a junior dev presenting to Aaron. Terminal text with ASCII diagrams is only for small changes.

**Why:** Aaron corrected this on 2026-11-05 ("You keep making this mistake this is not the output for the skill") after a long text walkthrough of three branches. It was a repeat mistake. A long session is not a reason to downgrade: the skill's own exception is "small changes, or when context is tight", and Aaron does not accept the second clause for a multi-branch deliverable.

**How to apply:**
- Load `artifact-design` (and `artifact-diagramming` for the flows) and call the Artifact tool for the page. Seven sections: ask and outcome, design decisions with who decided, how it works (flow diagrams, before/after), code walk in flow order with `path:line`, proof, risks and open questions, where I want your eyes.
- Read the real code before writing it; say what was not re-read and what is UNVERIFIED.
- Keep the page private; never put its URL in a commit, PR or issue. Record the URL in the feature KB entry.
- If context is tight, `checkpoint` first, then still build the page.
