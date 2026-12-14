---
name: 2026-03-04-lantern-garden-cache-warmup
description: lantern-garden: slow first request fixed by warming the cache at start
type: project
tags: [lantern-garden, caching]
status: active
project: lantern-garden
date: 2026-03-04
---

## Problem

The first request after a start took eight seconds.

## Fix

The service now fills its cache before it reports ready.
