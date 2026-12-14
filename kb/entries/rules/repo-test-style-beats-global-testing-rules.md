---
name: repo-test-style-beats-global-testing-rules
description: A repo's own test conventions outrank the personal default testing rules.
type: feedback
tags: [testing, code-style, repo-conventions]
status: active
---

Follow the test conventions of the repo (naming, structure, assertion library, fixtures), also where they differ from your default rules. Read a neighbouring test first. Use the defaults only where the repo has no pattern.

Rules that make a failure easy to diagnose, such as specific assertions, still apply.

**Why:** One file has one style. A second style is noise.
