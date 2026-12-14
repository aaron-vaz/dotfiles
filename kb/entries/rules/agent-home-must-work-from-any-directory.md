---
name: agent-home-must-work-from-any-directory
description: The agent home / second brain must work from any repo or directory. The user does not want to start sessions inside the home folder.
type: feedback
tags: [agent-home, second-brain, kb, hooks, claude-config]
status: active
---

The user starts agent sessions in the repo they work in, not in the agent home. This is where their design differs from the agent-home paper.

**Why:** The user said on 2026-12-12 that they do not want to keep starting sessions in the agent home.

**How to apply:**
- Load rules, skills and hooks from each agent's global config, never from a file found through the working directory.
- Use absolute paths (`~/.agents/...`). Sync commands use `git -C ~/.agents`.
- Do not require project checkouts inside the home.
