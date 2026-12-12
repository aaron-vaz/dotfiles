#!/usr/bin/env bash
# test-audit-kb.sh — smoke tests for audit-kb.sh.
# Copies the script into a temp KB with fixture entries/ and private/, so the real
# KB and its audit log are never touched.
# Usage: bash test-audit-kb.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# The script reads this from the environment; a shell that exports it would point
# the test at the real private store.
unset KB_PRIVATE_DIR
# false exits non-zero, so the audit skips its Python context-budget step.
export KB_HOOK_PYTHON=false

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# write_entry PATH TYPE [extra frontmatter line]; PATH is relative to the KB
write_entry() {
  local path="$KB/$1" slug
  slug=$(basename "$1" .md)
  mkdir -p "$(dirname "$path")"
  {
    printf -- '---\nname: %s\ndescription: desc of %s\ntype: %s\nstatus: active\ntags: [demo]\n' "$slug" "$slug" "$2"
    [[ -z "${3:-}" ]] || echo "$3"
    printf -- '---\n\nbody\n'
  } > "$path"
}

# A clean KB: one entry per store folder kind, plus files that are not entries.
new_kb() {
  KB="$WORK/$1"
  mkdir -p "$KB/entries" "$KB/private/sources"
  cp "$SCRIPT_DIR/audit-kb.sh" "$KB/audit-kb.sh"
  write_entry entries/rules/a.md feedback
  write_entry private/projects/demo/b.md project
  echo "# Store guide" > "$KB/private/AGENTS.md"
  echo "# Source material" > "$KB/private/sources/c.md"
}

# Sets OUT and RC
audit() {
  RC=0
  OUT=$(bash "$KB/audit-kb.sh" "$@" 2>&1) || RC=$?
}

FAILURES=0
TESTS=0

# check NAME CONDITION...; every CONDITION is a [[ ]] expression over OUT and RC
check() {
  local name="$1" condition
  shift
  TESTS=$((TESTS + 1))
  for condition in "$@"; do
    if ! eval "[[ $condition ]]"; then
      FAILURES=$((FAILURES + 1))
      echo "FAIL $name"
      echo "     not true: $condition | rc=$RC | got: $OUT"
      return 0
    fi
  done
  echo "ok   $name"
}

new_kb clean
audit
check "audit: clean layout exits 0" \
  '$RC -eq 0' \
  '$OUT != *"MISSING METADATA"*' \
  '$OUT == *"Duplicate slugs (FAILS audit): 0"*' \
  '$OUT == *"Unfiled entries (warning only): 0"*' \
  '$OUT == *"Misfiled entries (warning only): 0"*'

new_kb duplicate
write_entry private/archive/rules/a.md feedback
write_entry private/archive/projects/demo/b.md project
# kb/archive is outside both stores.
write_entry archive/private/a.md project
audit
check "audit: duplicate slug fails" \
  '$RC -eq 1' \
  '$OUT == *"DUPLICATE SLUG: a (entries/rules/a.md, private/archive/rules/a.md)"*' \
  '$OUT == *"DUPLICATE SLUG: b (private/projects/demo/b.md, private/archive/projects/demo/b.md)"*' \
  '$OUT == *"Duplicate slugs (FAILS audit): 2"*'

new_kb unfiled
write_entry private/d.md feedback
audit
check "audit: unfiled warns" \
  '$RC -eq 0' \
  '$OUT == *"UNFILED: d.md [private]"*' \
  '$OUT == *"Unfiled entries (warning only): 1"*' \
  '$OUT != *"MISFILED:"*'

new_kb misfiled
write_entry private/projects/demo/e.md feedback
write_entry entries/rules/f.md project
audit
check "audit: misfiled warns" \
  '$RC -eq 0' \
  '$OUT == *"MISFILED: projects/demo/e.md [private]"*' \
  '$OUT == *"MISFILED: rules/f.md"*' \
  '$OUT == *"Misfiled entries (warning only): 2"*'

new_kb stale
write_entry private/projects/demo/g.md project "expires: 2000-01-01"
audit --apply
check "audit: --apply marks stale in a subfolder" \
  '$RC -eq 0' \
  '-f "$KB/private/projects/demo/g.md"' \
  '"$(grep "^status:" "$KB/private/projects/demo/g.md")" == "status: stale"'

echo ""
echo "$((TESTS - FAILURES))/$TESTS passed"
[[ $FAILURES -eq 0 ]]
