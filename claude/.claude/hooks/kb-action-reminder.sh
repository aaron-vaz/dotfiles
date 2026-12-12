#!/bin/bash
# PreToolUse and PostToolUse(Bash), registered for both. After a review, PR creation,
# build or test command, add the matching KB entries as additionalContext. Before a
# gh pr merge, deny it once with the entries as the reason, so they are read before
# the merge. Logic and routes: kb/kb_reminder.py.
#
# Never denies anything else, or without recording that it did. ALWAYS exits 0;
# without the script or a Python >= 3.9 it is silent.

KB_DIR="${KB_ROOT:-${HOME:-}/.agents/kb}"
SCRIPT="$KB_DIR/kb_reminder.py"
PY="${KB_HOOK_PYTHON:-python3}"

# Draining stdin keeps the writer from hitting a broken pipe when there is nothing to run.
give_up() { cat >/dev/null 2>&1; exit 0; }

[ -f "$SCRIPT" ] || give_up

# Starting Python costs far more than this check, and most commands involve none of these tools.
# It reads raw JSON, where a newline or tab before a word is spelled \n or \t, hence the second
# left boundary. False positives only cost the Python start. Keep the words in step with the script.
# It scans the whole payload, tool output included, so it saves less when output mentions those words.
payload=$(cat)
printf '%s' "$payload" 2>/dev/null |
  LC_ALL=C grep -Eq '(^|[^[:alnum:]_]|\\[nrt])(gh|gradle|gradlew|pytest|cargo|go|npm|yarn|pnpm|make)($|[^[:alnum:]_])' ||
  exit 0

# The probe must not consume the payload on stdin.
"$PY" -c 'import sys; sys.exit(0 if sys.version_info >= (3, 9) else 1)' </dev/null >/dev/null 2>&1 || give_up

# No exec: a script that fails to compile must not turn into a hook error.
printf '%s' "$payload" 2>/dev/null |
  PYTHONDONTWRITEBYTECODE=1 "$PY" -B "$SCRIPT" hook --kb-root "$KB_DIR" 2>/dev/null
exit 0
