---
name: "spectra6-eink-no-text-on-green"
description: "Seeed reTerminal E1002 (Spectra 6), nominal-spectra6 profile: black text on white/yellow, white text on black/red/blue/green; never black text on red, blue or green."
type: feedback
tags: [tesserae, eink, spectra-6, reterminal, dashboard]
status: active
---

Text colour rule for Tesserae code elements on the E1002.

**Why:** Photos of the panel (2026-11-21): black text on green, red or blue fills was unreadable, while the preview (pure RGB) looked fine.

**How to apply:**
- Readable: black on white or yellow; white on black, red, blue or green.
- Never: black on red, blue or green.
- Keep the device calibration profile on "Nominal (uncalibrated)" (`nominal-spectra6`). The previous profile caused grain on red and yellow; element `dither` made no difference.
- Under that profile all six inks render solid; blends (grey, silver, sky) still dither.
- Judge colour on a photo of the panel, not the preview.

Related: [[respond-in-asd-ste100]]
