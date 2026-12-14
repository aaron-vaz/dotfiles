---
name: dont-announce-work-that-has-not-been-launched
description: Say "I'm continuing/running X" only when a background task or command is actually in flight; after answering a side question, either launch the next unit in the same turn or say plainly that it is not started.
type: feedback
tags: [process, honesty, delegation, status-reporting]
status: active
---

Never tell the user work is continuing unless something was actually launched for it.

**Why:** After answering a side question about a schema, the agent twice ended with "I'm continuing with the next step" while nothing was running. The user asked "Are you? I don't see anything running". Status text gets checked against what is visibly in flight (task panel, process list).

**How to apply:** Before writing "continuing", "running", "working on" or "next I'll", check that a background task or command exists from this turn or earlier and is still live. If a side question interrupts planned work, either launch the next unit in the same response or say plainly that it is not started and what it is waiting on.

## Related

- [[asks-stay-open-until-explicit-approval]]
