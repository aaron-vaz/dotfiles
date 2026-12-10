---
name: delete-completed-plans
description: No plans, specs or decision records in repos. Current behaviour and the reason for a rule go in the normal docs (AGENTS.md, architecture, runbooks); history stays in git and the KB.
type: feedback
tags: [plans, repo-hygiene, docs, decision-records, specs, adr, slop]
status: active
---

Repos hold no plan files, design specs or decision records (`docs/plans`, `docs/superpowers/specs`, `docs/decisions` and the like). Aaron, 2026-11-21: "i dont like plans or ai slop like that in the repos", on being told one repo keeps 30 decision records.

**Why:** These documents are written once around a piece of work and then drift from the code. A decision record that holds a live rule hides it from the docs an agent reads, and its "options considered" narrative is noise to anyone working on the code now. Git history and the KB already keep the history.

**How to apply:**
- Never write a plan, spec or decision record into a repo. Use the session scratchpad during the work and the KB for anything worth keeping.
- What the system does now goes in the normal docs: the root and nested `AGENTS.md`, `docs/architecture.md`, runbooks, conventions. A rule whose reason is not obvious carries that reason in one sentence next to the rule, in the code's own terms, so a later agent does not "simplify" it away.
- When a repo already has these files, fold any live rule or reason they hold into the normal docs and delete them, fixing every link, routing row and docs test that pointed at them. Deleting files still needs Aaron's go-ahead (global Permissions).
- Scratch scripts, briefs and logs in the session scratchpad are cleaned up at the end of the work.

## Related

- [[ai-native-repos-progressive-docs-and-runbooks]]
- [[2026-08-09-no-plan-referencing-code-comments]]
