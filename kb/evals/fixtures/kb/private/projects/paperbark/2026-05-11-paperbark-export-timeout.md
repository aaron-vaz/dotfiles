---
name: 2026-05-11-paperbark-export-timeout
description: paperbark: nightly export timed out on a missing database index
type: knowledge
tags: [paperbark, database]
status: active
project: paperbark
date: 2026-05-11
---

## Finding

The nightly export scanned a whole table. A new index on the date column fixed it.
