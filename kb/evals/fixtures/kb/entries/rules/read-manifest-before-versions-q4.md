---
name: read-manifest-before-versions-q4
description: Never assume library versions from training data; read the project manifest
type: feedback
tags: [domain-rules, dependencies, versions]
status: active
---

Never assume library versions from training data. The project manifest is the ground truth.

**Why:** Training data is older than the project, and APIs change between versions.

**How to apply:** Before you state or use a version, read the version catalog or build file. If there is none, ask.

## Related

- [[verify-identifiers-from-source-k7]]
