---
name: review-findings-as-scannable-table
description: Every review or audit output ends with a scannable table of all findings, one row each, with no paragraph per finding; Aaron drills into the ones he picks.
type: feedback
tags: [review, output-format, communication]
status: active
---

End every review (self-review, code review, PR review, adversarial review, audit) with a **table of all findings**: one row per finding, scannable in one pass. Aaron reads the table, picks what matters, and asks for the detail on those. Do not write a paragraph per finding and expect it to be reviewable.

Columns that work: `#`, severity, `file:line`, one-line finding, status (fixed / reported / needs decision).

**Why:** A wall of multi-sentence findings forces him to read everything at full depth to decide what deserves attention, which is the reviewer's job, not his. The table inverts it: he triages from the summary and spends his attention on the two or three that matter. He said it plainly: "you writing paragraphs doesn't make it easier for me to review."

**How to apply:** Put the table last, always, since it is the thing he reads first. Prose above it is optional context, not the deliverable; keep it to a couple of lines at most, or omit it. One line per finding in the table, no wrapping sentences. Offer the deep dive explicitly ("say which numbers and I'll expand") rather than pre-writing it. Applies to any multi-finding output, not only reviews: audit results, dependency sweeps, spec-compliance checks.
