---
name: no-unrequested-ci-or-scope-in-agent-briefs
description: Audit findings are not approvals. Sub-agent briefs list only fixes Aaron approved; new infrastructure (CI workflows, dependencies, tooling, endpoints) goes under "needs decision" and is asked first.
type: feedback
tags: [process, delegation, ci, scope]
status: active
---

Do not put new infrastructure (CI workflows, new dependencies, new tooling, new endpoints) into a sub-agent brief unless Aaron asked for it.

**Why:** An audit finding ("no CI") was turned into an optional "add a minimal workflow if safe" instruction in an implementer brief. The agent built it, it failed on the CI runner, and Aaron asked who approved it. Findings are not approvals. A workflow on a PR also consumes paid CI minutes on every push during development.

**How to apply:** When briefing sub-agents from an audit, list only fixes Aaron approved. Put every "add X" item under NEEDS DECISION and ask first. If something unrequested lands in a PR, remove it with a plain-push revert (no force-push) and say who added it.
