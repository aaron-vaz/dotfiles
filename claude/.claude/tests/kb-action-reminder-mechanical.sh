#!/bin/bash
# Mechanical tests for kb-action-reminder.sh (PreToolUse, PostToolUse) and kb/kb_reminder.py.
# Everything runs against a fixture KB and a copy of the code in a temp dir, so
# the "tracked" routes are fixtures too and neither the live KB nor real dedupe
# state is touched. Set KB_HOOK_PYTHON to run against another interpreter.
set -uo pipefail
PASS=0; FAIL=0
ok()  { echo "PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }
check() { [[ "$2" == "$3" ]] && ok "$1" || bad "$1: expected '$3', got '$2'"; }

TESTS_DIR="$(cd "$(dirname "$0")" && pwd -P)"
HOOK="${CLAUDE_HOOKS_DIR:-$TESTS_DIR/../hooks}/kb-action-reminder.sh"
KB_SRC="$TESTS_DIR/../../../kb"

TMPROOT=$(mktemp -d)
TMPROOT=$(cd "$TMPROOT" && pwd -P)
cleanup() { chmod -R u+w "$TMPROOT"; rm -rf "$TMPROOT"; }
trap cleanup EXIT

unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR KB_PRIVATE_DIR KB_ACTION_ROUTES_LOCAL
export HOME="$TMPROOT/home" TMPDIR="$TMPROOT/tmp"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$TMPROOT"
export KB_ROOT="$TMPROOT/kbroot" KB_REMINDER_STATE_DIR="$TMPROOT/state"
CODE="$TMPROOT/code"
WORK="$TMPROOT/project-a"
mkdir -p "$HOME" "$TMPDIR" "$CODE" "$KB_ROOT/entries" "$KB_ROOT/private" "$WORK" "$TMPROOT/project-b"
cp "$KB_SRC/kb_reminder.py" "$KB_SRC/kbentry.py" "$CODE/"
ln -s "$CODE/kb_reminder.py" "$KB_ROOT/kb_reminder.py"
PY="${KB_HOOK_PYTHON:-python3}"

entry() {  # store slug status description
  printf -- '---\nname: %s\ndescription: %s\ntype: feedback\nstatus: %s\n---\n\nBody.\n' "$2" "$4" "$3" \
    > "$KB_ROOT/$1/$2.md"
}
routes() {  # file json-of-routes
  printf '{"version":1,"routes":%s}\n' "$2" > "$1"
}
default_routes() {
  routes "$CODE/action-routes.json" \
    '{"review":["fx-review"],"pr-create":["fx-pr"],"pr-merge":["fx-merge"],"gradle":["fx-gradle"],"test-other":[]}'
  rm -f "$KB_ROOT/action-routes.local.json"
}
entry entries fx-review active "Review rule."
entry entries fx-pr active "PR rule."
entry private fx-gradle active "Gradle rule."
entry private fx-merge active "Merge rule."
default_routes

# payload <command> [session] [agent] [cwd]; empty session/agent omits the key.
payload() {
  jq -n --arg c "$1" --arg s "${2:-}" --arg a "${3:-}" --arg d "${4:-$WORK}" \
    '{hook_event_name:"PostToolUse",tool_name:"Bash",tool_input:{command:$c},cwd:$d}
     + (if $s == "" then {} else {session_id:$s} end)
     + (if $a == "" then {} else {agent_id:$a} end)'
}
run_raw() { OUT=$(printf '%s' "$1" | /bin/bash "$HOOK" 2>&1); RC=$?; }
run() { run_raw "$(payload "$@")"; }
ctx() { [[ -n "$OUT" ]] && printf '%s' "$OUT" | jq -r '.hookSpecificOutput.additionalContext'; }
# Comma-separated actions in the order they were rendered.
headers() { sed -n 's/^KB reminders for \(.*\):$/\1/p' | tr '\n' ',' | sed 's/,$//'; }
actions() { ctx | headers; }
# As payload and run, for the event before the command runs.
pre_payload() { payload "$@" | jq '.hook_event_name="PreToolUse"'; }
pre() { run_raw "$(pre_payload "$@")"; }
reason() { [[ -n "$OUT" ]] && printf '%s' "$OUT" | jq -r '.hookSpecificOutput.permissionDecisionReason'; }
denied() { reason | headers; }
expect() {  # name command expected-actions
  run "$2"
  check "$1" "$RC:$(actions)" "0:$3"
}
silent() {  # name
  [[ $RC -eq 0 && -z "$OUT" ]] && ok "$1" || bad "$1: rc=$RC out=$OUT"
}

echo "=== T1: output shape ==="
run "gh pr diff 12"
printf '%s' "$OUT" | "$PY" -c 'import json,sys; d=json.loads(sys.stdin.read()); assert list(d)==["hookSpecificOutput"]; assert sorted(d["hookSpecificOutput"])==["additionalContext","hookEventName"]; assert d["hookSpecificOutput"]["hookEventName"]=="PostToolUse"' \
  && ok "T1a: exactly one PostToolUse JSON document" || bad "T1a: $OUT"
check "T1b: header and entry line" "$(ctx)" \
  "KB reminders for review:
- fx-review: Review rule. (full: ~/.agents/kb/search-kb.sh fx-review --full)"
run_raw "$(payload x | jq '.tool_input={cmd:"gh pr diff 1"}')"
check "T1c: cmd key accepted" "$(actions)" "review"

echo "=== T2: commands that classify ==="
expect "T2a: pr review" "gh pr review 5 --approve" review
expect "T2b: api reviews" "gh api repos/o/r/pulls/12/reviews" review
expect "T2c: api leading slash, method first" "gh api -X POST /repos/o/r/pulls/12/reviews -f event=COMMENT" review
expect "T2d: api gh placeholders" "gh api repos/{owner}/{repo}/pulls/3/reviews" review
expect "T2e: pr create" "gh pr create --fill" pr-create
expect "T2e2: pr merge is silent after the command" "gh pr merge 12 --squash" ""
expect "T2e3: only the chained work after a pr merge" "cd x && command gh pr merge 12 --squash --delete-branch; gh pr diff 1" review
expect "T2f: cd, redirect, pipe" "cd x && ./gradlew test 2>&1 | tail -20" gradle
expect "T2g: env prefix" "FOO=bar BAZ='a b' ./gradlew :mod:test" gradle
expect "T2h: leading redirect" ">out.log 2>/dev/null ./gradlew check" gradle
expect "T2i: &> redirect" "./gradlew build &>build.log" gradle
expect "T2j: absolute wrapper, camel-case task" "/opt/p/gradlew :app:testDebugUnitTest --tests 'a.B'" gradle
expect "T2k: assemble" "gradle assembleDebug" gradle
expect "T2l: semicolon" "echo a; gh pr diff 1" review
expect "T2m: or" "false || gh pr diff 1" review
expect "T2n: pipe" "gh pr diff 1 | head -50" review
expect "T2o: newlines and continuation" $'echo a\ngh pr create \\\n  --fill' pr-create
expect "T2p: several, ordered and deduped" "./gradlew build && gh pr create --fill; gh pr diff 1; ./gradlew test" "gradle,pr-create,review"
expect "T2q: substitution in an assignment and argument" 'R=$(gh repo view); gh api "repos/o/r/pulls/9/reviews" -f body="$R" --jq $(echo .id)' review
expect "T2r: parameter expansion" 'cd "${DIR:-.}" && ./gradlew test' gradle
expect "T2s: arithmetic shift is not a heredoc" $'echo $((1<<2))\ngh pr diff 1' review

# read, not $(cat ...): bash 3.2 misparses unbalanced quotes in a heredoc inside $( ).
IFS= read -r -d '' PR_HEREDOC <<'OUTER' || true
cd /tmp/x && gh pr create --title "feat: thing" --body "$(cat <<'EOF'
## Summary
- don't "quote" (see #12) `code` $(x) and an unmatched ) or ( or "
EOF
)"
OUTER
expect "T2t: heredoc-bodied pr create" "$PR_HEREDOC" pr-create
expect "T2u: command after the heredoc body" "$PR_HEREDOC"$'\ngh pr diff 1' "pr-create,review"
expect "T2v: api reviews with stdin heredoc" $'gh api repos/o/r/pulls/12/reviews --input - <<\'EOF\'\n{"body":"it\'s (fine"}\nEOF' review
expect "T2w: tab-stripped heredoc terminator" $'cat <<-END\n\tgh pr create\n\tEND\ngh pr diff 1' review
expect "T2x: api reviews with variable segments and stdin heredoc" $'gh api repos/$O/$R/pulls/$PR/reviews --input - <<\'EOF\'\n{"body":"x"}\nEOF' review
expect "T2y: api reviews with braced variables" 'gh api repos/${OWNER}/${REPO}/pulls/${N}/reviews' review
expect "T2z: api reviews with a quoted variable path" 'gh api "repos/$O/$R/pulls/$PR/reviews"' review
expect "T2aa: api reviews with quoted braced variables" 'gh api "repos/${O}/${R}/pulls/${N}/reviews"' review
expect "T2ab: nested expansion inside double quotes" 'echo "${x:-${y:-"}"}}"; gh pr diff 1' review
expect "T2ac: plain brace does not nest in a quoted expansion" 'echo "${x:-{a}"; gh pr diff 1' review
expect "T2ad: \$\$ before a brace opens nothing" 'echo "$${x"; gh pr diff 1' review

echo "=== T3: commands that must not fire ==="
expect "T3a: quoted mention" 'echo "gh pr create"' ""
expect "T3b: commit message" 'git commit -m "run gh pr diff"' ""
expect "T3c: quoted separators" "echo 'x && gh pr create; y'" ""
expect "T3d: comment" "# gh pr create" ""
expect "T3e: trailing comment" "ls # && gh pr create" ""
expect "T3f: heredoc body under cat" $'cat <<EOF\ngh pr create\nEOF' ""
expect "T3g: quoted-delimiter heredoc to a file" $'cat > f <<"EOF"\ngh pr diff 1\nEOF' ""
expect "T3h: subshell" "(cd x && gh pr create)" ""
expect "T3i: group" "{ gh pr create; }" ""
expect "T3j: bash -c" "bash -c 'gh pr create'" ""
expect "T3k: sh -lc beside a real command" "sh -lc 'x' && gh pr create" ""
expect "T3l: eval" "eval gh pr create" ""
expect "T3m: function" "f() { gh pr create; }" ""
expect "T3n: for loop" 'for p in 1 2; do gh pr diff $p; done' ""
expect "T3o: if" "if true; then gh pr create; fi" ""
expect "T3p: background" "./gradlew build &" ""
expect "T3q: process substitution" "diff <(gh pr diff 1) f" ""
expect "T3r: substitution at command position" '$(which gh) pr create' ""
expect "T3s: unbalanced quote" 'gh pr create --title "x' ""
expect "T3t: unterminated substitution" 'gh pr create --body "$(cat f"' ""
expect "T3u: gradle non-build task" "./gradlew spotlessApply bootRun" ""
expect "T3v: excluded and filtered names are not tasks" "./gradlew dependencies -x test --tests a.BuildTest" ""
expect "T3w: other gh commands" "gh pr view 1; gh pr checks 1; gh api repos/o/r/pulls/12" ""
expect "T3w2: pr view is not pr merge" "gh pr view 12" ""
expect "T3w3: echoed pr merge" "echo gh pr merge 12" ""
expect "T3w4: quoted pr merge" 'git commit -m "gh pr merge 12"' ""
expect "T3x: here-string" "grep x <<< 'gh pr create'" ""
expect "T3y: substitution as the command, variable path" '$(which gh) api repos/$O/$R/pulls/$PR/reviews' ""

expect "T3z: quotes nest in a quoted expansion" 'echo "${x:-" ; gh pr create ; "}"' ""
expect "T3aa: single quote in a quoted expansion rejects all" "echo \"\${x:-'}'}\"; gh pr diff 1" ""

echo "=== T11: command prefixes ==="
expect "T11a: time" "time ./gradlew test" gradle
expect "T11b: time -p, then assignment" "time -p FOO=1 ./gradlew test" gradle
expect "T11c: nice" "nice ./gradlew test" gradle
expect "T11d: nice -n N" "nice -n 10 ./gradlew test" gradle
expect "T11e: env assignments" "env A=1 B='x y' ./gradlew test" gradle
expect "T11f: env flags" "env -i -u HOME A=1 gh pr diff 1" review
expect "T11g: command" "command gh pr create --fill" pr-create
expect "T11h: sudo" "sudo -E -n ./gradlew build" gradle
expect "T11i: negation" "! ./gradlew check" gradle
expect "T11j: stacked, after an assignment" "A=1 time env B=2 nice ./gradlew test" gradle
expect "T11k: command -v and -V only look up" "command -v gh pr diff; command -V gradle build" ""
expect "T11l: unlisted wrapper flags" "sudo -u x gh pr diff 1; nice -5 gh pr diff 1; env -S x gh pr diff 1; time -v gh pr diff 1" ""
expect "T11m: bash -c behind a wrapper" "time bash -c 'x' && gh pr diff 1" ""
expect "T11n: eval behind a wrapper" "sudo eval x; gh pr diff 1" ""
expect "T11o: compound behind a wrapper" "time for x in 1; do gh pr diff 1; done" ""

echo "=== T12: captured output ==="
expect "T12a: bare substitution" 'PR=$(gh pr create --fill)' pr-create
expect "T12b: quoted substitution" 'URL="$(gh pr create --fill)"' pr-create
expect "T12c: same rules inside, order kept" 'X=$(cd a && time ./gradlew test | tail -1); gh pr diff 1' "gradle,review"
IFS= read -r -d '' CAPTURED <<'OUTER' || true
URL=$(gh pr create --body "$(cat <<'EOF'
gh pr diff 1 and ./gradlew test, with an unmatched ) or "
EOF
)")
OUTER
expect "T12d: heredoc body inside stays text" "$CAPTURED" pr-create
expect "T12e: quoted argument" 'echo "$(gh pr diff 3)"' ""
expect "T12f: single quotes are literal" "PR='\$(gh pr create)'" ""
expect "T12g: text around the substitution" 'X=$(gh pr diff 1)foo; Y="a$(gh pr diff 1)"; Z=$(echo a)$(gh pr diff 1)' ""
expect "T12h: depth is one" 'X=$(echo $(gh pr diff 1)); Y=$(Z=$(gh pr diff 1))' ""
expect "T12i: prefix assignment is not capture" 'X=$(gh pr diff 1) ls' ""
expect "T12j: unparseable inside yields nothing, rest kept" 'X=$(bash -c y; gh pr create); gh pr diff 1' review

echo "=== T13: gradle task names ==="
for t in build test check assemble testDebugUnitTest assembleRelease buildDependents checkKotlin \
    :app:integrationTest functionalTests lintCheck; do
  expect "T13a: $t" "./gradlew $t" gradle
done
expect "T13c: excluded name beside a real task" "./gradlew cleanTest test" gradle
for c in buildEnvironment buildHealth cleanTest :app:cleanTest "tasks --group test" "--group build tasks" "help --task test" dependencies tasks checkstyleMain testing :test:dependencies \
    "dependencyInsight --dependency junit --configuration testRuntimeClasspath" \
    "-p test run" "--project-dir build run" "--exclude-task check run" "-P test -D build run" \
    "--init-script check -I test run"; do
  expect "T13b: $c" "./gradlew $c" ""
done

echo "=== T15: make option values are not targets ==="
# test-other is unrouted by default, which would make every silent case pass regardless.
routes "$KB_ROOT/action-routes.local.json" '{"test-other":["fx-review"]}'
for f in -C -f -I -o -W; do
  expect "T15a: value of $f" "make $f test" ""
  expect "T15b: target after $f value" "make $f x check" test-other
done
default_routes

echo "=== T16: oversize commands are not scanned ==="
big() {  # padding-bytes; runs a command that would fire if it were classified
  "$PY" -c 'import json,sys; print(json.dumps({"tool_name":"Bash","tool_input":{"command":"gh pr diff 1 "+"a "*(int(sys.argv[1])//2)},"cwd":sys.argv[2]}))' \
    "$1" "$WORK" > "$TMPROOT/big.json"
  SECONDS=0
  OUT=$(/bin/bash "$HOOK" < "$TMPROOT/big.json" 2>&1); RC=$?
  TOOK=$SECONDS
}
big 200000; check "T16a: large command under the cap still fires" "$RC:$(actions)" "0:review"
big 4000000; silent "T16b: over the cap, no output"
[[ $TOOK -le 5 ]] && ok "T16c: over the cap is fast" || bad "T16c: took ${TOOK}s"

echo "=== T14: nothing costly without need ==="
STUBS="$TMPROOT/stubs"; mkdir -p "$STUBS"
printf '#!/bin/sh\n: > "%s"\nexec "%s" "$@"\n' "$TMPROOT/py-ran" "$(command -v "$PY")" > "$STUBS/py"
printf '#!/bin/sh\n: > "%s"\nexit 1\n' "$TMPROOT/git-ran" > "$STUBS/git"
chmod +x "$STUBS/py" "$STUBS/git"
started() {  # command; yes if the launcher got as far as Python
  rm -f "$TMPROOT/py-ran"
  KB_HOOK_PYTHON="$STUBS/py" run "$1"
  [[ -e "$TMPROOT/py-ran" ]] && echo yes || echo no
}
check "T14a: unrelated command" "$(started 'ls -la')" no
check "T14b: words inside other words" "$(started 'echo cargoes gopher ghost makefile snpm')" no
for c in "gh x" "gradle x" "./gradlew x" "pytest" "cargo x" "go x" "npm x" "yarn x" "pnpm x" "make" \
    $'echo a\ngo x' $'echo a;\tgh x' '\npm test'; do
  check "T14c: reaches Python: $c" "$(started "$c")" yes
done
forked() {  # command; yes if git was run to resolve the project
  rm -f "$TMPROOT/git-ran"
  # Own state dir: T6b asserts the shared one has not been created yet.
  PATH="$STUBS:$PATH" KB_REMINDER_STATE_DIR="$TMPROOT/state-t14" run "$1" s14
  [[ -e "$TMPROOT/git-ran" ]] && echo yes || echo no
}
routes "$CODE/action-routes.json" '{"review":["fx-review"],"pr-create":["fx-absent"],"gradle":[]}'
check "T14d: unrouted action" "$(forked './gradlew test')" no
check "T14e: nothing to show" "$(forked 'gh pr create --fill')" no
check "T14f: routed action (proves the stub is seen)" "$(forked 'gh pr diff 1')" yes
default_routes

echo "=== T4: other test tools are recognised but unrouted ==="
OTHERS=("pytest -q" "python -m pytest" "python3 -m pytest" "cargo test" "go test ./..." "npm test" "npm run test" "yarn test" "pnpm test" "make test" "make check")
for c in "${OTHERS[@]}"; do
  expect "T4a: $c" "$c" ""
done
routes "$KB_ROOT/action-routes.local.json" '{"test-other":["fx-review"]}'
for c in "${OTHERS[@]}"; do
  expect "T4b routed: $c" "$c" test-other
done
default_routes

echo "=== T5: bad input is silent ==="
run_raw "$(payload 'gh pr diff 1' | jq '.tool_name="Read"')"; silent "T5a: non-Bash tool"
run_raw '{not json'; silent "T5b: malformed JSON"
run_raw ''; silent "T5c: empty stdin"
run_raw '{"tool_name":"Bash","tool_input":{}}'; silent "T5d: missing command"
run_raw '{"tool_name":"Bash","tool_input":null}'; silent "T5e: null tool_input"
run_raw '[1]'; silent "T5f: non-object payload"
OUT=$(payload "gh pr diff 1" | KB_ROOT="$TMPROOT/nowhere" /bin/bash "$HOOK" 2>&1); RC=$?; silent "T5g: python file absent"
OUT=$(payload "gh pr diff 1" | KB_HOOK_PYTHON=false /bin/bash "$HOOK" 2>&1); RC=$?; silent "T5h: unsuitable interpreter"

echo "=== T6: missing and inactive entries ==="
routes "$CODE/action-routes.json" '{"review":["fx-absent","fx-old","fx-broken","../entries/fx-pr","fx-late"]}'
entry entries fx-old superseded "Old rule."
echo "no frontmatter" > "$KB_ROOT/entries/fx-broken.md"
run "gh pr diff 1" s6; silent "T6a: nothing usable, no output"
[[ ! -e "$KB_REMINDER_STATE_DIR" ]] && ok "T6b: no claim made" || bad "T6b: claim written"
entry entries fx-late active "Late rule."
run "gh pr diff 1" s6
check "T6c: fires once the entry exists, others skipped" "$(ctx | sed -n 's/^- \([^:]*\):.*/\1/p' | tr '\n' ',')" "fx-late,"
default_routes

echo "=== T7: dedupe ==="
run "gh pr diff 1" s7 a1; check "T7a: first fires" "$(actions)" review
run "gh pr diff 2" s7 a1; silent "T7b: repeat suppressed"
run "gh pr create --fill && gh pr diff 1" s7 a1; check "T7c: only the new action" "$(actions)" pr-create
run "gh pr diff 1" s7 a2; check "T7d: other agent" "$(actions)" review
run "gh pr diff 1" s7; check "T7e: main thread" "$(actions)" review
run "gh pr diff 1" s7; silent "T7f: main thread suppressed"
run "gh pr diff 1" s7 main; silent "T7g: absent agent_id is 'main'"
run "gh pr diff 1" s7b a1; check "T7h: other session" "$(actions)" review
run "gh pr diff 1" s7 a1 "$TMPROOT/project-b"; check "T7i: other project" "$(actions)" review
check "T7j: state dir mode" "$(ls -ld "$KB_REMINDER_STATE_DIR" | cut -c1-10)" "drwx------"
check "T7k: claim modes" "$(ls -l "$KB_REMINDER_STATE_DIR" | sed 1d | cut -c1-10 | sort -u)" "-rw-------"
run "gh pr diff 1"; run "gh pr diff 1"; check "T7l: no session never dedupes" "$(actions)" review
NULLED=$(payload "gh pr diff 1" | jq '.session_id=null')
run_raw "$NULLED"; run_raw "$NULLED"; check "T7m: null session never dedupes" "$(actions)" review
printf 'x' > "$TMPROOT/state-file"
KB_REMINDER_STATE_DIR="$TMPROOT/state-file" run "gh pr diff 1" s7c
check "T7n: state path is a file, still prints" "$RC:$(actions)" "0:review"
mkdir -p "$TMPROOT/state-ro"; chmod 500 "$TMPROOT/state-ro"
KB_REMINDER_STATE_DIR="$TMPROOT/state-ro" run "gh pr diff 1" s7d
check "T7o: read-only state dir, still prints" "$RC:$(actions)" "0:review"
OUT=$(payload "gh pr diff 1" s7e | env -u KB_REMINDER_STATE_DIR /bin/bash "$HOOK")
[[ -d "$TMPDIR/claude-kb-action-reminder" ]] && ok "T7p: default state dir under TMPDIR" || bad "T7p: missing"

echo "=== T8: local routes ==="
entry private fx-local active "Local rule."
routes "$KB_ROOT/action-routes.local.json" '{"review":["fx-local"],"gradle":[]}'
run "gh pr diff 1"
[[ "$(ctx)" == *fx-local* && "$(ctx)" != *fx-review* ]] && ok "T8a: action list replaced" || bad "T8a: $(ctx)"
expect "T8b: untouched action keeps tracked list" "gh pr create --fill" pr-create
expect "T8c: empty local list disables" "./gradlew test" ""
routes "$TMPROOT/elsewhere.json" '{"gradle":["fx-local"]}'
KB_ACTION_ROUTES_LOCAL="$TMPROOT/elsewhere.json" run "./gradlew test"
check "T8d: KB_ACTION_ROUTES_LOCAL" "$(actions)" gradle
echo '{broken' > "$KB_ROOT/action-routes.local.json"
expect "T8e: broken local file ignored" "gh pr diff 1" review
default_routes
mkdir -p "$TMPROOT/private-alt"; mv "$KB_ROOT/private/fx-gradle.md" "$TMPROOT/private-alt/"
KB_PRIVATE_DIR="$TMPROOT/private-alt" run "./gradlew test"
check "T8f: KB_PRIVATE_DIR" "$(actions)" gradle
mkdir -p "$KB_ROOT/private/projects/demo" "$KB_ROOT/private/archive/rules"
entry private/projects/demo fx-nested active "Nested rule."
routes "$CODE/action-routes.json" '{"gradle":["fx-nested"]}'
run "./gradlew test"
check "T8g: route slug in private/projects/demo resolves" "$(ctx | sed -n 's/^- \([^:]*\):.*/\1/p')" fx-nested
entry private/archive/rules fx-shelved active "Shelved rule."
routes "$CODE/action-routes.json" '{"gradle":["fx-shelved"]}'
run "./gradlew test"; silent "T8h: archived route slug is silent"

echo "=== T9: limits ==="
X360=$(printf '%360s' '' | tr ' ' x)
entry entries fx-exact active "$X360"
entry entries fx-over active "${X360}y"
routes "$CODE/action-routes.json" '{"review":["fx-exact"]}'
run "gh pr diff 1"
[[ "$(ctx)" == *"- fx-exact: $X360 (full:"* ]] && ok "T9a: 360 chars kept whole" || bad "T9a: $(ctx)"
routes "$CODE/action-routes.json" '{"review":["fx-over"]}'
run "gh pr diff 1"
DESC_LEN=$(printf '%s' "$OUT" | "$PY" -c 'import json,sys; c=json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"]; d=c.split("fx-over: ",1)[1].split(" (full:")[0]; print(len(d), d.endswith(chr(8230)))')
check "T9b: truncated to 360 with ellipsis" "$DESC_LEN" "360 True"
for n in 1 2 3 4; do entry entries "fx-big$n" active "$X360"; done
entry entries fx-small active "Small."
routes "$CODE/action-routes.json" '{"review":["fx-big1","fx-big2","fx-big3","fx-big4","fx-small"],"pr-create":["fx-big4"]}'
LANG=C LC_ALL=C run "gh pr diff 1 && gh pr create --fill" s9
LEN=$(printf '%s' "$OUT" | "$PY" -c 'import json,sys; print(len(json.load(sys.stdin)["hookSpecificOutput"]["additionalContext"]))')
[[ $LEN -le 1400 ]] && ok "T9c: total $LEN <= 1400" || bad "T9c: total $LEN"
check "T9d: whole entries only, each with its pointer" "$(ctx | grep -c '^- .* --full)$')" "$(ctx | grep -c '^- ')"
[[ "$(ctx)" == *fx-small* && "$(ctx)" != *fx-big4* ]] && ok "T9e: oversize dropped, later small one kept" || bad "T9e: $(ctx)"
check "T9f: action with nothing that fits has no header" "$(actions)" review
run "gh pr create --fill" s9; check "T9g: and was not claimed" "$(actions)" pr-create

echo "=== T10: tracked routes file ==="
jq -e '.version == 1 and (.routes | keys == ["gradle","pr-create","pr-merge","review","test-other"])' \
  "$KB_SRC/action-routes.json" >/dev/null && ok "T10a: shape" || bad "T10a: unexpected shape"
MISSING=""
for slug in $(jq -r '.routes[][]' "$KB_SRC/action-routes.json"); do
  FOUND=""
  for path in "$KB_SRC/entries/$slug.md" "$KB_SRC/entries/rules/$slug.md" "$KB_SRC"/entries/projects/*/"$slug.md"; do
    [[ -f "$path" ]] && FOUND=1
  done
  [[ -n "$FOUND" ]] || MISSING="$MISSING $slug"
done
check "T10b: every tracked slug is a public entry" "$MISSING" ""

echo "=== T17: pr merge is denied once, before it runs ==="
default_routes
export KB_REMINDER_STATE_DIR="$TMPROOT/state-pre"
claims() { ls "$KB_REMINDER_STATE_DIR" 2>/dev/null | wc -l | tr -d ' '; }
for c in "gh pr diff 1" "gh pr create --fill" "./gradlew test" "gh pr view 12" "echo gh pr merge 12" 'git commit -m "gh pr merge 12"'; do
  pre "$c" p1; silent "T17a: not denied: $c"
done
check "T17b: and nothing claimed" "$(claims)" 0
pre "gh pr merge 12 --squash" p1
printf '%s' "$OUT" | "$PY" -c 'import json,sys; d=json.loads(sys.stdin.read()); assert list(d)==["hookSpecificOutput"]; o=d["hookSpecificOutput"]; assert sorted(o)==["hookEventName","permissionDecision","permissionDecisionReason"]; assert o["hookEventName"]=="PreToolUse" and o["permissionDecision"]=="deny"' \
  && ok "T17c: exactly one PreToolUse deny document" || bad "T17c: $OUT"
check "T17d: reason" "$RC:$(reason)" \
  "0:This gh pr merge was stopped once so you can check this first; run it again to proceed.
KB reminders for pr-merge:
- fx-merge: Merge rule. (full: ~/.agents/kb/search-kb.sh fx-merge --full)"
pre "gh pr merge 12 --squash" p1; silent "T17e: the retry is not denied"
run "gh pr merge 12 --squash" p1; silent "T17f: nor shown again after it ran"
pre "gh pr merge 13" p1; silent "T17g: nor another merge"
pre "gh pr merge 12" p1 a1; check "T17h: a subagent has its own claim" "$(denied)" pr-merge
pre "gh pr merge 12" p1 a1; silent "T17i: and is denied once"
pre "cd x && command gh pr merge 12 --squash; gh pr diff 1" p2
check "T17j: chained command, only pr-merge in the reason" "$(denied)" pr-merge
run "gh pr diff 1" p2; check "T17k: the other action still shows after" "$(actions)" review
run_raw "$(payload "gh pr merge 12 && gh pr diff 1" p3 | jq 'del(.hook_event_name)')"
check "T17l: no hook_event_name behaves as PostToolUse" "$(actions)" review
pre "gh pr merge 12"; silent "T17m: no session, never denied"
run_raw "$(pre_payload "gh pr merge 12" | jq '.session_id=null')"; silent "T17n: null session, never denied"
run_raw "$(pre_payload "gh pr merge 12" | jq '.session_id=""')"; silent "T17o: empty session, never denied"
run_raw "$(pre_payload "gh pr merge 12" p4 | jq '.tool_name="Read"')"; silent "T17p: non-Bash tool"
KB_REMINDER_STATE_DIR="$TMPROOT/state-file" pre "gh pr merge 12" p4
silent "T17q: state path is a file, never denied"
KB_REMINDER_STATE_DIR="$TMPROOT/state-ro" pre "gh pr merge 12" p4
silent "T17r: read-only state dir, never denied"
export KB_REMINDER_STATE_DIR="$TMPROOT/state-pre-routes"
routes "$CODE/action-routes.json" '{"pr-merge":[]}'
pre "gh pr merge 12" p5; silent "T17s: empty route"
routes "$CODE/action-routes.json" '{"pr-merge":["fx-absent","fx-old"]}'
pre "gh pr merge 12" p5; silent "T17t: no usable entry"
check "T17u: neither claimed" "$(claims)" 0
default_routes
pre "gh pr merge 12" p5; check "T17v: denies once there is one" "$(denied)" pr-merge

echo ""
echo "Passed: $PASS  Failed: $FAIL"
[[ $FAIL -eq 0 ]]
