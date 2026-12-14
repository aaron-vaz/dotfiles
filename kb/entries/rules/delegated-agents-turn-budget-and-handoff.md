---
name: delegated-agents-turn-budget-and-handoff
description: Standing rule (2026-11-14) for any delegated agent - know the turn limit, write a handoff note early, commit/report before the limit; briefs must state the limit and the handoff and report paths. A cut-off agent returns nothing.
type: feedback
tags: [delegation, subagents, workflow, handoff, turn-limit, agents]
status: active
---

Every delegated agent (subagent, worker, background agent) has a hard turn limit. At the limit it is cut off and the controller gets no report, so state held only in the agent's head is lost.

**Why:** Aaron asked on 2026-11-14 to make this a standard after implementers on a 40-turn limit repeatedly stopped mid-task with no report during multi-file UI work, and controllers had to resume them blind.

**How to apply:**
- Agents: know your limit; write a handoff note (goal, done, remaining, state, next step) within your first 3 tool rounds and update it after every unit; commit after each unit when git writes are allowed; stop starting new work at about 70% of the limit and report by about 85%, as `PARTIAL` with the next step if unfinished.
- Controllers (whoever writes the brief): state the agent's turn limit, name the handoff-note path and the report path, say whether git writes are allowed, and size units to need under about 60% of the limit. Resume a cut-off agent once with a pointer to its handoff note instead of re-briefing.
- Claude Code implementation (tool-specific, not part of this rule): each definition in `~/.claude/agents/` has a "Turn budget and handoff" section and `~/.claude/references/subagent-turn-budget-and-handoff.md` is the long form; `tests/delegation-mechanical.sh` (T8e) checks every definition names its own limit.
