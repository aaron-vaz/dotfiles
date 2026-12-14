---
name: prove-a-regression-guard-red
description: A test that guards a known bug is not done until you have put the bug back and seen the test fail.
type: feedback
tags: [testing, regression-guard, review-technique]
status: active
---

A test that guards a known bug is not done until it has failed on that bug. Put the bug back, see the test fail, remove the bug, see it pass.

If the chosen input does not tell right from wrong, search for one that does. Prefer an assertion that fails as soon as the two behaviours become the same.

**Why:** A new test that passes proves nothing by itself.
