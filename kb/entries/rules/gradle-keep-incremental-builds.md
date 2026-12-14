---
name: gradle-keep-incremental-builds
description: Do not discard Gradle's build cache and incremental compilation by default. No clean, --no-build-cache or --rerun-tasks in routine verification; use them only after build-logic or dependency changes, or when a pass looks stale.
type: feedback
tags: [gradle, build, testing, verification, cost]
status: active
date: 2026-10-13
---

Routine verification runs the module's normal build and test tasks (for example `./gradlew build integrationTest`) and lets Gradle reuse its cache and up-to-date checks.

**Why:** The user asked: "you seem to throw away gradle optimisations with incremental builds and caching so are your forcing this to happen?" Every verification brief in one large rewrite used `clean build integrationTest --no-build-cache` or `--rerun-tasks`. That turned each pass into a full rebuild of about two hours and put whole-suite load on the machine, where a one-off integration-test failure appeared during a concurrent second Gradle run.

**How to apply:**
- Default: no `clean`, no `--no-build-cache`, no `--rerun-tasks`.
- Force a rerun only with a reason: the version catalog or build-logic changed, a dependency was upgraded (see the cache false-pass pitfall in rules/testing.md), or a pass looks stale. Rerun just the affected module and say why in the brief.
- Run one Gradle build at a time (check for a running Gradle daemon or build first, for example `pgrep -f GradleDaemon`).

## Related

- [[no-brute-force-flake-rerun-loops]]
