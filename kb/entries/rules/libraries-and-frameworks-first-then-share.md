---
name: libraries-and-frameworks-first-then-share
description: Reuse the framework, standard and shared libraries before you write plumbing; build what is missing once and share it.
type: feedback
tags: [engineering-standards, libraries, reuse]
status: active
---

Before you write plumbing, check what the framework, the standard library and the shared libraries already give, at the version that the project resolves.

If nothing fits, build it once, share it and document it. Do not keep a private copy in each module. A new dependency needs approval.

**Why:** Reuse saves time, for agents as for people.
