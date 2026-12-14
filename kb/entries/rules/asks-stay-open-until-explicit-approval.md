---
name: asks-stay-open-until-explicit-approval
description: A decision the agent puts to the user stays open until answered explicitly; a default, silence or a question back is not approval.
type: feedback
tags: [workflow, approvals, review]
status: active
critical: true
---

A decision that you put to the user stays open until the user answers it. A recommendation, a stated default, silence or a question back is not approval. Do not start work that depends on an open decision.

Give what is needed to decide: the plain meaning, an example, the options and your recommendation.

Whether a test is worth adding is not such a decision: decide, and report it in one line.

**Why:** A choice that lapses into a default was never made by the user.
