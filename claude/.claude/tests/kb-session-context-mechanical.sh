#!/usr/bin/env bash
# Mechanical tests for kb-session-context.sh (SessionStart) and kb/kb_context.py.
# Fully isolated: HOME, TMPDIR, KB_ROOT and git config live in a temp dir with a
# synthetic KB; the real search-kb.sh, kbentry.py and kb_context.py are symlinked
# into it. Stdlib Python only. KB_HOOK_PYTHON selects the interpreter.
set -uo pipefail
PASS=0; FAIL=0
ok()  { echo "PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }

# Resolved before HOME moves. ~/.claude/tests is a symlink into the repo, so only
# the physical path leads to the repo's kb/.
SELF_DIR="$(cd -P "$(dirname "$0")" && pwd)"
HOOKS_DIR="${CLAUDE_HOOKS_DIR:-$SELF_DIR/../hooks}"
HOOK="$(cd "$HOOKS_DIR" && pwd)/kb-session-context.sh"
REPO_KB="$(cd "$SELF_DIR/../../../kb" && pwd)"
PY="${KB_HOOK_PYTHON:-$(command -v python3)}"
# A version-manager shim would stop resolving once HOME is replaced.
PY="$("$PY" -c 'import sys; print(sys.executable)')"

TMPROOT="$(cd "$(mktemp -d)" && pwd -P)"
cleanup() { rm -rf "$TMPROOT"; }
trap cleanup EXIT

export HOME="$TMPROOT/home" TMPDIR="$TMPROOT/tmp"
mkdir -p "$HOME" "$TMPDIR"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR KB_PRIVATE_DIR KB_USAGE_LOG KB_CONTEXT_BUDGET KB_NAV_BUDGET KB_HOOK_TIMEOUT KB_HOOK_DEADLINE KB_CONTEXT_TEST_FAIL_NAV
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$TMPROOT"
export KB_HOOK_PYTHON="$PY" PYTHONDONTWRITEBYTECODE=1

HEADER_PRE="## KB entries possibly relevant to repo '"
HEADER_POST="' — ask the user which (if any) to load in full via search-kb.sh --full, do not dump all of them:"
MAND="## Mandatory KB rules (critical: true)"
NAV="## KB navigation for 'demo'"

new_kb() {
  export KB_ROOT="$TMPROOT/$1"
  mkdir -p "$KB_ROOT/entries" "$KB_ROOT/private" "$KB_ROOT/archive/entries" "$KB_ROOT/archive/private"
  mkdir -p "$KB_ROOT/entries/rules" "$KB_ROOT/private/projects/demo" "$KB_ROOT/private/archive/rules"
  local f
  for f in search-kb.sh kbentry.py kb_context.py audit-kb.sh; do ln -s "$REPO_KB/$f" "$KB_ROOT/$f"; done
}

# entry <store/slug> <type> <status> [extra frontmatter lines...]; body from $BODY
entry() {
  local path="$KB_ROOT/$1.md" type="$2" status="$3" slug="${1##*/}" line
  shift 3
  {
    echo "---"
    echo "name: $slug"
    echo "description: desc of $slug"
    echo "type: $type"
    echo "status: $status"
    for line in "$@"; do echo "$line"; done
    echo "---"
    echo ""
    printf '%s\n' "${BODY:-text}"
  } > "$path"
}

run_in() { (cd "$1" && /bin/bash "$HOOK" </dev/null); }
ctx() { "$PY" -B "$KB_ROOT/kb_context.py" startup --kb-root "$KB_ROOT" --project="${1:-demo}"; }
chars() { "$PY" -c 'import sys; print(len(sys.stdin.buffer.read().decode("utf-8")))'; }
nav_part() { printf '%s\n' "$1" | awk '/^## KB navigation/{on=1} on'; }
count() { printf '%s\n' "$1" | grep -c -- "$2"; }
# Slugs of the navigation lines, space separated, in output order.
nav_slugs() { nav_part "$1" | awk '/^- /{printf "%s ", $2}'; }

REPO="$TMPROOT/work/demo"
mkdir -p "$REPO/sub/deeper"
git -C "$REPO" init -q
git -C "$REPO" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$REPO" worktree add -q "$TMPROOT/work/other-name" -b wt >/dev/null 2>&1
mkdir -p "$TMPROOT/plain/demo" "$TMPROOT/work/bare.git"
git -C "$TMPROOT/work/bare.git" init -q --bare

echo "=== T1: header byte for byte, 8-line cap ==="
new_kb kb1
for i in 01 02 03 04 05 06 07 08 09 10; do entry "entries/2026-01-$i-e$i" project active "project: demo" "date: 2026-01-$i"; done
OUT="$(run_in "$REPO")"; RC=$?
[[ $RC -eq 0 ]] && ok "T1a: exit 0" || bad "T1a: rc=$RC"
[[ "$(printf '%s\n' "$OUT" | head -1)" == "${HEADER_PRE}demo${HEADER_POST}" ]] && ok "T1b: header exact" || bad "T1b: $(printf '%s\n' "$OUT" | head -1)"
A_LINES="$(printf '%s\n' "$OUT" | awk 'NR>1 && /^$/{exit} NR>1' | wc -l | tr -d ' ')"
[[ "$A_LINES" == 8 ]] && ok "T1c: exactly 8 brief lines" || bad "T1c: $A_LINES"
EXPECT="$("$KB_ROOT/search-kb.sh" --project demo --brief | head -8)"
[[ "$OUT" == "${HEADER_PRE}demo${HEADER_POST}"$'\n'"$EXPECT"$'\n\n'"$NAV"* ]] && ok "T1d: brief lines are search-kb's, navigation follows" || bad "T1d: $OUT"

echo "=== T2: project resolution ==="
for dir in "$REPO" "$REPO/sub/deeper" "$TMPROOT/work/other-name" "$TMPROOT/plain/demo"; do
  OUT="$(run_in "$dir")"
  [[ "$OUT" == "${HEADER_PRE}demo${HEADER_POST}"* && "$OUT" == *"$NAV"* ]] && ok "T2: demo from ${dir#$TMPROOT/}" || bad "T2: ${dir#$TMPROOT/}: $OUT"
done
entry entries/bare-note project active "project: bare"
OUT="$(run_in "$TMPROOT/work/bare.git")"
[[ "$OUT" == "${HEADER_PRE}bare${HEADER_POST}"* ]] && ok "T2: bare name.git -> name" || bad "T2: bare: $OUT"
OUT="$(printf '{"cwd":"%s"}' "$REPO/sub" | (cd "$TMPDIR" && /bin/bash "$HOOK"))"
[[ "$OUT" == "${HEADER_PRE}demo${HEADER_POST}"* ]] && ok "T2: stdin cwd wins over PWD" || bad "T2: stdin cwd: $OUT"
OUT="$(cd "$REPO" && echo 'not json' | GIT_DIR="$TMPROOT/work/bare.git" /bin/bash "$HOOK")"
[[ "$OUT" == "${HEADER_PRE}demo${HEADER_POST}"* ]] && ok "T2: bad stdin and inherited GIT_DIR ignored" || bad "T2: GIT_DIR: $OUT"

echo "=== T3: mandatory entries ==="
new_kb kb3
LONG="$(printf 'x%.0s' $(seq 1 200))"
for i in 1 2 3 4 5; do
  entry "entries/crit-$i" feedback active "critical: true"
  sed -i.bak "s/^description: .*/description: $LONG/" "$KB_ROOT/entries/crit-$i.md" && rm "$KB_ROOT/entries/crit-$i.md.bak"
done
entry private/crit-private reference active "critical: true" "project: demo"
entry entries/crit-elsewhere feedback active "critical: true" "project: elsewhere"
entry entries/crit-stale feedback stale "critical: true"
entry archive/entries/crit-archived feedback active "critical: true"
entry entries/crit-false feedback active "critical: false"
entry entries/nav-one project active "project: demo"
for budget in 6000 300 0; do
  OUT="$(KB_CONTEXT_BUDGET=$budget ctx)"
  N="$(count "$OUT" '(full: ')"
  [[ "$N" == 6 ]] && ok "T3a: all 6 mandatory printed (budget $budget)" || bad "T3a: budget $budget: $N"
done
OUT="$(KB_CONTEXT_BUDGET=300 ctx)"
[[ "$(printf '%s\n' "$OUT" | chars)" -gt 300 && "$OUT" != *"KB navigation"* ]] && ok "T3b: over budget: nav omitted" || bad "T3b: $OUT"
ERR="$(KB_CONTEXT_BUDGET=300 ctx 2>&1 >/dev/null)"
[[ -z "$ERR" ]] && ok "T3c: no stderr noise" || bad "T3c: $ERR"
OUT="$(ctx)"
[[ "$OUT" == "$MAND"* && "$OUT" == *"- crit-private: desc of crit-private (full: ~/.agents/kb/search-kb.sh crit-private --full)"* ]] \
  && ok "T3d: header and line format" || bad "T3d: $OUT"
[[ "$OUT" != *crit-elsewhere* && "$OUT" != *crit-stale* && "$OUT" != *crit-archived* && "$OUT" != *crit-false* ]] \
  && ok "T3e: other project, non-active, archived, false excluded" || bad "T3e: $OUT"
OUT="$(ctx elsewhere)"
[[ "$OUT" == *crit-elsewhere* && "$OUT" != *crit-private* ]] && ok "T3f: project-scoped rule follows its project" || bad "T3f: $OUT"
OUT="$(run_in "$REPO")"
[[ "$(count "$OUT" '(full: ')" == 6 ]] && ok "T3g: hook passes mandatory block through" || bad "T3g: $OUT"

echo "=== T4: navigation filters and format ==="
new_kb kb4
BODY=$'## Context\ntext\n```\n## fenced\n```\n### deep\n## Fix\n## Third' entry entries/with-headings knowledge active "project: demo"
entry private/by-tag reference active 'tags: ["demo", other]'
entry entries/substring-tag project active "tags: [demo-extra, notdemo]"
entry entries/other-project project active "project: demo2"
entry entries/a-plan plan active "project: demo"
entry entries/a-feedback feedback active "project: demo"
entry entries/a-stale project stale "project: demo"
entry archive/entries/an-archived project active "project: demo"
printf 'no frontmatter\n' > "$KB_ROOT/entries/broken.md"
OUT="$(ctx 2>&1)"
[[ "$OUT" == "$NAV (read a section: ~/.agents/kb/search-kb.sh <slug> --section <heading>)"* ]] && ok "T4a: nav header only, broken entry silent" || bad "T4a: $OUT"
[[ "$(nav_slugs "$OUT")" == "by-tag with-headings " ]] && ok "T4b: only exact tag / project matches of allowed types" || bad "T4b: $(nav_slugs "$OUT")"
[[ "$OUT" == *"- with-headings — ## Context; ## Fix"$'\n'* || "$OUT" == *"- with-headings — ## Context; ## Fix" ]] \
  && ok "T4c: two level-2 headings outside fences" || bad "T4c: $OUT"
[[ "$OUT" == *"- by-tag"$'\n'* && "$OUT" != *"desc of"* ]] && ok "T4d: bare slug without headings, no descriptions" || bad "T4d: $OUT"
OUT="$(ctx nothing-matches)"
[[ -z "$OUT" ]] && ok "T4e: nothing matches: empty" || bad "T4e: $OUT"
mkdir -p "$TMPROOT/plain/nothing-matches"
OUT="$(run_in "$TMPROOT/plain/nothing-matches")"; RC=$?
[[ $RC -eq 0 && -z "$OUT" ]] && ok "T4f: hook prints nothing at all" || bad "T4f: rc=$RC $OUT"

echo "=== T5: ordering ==="
new_kb kb5
entry entries/zz-undated project active "project: demo"
entry entries/aa-undated project active "project: demo"
entry entries/2026-03-01-slugdate project active "project: demo"
entry entries/b-tie project active "project: demo" "date: 2026-02-01"
entry private/a-tie project active "project: demo" "date: 2026-02-01"
entry entries/2020-01-01-datefield-wins project active "project: demo" "date: 2026-04-01"
touch "$KB_ROOT/entries/zz-undated.md"
WANT="2020-01-01-datefield-wins 2026-03-01-slugdate a-tie b-tie aa-undated zz-undated "
GOT="$(nav_slugs "$(ctx)")"
[[ "$GOT" == "$WANT" ]] && ok "T5: date, slug prefix, slug tiebreak, undated last" || bad "T5: $GOT"

echo "=== T6: budgets ==="
new_kb kb6
for i in $(seq 10 69); do BODY=$'## Some reasonably long heading here\n## Another heading' entry "entries/note-$i" project active "project: demo"; done
FULL_LINE="^- note-[0-9]* — ## Some reasonably long heading here; ## Another heading$"
check_nav() {  # label output cap
  local len lines whole
  len="$(printf '%s\n' "$2" | chars)"
  lines="$(count "$2" '^- ')"; whole="$(count "$2" "$FULL_LINE")"
  # One more line (they are equal length) must not have fitted.
  local one
  one="$(printf '%s\n' "$2" | grep -m1 '^- ' | chars)"
  [[ $len -le $3 && $((len + one)) -gt $3 && $lines -gt 0 && $lines == "$whole" ]] \
    && ok "$1: $len <= $3, $lines whole lines, full" || bad "$1: len=$len cap=$3 lines=$lines whole=$whole"
}
check_nav "T6a default" "$(ctx)" 1200
check_nav "T6b KB_NAV_BUDGET" "$(KB_NAV_BUDGET=500 ctx)" 500
check_nav "T6c combined caps nav" "$(KB_CONTEXT_BUDGET=700 ctx)" 700
check_nav "T6d invalid values use defaults" "$(KB_NAV_BUDGET=-5 KB_CONTEXT_BUDGET=lots ctx)" 1200
[[ -z "$(KB_NAV_BUDGET=100 ctx)" ]] && ok "T6e: no header when no line fits" || bad "T6e: $(KB_NAV_BUDGET=100 ctx)"
entry entries/crit-small feedback active "critical: true"
OUT="$(KB_CONTEXT_BUDGET=800 ctx)"
LEN="$(printf '%s\n' "$OUT" | chars)"
[[ $LEN -le 800 && "$OUT" == "$MAND"* && "$OUT" == *$'\n\n'"$NAV"* ]] && ok "T6f: mandatory + separator + nav = $LEN <= 800" || bad "T6f: $LEN $OUT"
# $(ctx) strips the final newline, which chars sees again through printf.
EXACT="$LEN"
[[ "$(KB_CONTEXT_BUDGET=$EXACT ctx)" == "$OUT" && "$(KB_CONTEXT_BUDGET=$((EXACT - 1)) ctx)" != "$OUT" ]] \
  && ok "T6g: the separator and newlines are counted exactly" || bad "T6g: boundary at $EXACT"

echo "=== T7: failures leave Part A standing ==="
new_kb kb7
entry entries/crit feedback active "critical: true" "project: demo"
PART_A="${HEADER_PRE}demo${HEADER_POST}"$'\n'"$("$KB_ROOT/search-kb.sh" --project demo --brief)"
OUT="$(KB_HOOK_PYTHON=/nonexistent run_in "$REPO" 2>&1)"; RC=$?
[[ $RC -eq 0 && "$OUT" == "$PART_A" ]] && ok "T7a: no python" || bad "T7a: rc=$RC $OUT"
rm "$KB_ROOT/kb_context.py"
OUT="$(run_in "$REPO" 2>&1)"; RC=$?
[[ $RC -eq 0 && "$OUT" == "$PART_A" ]] && ok "T7b: kb_context.py absent" || bad "T7b: rc=$RC $OUT"
printf 'print("partial", flush=True)\nraise RuntimeError("boom")\n' > "$KB_ROOT/kb_context.py"
OUT="$(run_in "$REPO" 2>&1)"; RC=$?
[[ $RC -eq 0 && "$OUT" == "$PART_A" ]] && ok "T7c: kb_context.py raising, partial output dropped" || bad "T7c: rc=$RC $OUT"
printf 'import time\ntime.sleep(30)\n' > "$KB_ROOT/kb_context.py"
START=$SECONDS
OUT="$(KB_HOOK_TIMEOUT=1 run_in "$REPO" 2>&1)"; RC=$?
[[ $RC -eq 0 && "$OUT" == "$PART_A" && $((SECONDS - START)) -lt 10 ]] && ok "T7d: hang is killed" || bad "T7d: rc=$RC t=$((SECONDS - START)) $OUT"
# A fast run must not wait for the watchdog's sleep.
echo 'print("extra")' > "$KB_ROOT/kb_context.py"
START=$SECONDS
OUT="$(KB_HOOK_TIMEOUT=20 run_in "$REPO")"
[[ "$OUT" == *extra && $((SECONDS - START)) -lt 10 ]] && ok "T7e: watchdog does not delay a fast run" || bad "T7e: t=$((SECONDS - START)) $OUT"

echo "=== T8: audit ==="
new_kb kb8
entry entries/crit-global feedback active "critical: true" "tags: [x]"
entry private/crit-proj feedback active "critical: true" "project: hidden-proj" "tags: [x]"
OUT="$("$PY" -B "$KB_ROOT/kb_context.py" audit --kb-root "$KB_ROOT")"; RC=$?
[[ $RC -eq 0 && -z "$OUT" ]] && ok "T8a: within budget is silent" || bad "T8a: rc=$RC $OUT"
OUT="$(KB_CONTEXT_BUDGET=50 "$PY" -B "$KB_ROOT/kb_context.py" audit --kb-root "$KB_ROOT")"; RC=$?
SIZE="$(KB_CONTEXT_BUDGET=50 ctx hidden-proj | chars)"
# startup writes the block with its trailing newline, so the sizes must agree.
[[ $RC -eq 0 && "$OUT" == *"WARN: mandatory KB context $SIZE chars exceeds budget 50 (project: hidden-proj)"* && "$OUT" == *"(project: global)"* ]] \
  && ok "T8b: warns per project and global with startup's size" || bad "T8b: rc=$RC size=$SIZE $OUT"
entry entries/crit-bad feedback active "critical: yes" "tags: [x]"
entry entries/crit-quoted feedback active 'critical: "true"' "tags: [x]"
OUT="$(KB_CONTEXT_BUDGET=50 /bin/bash "$KB_ROOT/audit-kb.sh" 2>&1)"; RC=$?
[[ $RC -eq 0 && "$OUT" == *"INVALID CRITICAL: crit-bad.md"* && "$(count "$OUT" 'INVALID CRITICAL:')" == 1 ]] \
  && ok "T8c: audit flags only the invalid value, exit unchanged" || bad "T8c: rc=$RC $OUT"
[[ "$OUT" == *"WARN: mandatory KB context"* && "$OUT" == *"over budget (warning only): 2"* ]] && ok "T8d: audit shows budget warnings" || bad "T8d: $OUT"
OUT="$(KB_CONTEXT_BUDGET=50 /bin/bash "$KB_ROOT/audit-kb.sh" --no-private 2>&1)"
[[ "$OUT" == *"(project: global)"* && "$OUT" != *hidden-proj* ]] && ok "T8e: --no-private hides private projects" || bad "T8e: $OUT"
OUT="$(KB_HOOK_PYTHON=/nonexistent /bin/bash "$KB_ROOT/audit-kb.sh" 2>&1)"; RC=$?
[[ $RC -eq 0 && "$OUT" == *"=== Summary ==="* && "$OUT" != *"mandatory KB context"* ]] && ok "T8f: audit works without python" || bad "T8f: rc=$RC $OUT"

echo "=== T9: KB_PRIVATE_DIR replaces the default private store ==="
new_kb kb9
mkdir -p "$TMPROOT/alt-priv"
entry private/crit-default feedback active "critical: true"
entry ../alt-priv/crit-alt feedback active "critical: true"
entry ../alt-priv/crit-alt-proj feedback active "critical: true" "project: alt-proj"
OUT="$(KB_PRIVATE_DIR="$TMPROOT/alt-priv" ctx)"
[[ "$OUT" == *"- crit-alt:"* && "$OUT" != *crit-default* ]] && ok "T9a: startup reads the override only" || bad "T9a: $OUT"
OUT="$(KB_PRIVATE_DIR="$TMPROOT/alt-priv" run_in "$REPO")"; RC=$?
[[ $RC -eq 0 && "$OUT" == *"- crit-alt:"* && "$OUT" != *crit-default* ]] && ok "T9b: hook passes the override through" || bad "T9b: rc=$RC $OUT"
OUT="$(KB_PRIVATE_DIR="" ctx)"
[[ "$OUT" == *crit-default* && "$OUT" != *crit-alt* ]] && ok "T9c: empty value means default" || bad "T9c: $OUT"
OUT="$(KB_PRIVATE_DIR="$TMPROOT/alt-priv" KB_CONTEXT_BUDGET=50 "$PY" -B "$KB_ROOT/kb_context.py" audit --kb-root "$KB_ROOT")"; RC=$?
[[ $RC -eq 0 && "$OUT" == *"(project: alt-proj)"* ]] && ok "T9d: audit honours the override" || bad "T9d: rc=$RC $OUT"
OUT="$(KB_PRIVATE_DIR="$TMPROOT/alt-priv" KB_CONTEXT_BUDGET=50 "$PY" -B "$KB_ROOT/kb_context.py" audit --kb-root "$KB_ROOT" --private-dir "$KB_ROOT/private")"
[[ "$OUT" == *"(project: global)"* && "$OUT" != *alt-proj* ]] && ok "T9e: --private-dir beats the environment" || bad "T9e: $OUT"

echo "=== T10: navigation failures leave mandatory rules standing ==="
new_kb kb10
entry entries/crit feedback active "critical: true"
entry entries/nav-bad project active "project: demo" "date: 2026-02-01"
entry entries/nav-good project active "project: demo" "date: 2026-01-01"
[[ "$(ctx)" == *"$NAV"* ]] && ok "T10a: navigation present without the fault" || bad "T10a: $(ctx)"
OUT="$(KB_CONTEXT_TEST_FAIL_NAV=1 ctx 2>"$TMPDIR/nav.err")"; RC=$?
[[ $RC -eq 0 && "$OUT" == "$MAND"* && "$OUT" != *"KB navigation"* && ! -s "$TMPDIR/nav.err" ]] \
  && ok "T10b: mandatory only, exit 0, quiet" || bad "T10b: rc=$RC $OUT $(cat "$TMPDIR/nav.err")"
[[ "$OUT" == "$(KB_NAV_BUDGET=0 ctx)" ]] && ok "T10c: same output as no navigation" || bad "T10c: $OUT"
OUT="$(KB_CONTEXT_TEST_FAIL_NAV=1 run_in "$REPO")"; RC=$?
[[ $RC -eq 0 && "$OUT" == *"$MAND"* && "$OUT" == *"- crit: desc of crit"* && "$OUT" != *"KB navigation"* ]] \
  && ok "T10d: hook keeps mandatory rules" || bad "T10d: rc=$RC $OUT"
OUT="$("$PY" -B - "$KB_ROOT" <<'PYEOF'
import sys
sys.path.insert(0, sys.argv[1])
import kb_context
real = kb_context.nav_line

def nav_line(entry):
    if entry.slug == "nav-bad":
        raise ValueError("boom")
    return real(entry)

kb_context.nav_line = nav_line
sys.stdout.write(kb_context.startup(sys.argv[1], "demo"))
PYEOF
)"; RC=$?
[[ $RC -eq 0 && "$OUT" == "$MAND"* && "$(nav_slugs "$OUT")" == "nav-good " ]] \
  && ok "T10e: a failing entry costs only its own line" || bad "T10e: rc=$RC $OUT"
OUT="$("$PY" -B - "$KB_ROOT" <<'PYEOF'
import sys
sys.path.insert(0, sys.argv[1])
import kb_context
real = kb_context.kbentry.Entry.project

def project(entry):
    if entry.slug == "nav-bad":
        raise ValueError("boom")
    return real.fget(entry)

kb_context.kbentry.Entry.project = property(project)
sys.stdout.write(kb_context.startup(sys.argv[1], "demo"))
PYEOF
)"; RC=$?
[[ $RC -eq 0 && "$OUT" == "$MAND"* && "$(nav_slugs "$OUT")" == "nav-good " ]] \
  && ok "T10f: an entry failing selection is skipped" || bad "T10f: rc=$RC $OUT"

echo "=== T11: a hanging navigation call leaves mandatory rules standing ==="
new_kb kb11
entry entries/crit feedback active "critical: true"
entry entries/nav-note project active "project: demo"
# The real module, except that building navigation never returns.
rm "$KB_ROOT/kb_context.py"
cat > "$KB_ROOT/kb_context.py" <<PYEOF
import importlib.util
import sys
import time

spec = importlib.util.spec_from_file_location("real_kb_context", "$REPO_KB/kb_context.py")
real = importlib.util.module_from_spec(spec)
spec.loader.exec_module(real)
real.nav_block = lambda *args: time.sleep(30)
sys.exit(real.main())
PYEOF
PART_A="${HEADER_PRE}demo${HEADER_POST}"$'\n'"$("$KB_ROOT/search-kb.sh" --project demo --brief)"
WANT="$PART_A"$'\n\n'"$MAND"$'\n'"- crit: desc of crit (full: ~/.agents/kb/search-kb.sh crit --full)"
START=$SECONDS
OUT="$(KB_HOOK_TIMEOUT=2 run_in "$REPO" 2>&1)"; RC=$?
[[ $RC -eq 0 && "$OUT" == "$WANT" && $((SECONDS - START)) -lt 10 ]] \
  && ok "T11a: nav killed, mandatory rules printed" || bad "T11a: rc=$RC t=$((SECONDS - START)) $OUT"
START=$SECONDS
OUT="$(KB_HOOK_TIMEOUT=20 KB_HOOK_DEADLINE=4 run_in "$REPO" 2>&1)"; RC=$?
[[ $RC -eq 0 && "$OUT" == "$WANT" && $((SECONDS - START)) -lt 10 ]] \
  && ok "T11b: the overall deadline caps the nav call" || bad "T11b: rc=$RC t=$((SECONDS - START)) $OUT"
rm "$KB_ROOT/kb_context.py" && ln -s "$REPO_KB/kb_context.py" "$KB_ROOT/kb_context.py"
OUT="$(run_in "$REPO")"
[[ "$OUT" == "$PART_A"$'\n\n'"$(ctx)" && "$OUT" == *$'\n\n'"$NAV"* ]] \
  && ok "T11c: the two calls print what startup prints" || bad "T11c: $OUT"

echo "=== T11: folder layout ==="
new_kb kb12
entry entries/rules/crit-filed feedback active "critical: true"
entry private/projects/demo/filed-note project active "project: demo"
entry private/archive/rules/crit-retired feedback active "critical: true"
printf '# Store guide\n' > "$KB_ROOT/private/AGENTS.md"
OUT="$(run_in "$REPO" 2>&1)"; RC=$?
[[ "$OUT" == *"- crit-filed: desc of crit-filed"* ]] && ok "T11a: critical rule in entries/rules is injected" || bad "T11a: $OUT"
[[ "$(nav_slugs "$OUT")" == "filed-note " ]] && ok "T11b: nav lists a private/projects/demo entry" || bad "T11b: $OUT"
[[ $RC -eq 0 && "$OUT" == "$HEADER_PRE"* && "$OUT" != *AGENTS* && "$OUT" != *"Store guide"* ]] \
  && ok "T11c: private/AGENTS.md does not break or appear" || bad "T11c: rc=$RC $OUT"
[[ "$OUT" == *"$MAND"* && "$OUT" != *crit-retired* ]] \
  && ok "T11d: critical rule in private/archive/rules is not injected" || bad "T11d: $OUT"

echo "=== T12: checkpoint pickup suggestion ==="
new_kb kb13
BODY="work in demo" entry private/projects/demo/checkpoint-filed project active "tags: [checkpoint]"
printf 'status: active\ntags: [checkpoint]\ndemo\n' > "$KB_ROOT/private/AGENTS.md"
OUT="$(cd "$REPO" && KB_PRIVATE_DIR="$KB_ROOT/private" KB_ENTRIES_DIR="$KB_ROOT/entries" \
  /bin/bash "$HOOKS_DIR/checkpoint-pickup-suggest.sh" </dev/null)"; RC=$?
[[ $RC -eq 0 && "$OUT" == "## Active checkpoint(s) found — resume with:"$'\n'"/pickup checkpoint-filed" ]] \
  && ok "T12a: pickup-suggest finds a checkpoint in projects/<name>/" || bad "T12a: rc=$RC $OUT"

echo ""
echo "=================================="
echo "RESULT: $PASS passed, $FAIL failed"
echo "=================================="
exit $FAIL
