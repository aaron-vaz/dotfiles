---
name: no-agents-md-refs-in-code-or-docs
description: Source comments, KDoc and human docs never cite agent instruction files (AGENTS.md, skills, rules); state the rule or reason inline instead.
type: feedback
tags: [code-comments, documentation, agent-instructions]
status: active
---

Code comments, KDoc, SQL comments, build task descriptions and human-facing docs (README, docs/) must not cite agent instruction files: `AGENTS.md`, a skill, or a rules file ("see the Scheduling section of AGENTS.md", "AGENTS.md requires..."). Aaron: referencing agent files from docs "is wrong".

**Why:** Agent instruction files are tooling for AI agents, not a reference target for the codebase. They get split, moved and compressed, so section citations rot, and a human reader should not need agent config to understand code.

**How to apply:** When writing or reviewing a comment or doc, if it points at an agent file, delete the pointer. If the pointed-to reasoning is load-bearing, inline the reason in one sentence. Agent instruction files may still reference each other.
