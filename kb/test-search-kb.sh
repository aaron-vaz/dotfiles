#!/usr/bin/env bash
# test-search-kb.sh — smoke tests for search-kb.sh.
# Copies the script into a temp KB with fixture entries/, private/ and archive/, so
# the real KB, its index files and its usage.log are never touched.
# Usage: bash test-search-kb.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# The script reads these from the environment; a shell that exports them would
# point the test at the real private store or usage log.
unset KB_PRIVATE_DIR KB_USAGE_LOG

command -v sqlite3 >/dev/null || { echo "sqlite3 is required" >&2; exit 1; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
KB="$WORK/kb"
mkdir -p "$KB/entries" "$KB/private" "$KB/archive/entries" "$KB/archive/private"
cp "$SCRIPT_DIR/search-kb.sh" "$KB/search-kb.sh"
export KB_USAGE_LOG="$WORK/usage.log"
SEARCH="$KB/search-kb.sh"

# write_entry DIR SLUG TYPE STATUS TAGS DESCRIPTION BODY
write_entry() {
  printf -- '---\nname: %s\ndescription: %s\ntype: %s\ndate: 2026-01-02\nproject: demo\ntags: [%s]\nstatus: %s\n---\n\n%s\n' \
    "$2" "$6" "$3" "$5" "$4" "$7" > "$KB/$1/$2.md"
}

write_entry entries alpha-testing-guide feedback active "testing, workflow" \
  "How to write fast unit tests." \
  "## Context
Writing unit tests for services keeps regressions out.

## Rules
Run the suite before every commit."
write_entry entries beta-deploy-pipeline project active "deploy" \
  "Deployment pipeline overview." \
  "## Steps
The kubernetes rollout waits for health checks."
write_entry entries retired-note project superseded "old" \
  "A superseded note about kubernetes." \
  "## Notes
Old material."
write_entry private gamma-signup-flow project active "workflow, auth" \
  "Signup flow notes." \
  "## Context
The confirmation email must be verified before first login."
write_entry archive/entries epsilon-archived-public project done "legacy" \
  "An archived public entry." \
  "## Notes
The zeppelin dirigible prototype was cancelled."
write_entry archive/private zeta-archived-private project done "infra" \
  "Archived private decision." \
  "## Decision
Fargate was chosen over bare instances."

# Some real private entries open with a banner line before the frontmatter.
{
  echo "<!-- PRIVATE KB ENTRY - do not paste into public or external content -->"
  cat "$KB/private/gamma-signup-flow.md"
} > "$KB/private/theta-banner-first.md"
sed -i.bak 's/^name: gamma-signup-flow/name: theta-banner-first/; s/^description: .*/description: Banner first entry./; s/must be verified/pelican banner words/' "$KB/private/theta-banner-first.md"
rm -f "$KB/private/theta-banner-first.md.bak"

FAILURES=0
TESTS=0

pass() { TESTS=$((TESTS + 1)); echo "ok   $1"; }
fail() { TESTS=$((TESTS + 1)); FAILURES=$((FAILURES + 1)); echo "FAIL $1"; echo "     $2"; }

# assert_contains NAME HAYSTACK NEEDLE
assert_contains() {
  if [[ "$2" == *"$3"* ]]; then pass "$1"; else fail "$1" "expected to contain: $3 | got: $2"; fi
}
# assert_not_contains NAME HAYSTACK NEEDLE
assert_not_contains() {
  if [[ "$2" != *"$3"* ]]; then pass "$1"; else fail "$1" "expected NOT to contain: $3 | got: $2"; fi
}
# assert_equals NAME EXPECTED ACTUAL
assert_equals() {
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1" "expected: $2 | got: $3"; fi
}
# First slug of a brief listing: the second " | "-separated field.
first_slug() { head -1 | awk -F' [|] ' '{ print $2 }'; }

# OR matching: one matching term is enough, the nonsense term is ignored.
out=$("$SEARCH" "kubernetes banana" --brief)
assert_contains "or: one of two terms matches" "$out" "beta-deploy-pipeline"
assert_equals "or: best match ranks first" "beta-deploy-pipeline" "$(echo "$out" | first_slug)"

# Stemming: "tests" in the body matches the query "test".
out=$("$SEARCH" "test" --brief)
assert_contains "stemming: test finds tests" "$out" "alpha-testing-guide"

# Name/description weigh more than body text, and slug words are searchable.
out=$("$SEARCH" "signup" --brief)
assert_equals "slug tokens are searchable" "gamma-signup-flow" "$(echo "$out" | first_slug)"

# --exact: literal AND, no stemming, no fallback listing.
out=$("$SEARCH" --exact "kubernetes banana" --brief 2>&1)
assert_equals "exact: all terms must match" "" "$out"
out=$("$SEARCH" --exact "kubernetes rollout" --brief)
assert_contains "exact: AND of present terms" "$out" "beta-deploy-pipeline"
out=$("$SEARCH" --exact "test" --brief --limit 1)
assert_contains "exact: --limit caps" "$out" "alpha-testing-guide"

# Frontmatter after a leading banner line is still parsed (fields feed the filters).
out=$("$SEARCH" "pelican" --only-private --type project --brief)
assert_contains "frontmatter after banner line" "$out" "| theta-banner-first | [workflow, auth] | Banner first entry."

# Archive: invisible without the flag, marked with it.
out=$("$SEARCH" "zeppelin" --brief 2>/dev/null)
assert_not_contains "archive: hidden by default" "$out" "epsilon-archived-public"
out=$("$SEARCH" "zeppelin" --include-archive --brief)
assert_contains "archive: found with flag" "$out" "epsilon-archived-public [archived]"
assert_equals "archive: status filter does not hide done entries" "epsilon-archived-public [archived]" "$(echo "$out" | first_slug)"
out=$("$SEARCH" "fargate" --include-archive --brief)
assert_equals "archive: private marker" "*" "$(echo "$out" | head -1 | cut -c1)"
assert_contains "archive: private row is tagged" "$out" "zeta-archived-private [archived]"
out=$("$SEARCH" "fargate" --include-archive --no-private --brief 2>/dev/null)
assert_not_contains "archive: --no-private hides archived private" "$out" "zeta-archived-private"
out=$("$SEARCH" "fargate" --include-archive --only-private --brief)
assert_contains "archive: --only-private keeps archived private" "$out" "zeta-archived-private"
out=$("$SEARCH" "fargate" --include-archive --full)
assert_contains "archive: --full prints the PRIVATE banner" "$out" "PRIVATE KB ENTRY"
assert_contains "archive: --full resolves the archive path" "$out" "Fargate was chosen"
out=$("$SEARCH" "fargate" --include-archive --section Decision)
assert_contains "archive: --section resolves the archive path" "$out" "=== zeta-archived-private ==="

# Fallback: stderr line, brief listing of every active entry, exit 0.
set +e
err=$("$SEARCH" "zzzqqq nonsense" --brief 2>&1 >/dev/null)
code=$?
set -e
assert_equals "fallback: exit 0" "0" "$code"
assert_equals "fallback: stderr line" 'no match for "zzzqqq nonsense" - listing all entries' "$err"
out=$("$SEARCH" "zzzqqq nonsense" --brief 2>/dev/null)
assert_equals "fallback: lists all active live entries" "4" "$(echo "$out" | wc -l | tr -d ' ')"
assert_not_contains "fallback: skips superseded entries" "$out" "retired-note"
out=$("$SEARCH" "zzzqqq nonsense" --full 2>/dev/null)
assert_not_contains "fallback: --full is forced to brief" "$out" "name: alpha-testing-guide"

# Weird input must not reach FTS5 as syntax.
set +e
out=$("$SEARCH" 'a-b "c" d:e * (f) AND NOT ^ x*' --brief 2>&1)
code=$?
set -e
assert_equals "weird input: exit 0" "0" "$code"
assert_not_contains "weird input: no sqlite error" "$out" "Error"
set +e
out=$("$SEARCH" '"' --brief 2>&1)
code=$?
set -e
assert_equals "token-less query: exit 0" "0" "$code"

# Filters still apply to ranked results.
out=$("$SEARCH" "context" --tag workflow --brief)
assert_contains "filter: --tag keeps tagged" "$out" "alpha-testing-guide"
assert_not_contains "filter: --tag drops untagged" "$out" "beta-deploy-pipeline"
out=$("$SEARCH" "context" --type feedback --brief)
assert_equals "filter: --type" "alpha-testing-guide" "$(echo "$out" | first_slug)"
assert_equals "filter: --type is exclusive" "1" "$(echo "$out" | wc -l | tr -d ' ')"
out=$("$SEARCH" "context" --only-private --brief)
assert_equals "filter: --only-private" "gamma-signup-flow" "$(echo "$out" | first_slug)"
out=$("$SEARCH" "context" --no-private --brief)
assert_not_contains "filter: --no-private" "$out" "gamma-signup-flow"
out=$("$SEARCH" "kubernetes" --brief)
assert_not_contains "filter: superseded hidden by default" "$out" "retired-note"
out=$("$SEARCH" "kubernetes" --status superseded --brief)
assert_equals "filter: --status" "retired-note" "$(echo "$out" | first_slug)"
out=$("$SEARCH" "context unit tests confirmation kubernetes" --limit 2 --brief)
assert_equals "limit: caps results" "2" "$(echo "$out" | wc -l | tr -d ' ')"
set +e
"$SEARCH" "x" --limit abc >/dev/null 2>&1
code=$?
set -e
assert_equals "limit: rejects non-numbers" "1" "$code"

# Private banner, section output and usage logging.
out=$("$SEARCH" "confirmation email" --full)
assert_contains "private --full: banner" "$out" "PRIVATE KB ENTRY"
assert_contains "private --full: content" "$out" "must be verified"
assert_equals "usage: --full logs the open" "1" "$(grep -c 'gamma-signup-flow	private' "$KB_USAGE_LOG")"
logged=$(wc -l < "$KB_USAGE_LOG" | tr -d ' ')
out=$("$SEARCH" "confirmation" --medium)
assert_contains "medium: headings" "$out" "  ## Context"
assert_equals "usage: --medium does not log" "$logged" "$(wc -l < "$KB_USAGE_LOG" | tr -d ' ')"
out=$("$SEARCH" "unit tests" --section Rules)
assert_contains "section: matching heading" "$out" "Run the suite before every commit."
assert_not_contains "section: other sections skipped" "$out" "keeps regressions out"

# Listing without a QUERY, tag listing and usage report still work.
out=$("$SEARCH" --brief --tag workflow)
assert_contains "listing: --tag without query" "$out" "alpha-testing-guide"
out=$("$SEARCH" --list-tags)
assert_contains "list-tags" "$out" "workflow"
out=$("$SEARCH" --usage)
assert_contains "usage report" "$out" "gamma-signup-flow"

# index.db follows the files: a new entry is found, a deleted one disappears.
write_entry entries eta-new-entry project active "new" "Fresh." "## Notes
The hippogriff stable."
out=$("$SEARCH" "hippogriff" --brief)
assert_contains "index: new file is picked up" "$out" "eta-new-entry"
rm "$KB/entries/eta-new-entry.md"
out=$("$SEARCH" "hippogriff" --brief 2>/dev/null)
assert_not_contains "index: deleted file disappears" "$out" "eta-new-entry"

echo ""
echo "$((TESTS - FAILURES))/$TESTS passed"
[[ "$FAILURES" -eq 0 ]]
