---
name: 2026-09-06-kotlin-dispatchers-server-side
description: On a JVM server, shared Kotlin dispatchers are fine for CPU-bound and blocking work; a long-lived background loop gets its own named dispatcher.
type: feedback
tags: [kotlin, coroutines, dispatchers, jvm-server]
status: active
---

On a JVM server, `Dispatchers.Default` and `Dispatchers.IO` are correct for CPU-bound and blocking work. A long-lived background loop gets its own named dispatcher from a JDK executor, for isolation, log attribution and shutdown.

`limitedParallelism(n, name)` does not name the threads. Spring runs `suspend` handlers on `Dispatchers.Unconfined`, so a request path needs no dispatcher switch unless it blocks.

**Why:** "Never use shared dispatchers on a server" is a wrong reading of the rule for background loops.
