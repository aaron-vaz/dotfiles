---
name: verify-before-claiming-pass
description: Before saying a build or test passed, check the exit status, read the complete output, and confirm the module and the real inputs. Report skipped tests.
type: feedback
tags: [testing, verification, build, gradle]
status: active
date: 2026-12-05
---

Before you say that a build or test passed, check the exit status, read the complete output, and confirm the module and the real inputs. Report skipped tests.

**Why:** A pass claim is only as good as what was checked. A cached task, the wrong module or a skipped test can each look green. Gathered from the existing testing rules (rules/testing.md, AGENTS.md "Testing") and a knowledge-base spec; approved 2026-12-05.

**How to apply:**
- Check the exit status of the build or test command itself, not of a pipe after it.
- Read the whole output. Fix all errors in one pass, then run once.
- Confirm that the output names the module or package you changed.
- Confirm that the run used the real inputs, not only a stub or a narrowed filter.
- All green: no failures and no skipped tests. If any were skipped, say which and why.
- If a pass looks stale, see [[gradle-keep-incremental-builds]] for when a clean run is right.

## Related

- [[gradle-keep-incremental-builds]]
- [[test-behavior-not-framework-mechanism]]
