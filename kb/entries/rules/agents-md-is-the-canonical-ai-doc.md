---
name: "agents-md-is-the-canonical-ai-doc"
description: "AGENTS.md holds all agent instructions because it is the cross-harness standard; CLAUDE.md and any other tool-specific file is a one-line import only, never a content home"
type: feedback
tags: [documentation, agents-md, claude-md, repo-conventions, tooling, portability]
status: active
---

Every repo keeps its agent instructions in **`AGENTS.md`**. Tool-specific files — `CLAUDE.md`,
`.cursor/rules/`, and anything similar — contain a single import line (`@./AGENTS.md`) and nothing
else. That includes sections a tool generated itself, such as graphify's.

**Why:** `AGENTS.md` is the format other agent harnesses read. `CLAUDE.md` is Claude Code's alone,
so content that lives only there is invisible to every other tool someone might open the repo with
— the instructions exist but the agent never sees them. Keeping one canonical file means any
harness gets the full picture, and a repo stays usable regardless of which assistant is pointed at
it. Internal tidiness is a side effect, not the reason: the reason is portability.

The failure this prevents is quiet. A split across two files leaves each agent reading whichever
half its own tool loads, so it operates on partial instructions and nothing announces the gap.

**How to apply:** When adding or moving agent-facing documentation, write it to `AGENTS.md`. If a
repo has a `CLAUDE.md` holding real content, move that content into `AGENTS.md` and reduce
`CLAUDE.md` to `@./AGENTS.md` (or `@../AGENTS.md` from `.claude/`). Never add a new section to
`CLAUDE.md`, and don't leave a tool-generated section behind there just because the tool wrote it.
When explaining the change — in a commit message, PR, or review — give cross-harness portability as
the rationale, not house-style consistency; the wrong rationale invites the next agent to undo it.
