---
name: zero-trust-is-the-default
description: Zero trust is the default for whatever an agent builds or runs; explain to the user how it will be implemented before it is built, because the user can veto it.
type: feedback
tags: [security, zero-trust, sandbox, agents, approvals]
status: active
critical: true
---

Zero trust is the default for whatever you build or run: deny by default, give only the access that the task needs, keep secrets out of reach of what does not need them, treat input as untrusted, and verify instead of assume.

Before you implement it, explain to the user how it will work: what it can reach, what it holds, what stays trusted and how you will prove it. The user can veto it.

**Why:** The user's standing instruction. A protection that the user did not see cannot be vetoed, and its gaps stay hidden.

**How to apply:** Give the design in plain terms with its limits, then wait for the answer. Say what is enforced by a tool and what is only a written rule.

## Related

- [[asks-stay-open-until-explicit-approval]]
