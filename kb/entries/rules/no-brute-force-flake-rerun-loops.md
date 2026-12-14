---
name: no-brute-force-flake-rerun-loops
description: Do not brief agents to rerun a test dozens of times to chase a one-off flake; the loop is slow and cannot prove the flake is gone. Read the test for the race and report it as an open item.
type: feedback
tags: [testing, flaky-tests, delegation, verification, cost]
status: active
---

Do not put "rerun test X N times" loops (N in the tens) in an agent brief to reproduce or rule out a rare flake.

**Why:** Aaron called a 40-run loop ridiculous. Each run of an integration test with a containerised database took about 3 minutes, so the loop added roughly 2 hours. The flake had been seen once in about 78 runs, so forty clean runs would only catch it about 40% of the time: expensive, and it still proves nothing.

**How to apply:**
- For a one-off flake with an unknown cause, read the test for the race: shared state, timing, lock waits, polling. Report it as an open item with what you know.
- Rerun a handful of times at most, and only when a fix needs confirming.
- If more evidence is really needed, ask Aaron before spending more than about 10 minutes on reruns.
- The same goes for any repeated-run verification an agent proposes: weigh what it costs against what it can prove before briefing it.
