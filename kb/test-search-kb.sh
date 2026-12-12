#!/usr/bin/env bash
# test-search-kb.sh — smoke tests for search-kb.sh.
# Copies the script into a temp KB with fixture entries/ and private/, so
# the real KB, its index files and its usage.log are never touched.
# Usage: bash test-search-kb.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# The script reads these from the environment; a shell that exports them would
# point the test at the real private store or usage log.
unset KB_PRIVATE_DIR KB_USAGE_LOG KB_SEMANTIC_PYTHON
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL=/dev/null

command -v sqlite3 >/dev/null || { echo "sqlite3 is required" >&2; exit 1; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/home" "$WORK/tmp"
export HOME="$WORK/home" TMPDIR="$WORK/tmp" XDG_STATE_HOME="$WORK/home/state" GIT_CEILING_DIRECTORIES="$WORK"
KB="$WORK/kb"
mkdir -p "$KB/entries" "$KB/private"
cp "$SCRIPT_DIR/search-kb.sh" "$KB/search-kb.sh"
export KB_USAGE_LOG="$WORK/usage.log"
SEARCH="$KB/search-kb.sh"

# write_entry DIR SLUG TYPE STATUS TAGS DESCRIPTION BODY
# DIR may contain subfolders.
write_entry() {
  mkdir -p "$KB/$1"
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
write_entry entries/archive/projects/demo epsilon-archived-public project done "legacy" \
  "An archived public entry." \
  "## Notes
The zeppelin dirigible prototype was cancelled."
write_entry private/archive/projects/demo zeta-archived-private project done "infra" \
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

# Exact slug reads. Fixtures are added only now so the counts above stay valid.
# note-123 mentions note-12 so that ranking alone would return both.
write_entry entries note-12 project active "numbers" "Twelve." "## Notes
The narwhal ledger."
write_entry entries note-123 project active "numbers" "One two three, see note-12." "## Notes
Follows note-12."
out=$("$SEARCH" "note-12" --brief)
assert_equals "slug: --brief returns one entry" "1" "$(echo "$out" | wc -l | tr -d ' ')"
assert_equals "slug: -12 does not match -123" "note-12" "$(echo "$out" | first_slug)"
out=$("$SEARCH" "note-123" --brief)
assert_equals "slug: -123 reads itself only" "1" "$(echo "$out" | wc -l | tr -d ' ')"
assert_equals "slug: -123 slug" "note-123" "$(echo "$out" | first_slug)"
out=$("$SEARCH" "  note-12  " --full)
assert_equals "slug: --full prints one entry, query trimmed" "name: note-12" "$(echo "$out" | grep '^name:')"
out=$("$SEARCH" "note-12" --medium)
assert_equals "slug: --medium lists one entry" "1" "$(echo "$out" | grep -c ' | ')"
assert_contains "slug: --medium headings" "$out" "  ## Notes"
out=$("$SEARCH" "note-12" --section Notes)
assert_equals "slug: --section prints one entry" "=== note-12 ===" "$(echo "$out" | grep '^===')"
out=$("$SEARCH" --exact "note-12" --brief)
assert_equals "slug: --exact also reads the entry alone" "1" "$(echo "$out" | wc -l | tr -d ' ')"

# Anything short of the whole slug is an ordinary query.
out=$("$SEARCH" "note" --brief)
assert_contains "non-slug: prefix still ranks note-12" "$out" "| note-12 |"
assert_contains "non-slug: prefix still ranks note-123" "$out" "| note-123 |"
out=$("$SEARCH" "note-12 narwhal" --brief)
assert_contains "non-slug: extra word keeps ranked search" "$out" "note-123"
out=$("$SEARCH" "Note-12" --brief)
assert_contains "non-slug: slug match is case-sensitive" "$out" "note-123"

# A slug the filters exclude must not fall through to ranking or the fallback.
set +e
out=$("$SEARCH" "note-12" --type feedback --full 2>"$WORK/err")
code=$?
set -e
assert_equals "slug excluded: exit 0" "0" "$code"
assert_equals "slug excluded: empty stdout" "" "$out"
assert_equals "slug excluded: one stderr line" "1" "$(wc -l < "$WORK/err" | tr -d ' ')"
assert_contains "slug excluded: note names the slug" "$(cat "$WORK/err")" '"note-12" is an entry'
out=$("$SEARCH" "retired-note" 2>/dev/null)
assert_equals "slug excluded: by default status" "" "$out"
out=$("$SEARCH" "retired-note" --all)
assert_equals "slug excluded: --all reads it" "retired-note" "$(echo "$out" | first_slug)"
out=$("$SEARCH" "gamma-signup-flow" --no-private --full 2>/dev/null)
assert_equals "slug excluded: --no-private" "" "$out"

write_entry entries twin-slug project active "twin" "Public twin." "Public body."
write_entry private twin-slug project active "twin" "Private twin." "Private body."
out=$("$SEARCH" "twin-slug" --full)
assert_equals "slug in both stores: both returned" "2" "$(echo "$out" | grep -c '^name: twin-slug')"
assert_contains "slug in both stores: private banner" "$out" "PRIVATE KB ENTRY"

out=$("$SEARCH" "zeta-archived-private" --include-archive --full)
assert_contains "archived slug: read with flag" "$out" "Fargate was chosen"
assert_equals "archived slug: one entry" "1" "$(echo "$out" | grep -c '^name:')"
out=$("$SEARCH" "zeta-archived-private" --include-archive --brief)
assert_contains "archived slug: tagged" "$out" "zeta-archived-private [archived]"
out=$("$SEARCH" "zeta-archived-private" --brief 2>/dev/null)
assert_not_contains "archived slug: hidden without flag" "$out" "[archived]"

# Plans.
write_entry entries kappa-plan plan active "planning" "A plan." "## Steps
The axolotl migration."
out=$("$SEARCH" --brief)
assert_not_contains "plan: hidden from listing" "$out" "kappa-plan"
out=$("$SEARCH" "axolotl" --brief 2>/dev/null)
assert_not_contains "plan: hidden from search and fallback" "$out" "kappa-plan"
out=$("$SEARCH" --exact "axolotl" --brief)
assert_equals "plan: hidden from --exact" "" "$out"
out=$("$SEARCH" --usage)
assert_not_contains "plan: hidden from never-opened list" "$out" "kappa-plan"
out=$("$SEARCH" --brief --include-plans)
assert_contains "plan: listed with --include-plans" "$out" "kappa-plan"
out=$("$SEARCH" "axolotl" --include-plans --brief)
assert_equals "plan: found with --include-plans" "kappa-plan" "$(echo "$out" | first_slug)"
out=$("$SEARCH" "axolotl" --type plan --brief)
assert_equals "plan: found with --type plan" "kappa-plan" "$(echo "$out" | first_slug)"
out=$("$SEARCH" "kappa-plan" --full)
assert_contains "plan: exact slug reads it" "$out" "axolotl migration"

# Folder layout: rules/, projects/<name>/ and archive/ inside each store. Fixtures
# are added here so the counts above stay valid. Their text avoids the words that
# name the folders.
write_entry entries/rules delta-rule feedback active "layout" "A filed public rule." "## Context
The pangolin convention."
write_entry private/projects/demo eta-project-log project active "layout" "Demo log." "## Context
The quokka rollout."
write_entry private/archive/projects/demo theta-archived-log project done "layout" "Old demo log." "## Notes
The narwhal retrospective."
# None of these are entries.
write_entry private/sources iota-source project active "layout" "A source file." "The quokka transcript."
write_entry private/projects/demo/companion BRIEF project active "layout" "A companion file." "The quokka brief."
printf '# Store notes\n\nThe quokka conventions.\n' > "$KB/private/AGENTS.md"

banner="PRIVATE KB ENTRY"
slugs() { awk -F' [|] ' '{ print $2 }'; }

out=$("$SEARCH" --all --brief)
assert_contains "layout: rules entry listed with bare slug" "$out" "| delta-rule |"
assert_equals "layout: rules entry listed with bare slug (no paths)" "" "$(echo "$out" | slugs | grep / || true)"

out=$("$SEARCH" "eta-project-log" --full 2>&1)
assert_contains "layout: projects entry reads with --full (banner)" "$out" "$banner"
assert_contains "layout: projects entry reads with --full" "$out" "quokka"

out=$("$SEARCH" "quokka" --all --brief 2>&1)
assert_equals "layout: sources and companion folders are not corpus" "eta-project-log" "$(echo "$out" | slugs)"
out=$("$SEARCH" --all --brief)
assert_not_contains "layout: sources and companion folders are not corpus (sources)" "$out" "iota-source"
assert_not_contains "layout: sources and companion folders are not corpus (companion)" "$out" "BRIEF"
assert_not_contains "layout: sources and companion folders are not corpus (AGENTS)" "$out" "AGENTS"

out=$("$SEARCH" "eta-project-log" --section Context 2>&1)
assert_equals "layout: section mode in a subfolder" "=== eta-project-log ===" "$(echo "$out" | grep '^===')"

out=$("$SEARCH" "quokka" --medium 2>&1)
assert_contains "layout: medium mode in a subfolder" "$out" "size:"

out=$("$SEARCH" "quokka" --exact --all --brief 2>&1)
assert_equals "layout: exact mode body hit in a subfolder" "eta-project-log" "$(echo "$out" | slugs)"

out=$("$SEARCH" "narwhal" --brief 2>&1)
assert_not_contains "layout: store archive hidden by default" "$out" "theta-archived-log"
out=$("$SEARCH" "narwhal" --include-archive --brief 2>&1)
row=$(echo "$out" | grep -F 'theta-archived-log [archived]' || true)
assert_equals "layout: store archive hidden by default (listed with flag, private)" "*" "${row:0:1}"
out=$("$SEARCH" "theta-archived-log" --include-archive --full 2>&1)
assert_contains "layout: store archive hidden by default (read with flag)" "$out" "narwhal"

# kb/archive/ is outside both stores.
write_entry archive/entries kappa-outside-public project done "layout" "Outside the stores." "## Notes
The axolotl record."
write_entry archive/private lambda-outside-private project done "layout" "Outside the stores." "## Notes
The axolotl record."
out=$("$SEARCH" "axolotl" --include-archive --all --brief 2>&1 || true)
assert_not_contains "layout: kb/archive is ignored" "$out" "-outside-"

# alpha-testing-guide has a "## Rules" heading, so it is the one real hit.
out=$("$SEARCH" "rules" --exact --all --brief 2>&1)
assert_equals "layout: folder names do not match" "alpha-testing-guide" "$(echo "$out" | slugs)"
out=$("$SEARCH" "projects" --exact --all --brief 2>&1)
assert_equals "layout: folder names do not match (projects)" "" "$out"

# The searches before each move build both indexes, so only the folder mtimes can
# tell that anything changed: mv keeps file mtimes and the entry count.
"$SEARCH" "quokka" --brief >/dev/null
mv "$KB/private/projects/demo" "$KB/private/projects/demo2"
out=$("$SEARCH" "eta-project-log" --full 2>&1)
assert_contains "layout: folder rename without rebuild" "$out" "quokka"
out=$("$SEARCH" "quokka" --brief 2>&1)
assert_equals "layout: folder rename without rebuild (ranked)" "eta-project-log" "$(echo "$out" | slugs)"
# A brief line prints without the file; the size line needs the path to resolve.
out=$("$SEARCH" "quokka" --medium 2>&1)
assert_contains "layout: folder rename without rebuild (ranked, file read)" "$out" "size:"
mv "$KB/private/projects/demo2" "$KB/private/projects/demo"

mkdir -p "$KB/private/rules"
"$SEARCH" "quokka" --brief >/dev/null
mv "$KB/private/projects/demo/eta-project-log.md" "$KB/private/rules/"
out=$("$SEARCH" "eta-project-log" --full 2>&1)
assert_contains "layout: move without rebuild" "$out" "quokka"
out=$("$SEARCH" "quokka" --brief 2>&1)
assert_equals "layout: move without rebuild (ranked)" "eta-project-log" "$(echo "$out" | slugs)"
out=$("$SEARCH" "quokka" --medium 2>&1)
assert_contains "layout: move without rebuild (ranked, file read)" "$out" "size:"
mv "$KB/private/rules/eta-project-log.md" "$KB/private/projects/demo/"

# A move while a rebuild is running: the awk on PATH moves MOVE_FROM when the build
# hands it the file MOVE_ON, after the listing and before the index is written.
mkdir -p "$WORK/shim"
printf '#!/bin/sh\ncase "$*" in *"$MOVE_ON"*) [ -e "$MOVE_FROM" ] && mv "$MOVE_FROM" "$MOVE_TO" ;; esac\nexec %s "$@"\n' \
  "$(command -v awk)" > "$WORK/shim/awk"
chmod +x "$WORK/shim/awk"
from="$KB/private/gamma-signup-flow.md"
to="$KB/private/rules/gamma-signup-flow.md"
# move_during FILE ARGS... -> search with the move armed on FILE.
move_during() {
  local on="$1"
  shift
  MOVE_ON="$on" MOVE_FROM="$from" MOVE_TO="$to" PATH="$WORK/shim:$PATH" "$SEARCH" "$@" >/dev/null 2>&1
}

# eta-project-log is the last file index.tsv reads.
rm "$KB/index.tsv"
move_during eta-project-log.md --brief
assert_equals "layout: move during rebuild (tsv, moved)" "" "$(ls "$from" 2>/dev/null || true)"
out=$("$SEARCH" "gamma-signup-flow" --full 2>&1)
assert_contains "layout: move during rebuild (tsv)" "$out" "must be verified"
mv "$to" "$from"

# zeta-archived-private is the last file index.db reads.
"$SEARCH" --brief >/dev/null
rm "$KB/index.db"
move_during zeta-archived-private.md "confirmation" --brief
assert_equals "layout: move during rebuild (db, moved)" "" "$(ls "$from" 2>/dev/null || true)"
out=$("$SEARCH" "confirmation" --full 2>&1)
assert_contains "layout: move during rebuild (db)" "$out" "must be verified"
mv "$to" "$from"

# An index from before the path column: same columns and rows, basenames only.
"$SEARCH" --brief >/dev/null
awk -F'\t' 'BEGIN { OFS = "\t" } NR == 1 { $8 = "file" } NR > 1 { sub(/.*\//, "", $8) } { print }' \
  "$KB/index.tsv" > "$WORK/old.tsv"
mv "$WORK/old.tsv" "$KB/index.tsv"
touch "$KB/index.tsv"
"$SEARCH" --all --brief >/dev/null
assert_equals "layout: old tsv header rebuilds" "$(printf 'path\tvisibility')" "$(head -1 "$KB/index.tsv" | cut -f8,9)"
out=$("$SEARCH" "eta-project-log" --full 2>&1)
assert_contains "layout: old tsv header rebuilds (read)" "$out" "quokka"

"$SEARCH" "narwhal" --include-archive --brief >/dev/null
sqlite3 -batch -init /dev/null "$KB/index.db" "PRAGMA user_version=1;"
"$SEARCH" "narwhal" --include-archive --brief >/dev/null
assert_equals "layout: old db schema rebuilds" "2" \
  "$(sqlite3 -batch -init /dev/null "$KB/index.db" "PRAGMA user_version;")"

# Semantic delegation. The stub stands in for the venv python and echoes its argv;
# kb_semantic.py only has to exist.
STUB="$WORK/stub-python"
printf '#!/bin/sh\nprintf "%%s\\n" "$@"\necho stub-stderr >&2\nexit 7\n' > "$STUB"
chmod +x "$STUB"
: > "$KB/kb_semantic.py"
KB_REAL="$(cd "$KB" && pwd)"
# argv ARGS... -> the stub's argv joined with spaces.
argv() { KB_SEMANTIC_PYTHON="$STUB" "$SEARCH" "$@" 2>/dev/null | tr '\n' ' '; }
base="$KB_REAL/kb_semantic.py search --kb-root $KB_REAL --private-dir $KB_REAL/private --mode"

assert_equals "delegate: semantic defaults" "$base semantic --status active -- two words " "$(argv --semantic two words)"
assert_equals "delegate: every flag" \
  "$base hybrid --json --limit 3 --tag t --type ty --project p --all --visibility public --include-plans --include-archive -- q " \
  "$(argv q --include-archive --include-plans --no-private --all --project p --type ty --tag t --limit 3 --json --hybrid)"
assert_contains "delegate: --status and --only-private" "$(argv --semantic q --status "done" --only-private)" \
  "--status done --visibility private -- q"
assert_equals "delegate: rebuild" \
  "$KB_REAL/kb_semantic.py rebuild --kb-root $KB_REAL --private-dir $KB_REAL/private " "$(argv --rebuild-semantic)"
assert_contains "delegate: slug query still goes to the backend" "$(argv --semantic note-12)" "-- note-12"
set +e
KB_SEMANTIC_PYTHON="$STUB" "$SEARCH" --semantic q >/dev/null 2>"$WORK/err"
code=$?
set -e
assert_equals "delegate: exit code passes through" "7" "$code"
assert_equals "delegate: stderr passes through" "stub-stderr" "$(cat "$WORK/err")"

# missing NAME PYTHON: exit 3, setup hint, and no keyword results on stdout.
missing() {
  set +e
  out=$(KB_SEMANTIC_PYTHON="$2" "$SEARCH" --semantic "kubernetes" 2>"$WORK/err")
  code=$?
  set -e
  assert_equals "$1: exit 3" "3" "$code"
  assert_equals "$1: no keyword output" "" "$out"
  assert_contains "$1: names the setup script" "$(cat "$WORK/err")" "kb/setup-semantic.sh"
}
missing "no python" "$WORK/nope"
missing "default python under empty HOME" ""
: > "$WORK/noexec"
missing "python not executable" "$WORK/noexec"
rm "$KB/kb_semantic.py"
missing "no kb_semantic.py" "$STUB"
: > "$KB/kb_semantic.py"

# rejects NAME ARGS...
rejects() {
  local name="$1"
  shift
  set +e
  out=$(KB_SEMANTIC_PYTHON="$STUB" "$SEARCH" "$@" 2>/dev/null)
  code=$?
  set -e
  assert_equals "invalid: $name exits 2" "2" "$code"
  assert_equals "invalid: $name prints nothing" "" "$out"
}
rejects "--semantic --full" --semantic q --full
rejects "--semantic --medium" --semantic q --medium
rejects "--hybrid --section" --hybrid q --section Notes
rejects "--hybrid --exact" --hybrid q --exact
rejects "--semantic --hybrid" --semantic --hybrid q
rejects "--semantic without QUERY" --semantic
rejects "--json alone" q --json
rejects "--rebuild-semantic with QUERY" --rebuild-semantic q
set +e
err=$("$SEARCH" q --json 2>&1)
set -e
assert_equals "invalid: --json message" "--json needs --semantic or --hybrid" "$err"

echo ""
echo "$((TESTS - FAILURES))/$TESTS passed"
[[ "$FAILURES" -eq 0 ]]
