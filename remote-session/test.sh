#!/usr/bin/env bash
#
# Tests for bin/remote-session and remote-session/remote.sh against a stub ssh, a fake HOME,
# a local bare repo as origin and a private tmux server (explicit socket). Nothing real is touched.
# Run: bash remote-session/test.sh
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
client=$here/../bin/remote-session
real_tmux=$(command -v tmux) || { echo "tmux is required for this test" >&2; exit 1; }

HOST_CLAUDE=claude.ai

tmp=$(mktemp -d)
sock=$tmp/tmux.sock
cleanup() {
  "$real_tmux" -S "$sock" kill-server 2>/dev/null || true
  rm -rf "$tmp"
}
trap cleanup EXIT

fails=0
check() {
  local name=$1
  shift
  if "$@"; then
    echo "ok   $name"
  else
    echo "FAIL $name"
    fails=$((fails + 1))
  fi
}
contains() { case $1 in *"$2"*) return 0 ;; esac; return 1; }

mkdir -p "$tmp/bin" "$tmp/home" "$tmp/base" "$tmp/stubs" "$tmp/stubfail"

# tmux on a private socket, so the test never sees or kills a real session.
printf '#!/bin/sh\nexec "%s" -S "%s" "$@"\n' "$real_tmux" "$sock" >"$tmp/bin/tmux"

# ssh stub: logs the host, fails like ssh does when a file named for the host exists in $STUB_FAIL_DIR
# (its content is the ssh error text), else drops the options and the host and runs the remote command here.
cat >"$tmp/bin/ssh" <<'EOF'
#!/bin/sh
tty=0
while [ $# -gt 0 ]; do
  case $1 in
    -o) shift 2 ;;
    -t) tty=1; shift ;;
    *) break ;;
  esac
done
host=$1
shift
echo "$host" >>"$STUB_LOG"
if [ -f "$STUB_FAIL_DIR/$host" ]; then
  cat "$STUB_FAIL_DIR/$host" >&2
  exit 255
fi
if [ "$tty" = 1 ]; then
  echo "STUB-ATTACH $*"
  exit 0
fi
exec sh -c "$*"
EOF

cat >"$tmp/bin/claude" <<'EOF'
#!/bin/sh
host=claude.ai
if [ -f "$HOME/.stub-trust" ]; then
  echo "Security guide: https://code.claude.com/docs/en/security"
  echo "Trust this folder?"
  sleep 600
fi
mode=$(cat "$HOME/.stub-mode" 2>/dev/null || true)
if [ "$mode" = guide-first ]; then
  echo "Security guide: https://code.claude.com/docs/en/security"
  echo "Continue coding in the Claude mobile app or https://$host/code/session_abc-123_X"
  sleep 600
fi
if [ "$mode" = guide-only ]; then
  echo "Security guide: https://code.claude.com/docs/en/security"
  sleep 600
fi
echo "Remote Control: https://$host/code/session_test"
echo "args: $*"
sleep 600
EOF
# date stub: FAKE_STAMP pins the UTC stamp of an id or a follow-up brief name, so a test can force a same-second collision.
cat >"$tmp/bin/date" <<'EOF'
#!/bin/sh
if [ -n "$FAKE_STAMP" ]; then
  echo "$FAKE_STAMP"
  exit 0
fi
exec "$REAL_DATE" "$@"
EOF
export REAL_DATE=$(command -v date)
chmod +x "$tmp/bin/"*

export HOME=$tmp/home
export PATH=$tmp/bin:$PATH
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export REMOTE_SESSION_HOST=tester@testhost REMOTE_SESSION_REPO_BASE=$tmp/base
export STUB_LOG=$tmp/ssh.log STUB_FAIL_DIR=$tmp/stubfail
unset REMOTE_SESSION_AGENT REMOTE_SESSION_AGENT_CMD REMOTE_SESSION_HOST_FALLBACK

git init -q --bare -b main "$tmp/origin.git"
git clone -q "$tmp/origin.git" "$tmp/base/demo-repo" 2>/dev/null
git -C "$tmp/base/demo-repo" checkout -q -b main 2>/dev/null || true
echo one >"$tmp/base/demo-repo/a.txt"
git -C "$tmp/base/demo-repo" add a.txt
git -C "$tmp/base/demo-repo" commit -q -m first
git -C "$tmp/base/demo-repo" push -q origin main
echo dirty >>"$tmp/base/demo-repo/a.txt"
main_status_before=$(git -C "$tmp/base/demo-repo" status -sb)

# configuration and validation
set +e
out=$(env -u REMOTE_SESSION_HOST "$client" list 2>&1); rc=$?
set -e
check "unset host exits 2 and names the variable" test "$rc" -eq 2 -a -n "$(contains "$out" REMOTE_SESSION_HOST && echo y)"
set +e
out=$(env -u REMOTE_SESSION_REPO_BASE "$client" list 2>&1); rc=$?
set -e
check "unset repo base exits 2 and names the variable" test "$rc" -eq 2 -a -n "$(contains "$out" REMOTE_SESSION_REPO_BASE && echo y)"

echo "brief" >"$tmp/brief.md"
for bad in '../x' 'a/b' 'a.b' '-x' ''; do
  set +e
  "$client" start --repo "$bad" --brief "$tmp/brief.md" --detach >/dev/null 2>&1; rc=$?
  set -e
  check "repo name '$bad' is refused" test "$rc" -ne 0
done
set +e
"$client" start --repo demo-repo --brief "$tmp/brief.md" --slug 'Bad_Slug' --detach >/dev/null 2>&1; rc=$?
set -e
check "bad slug is refused" test "$rc" -eq 2
set +e
out=$("$client" start --repo nope --brief "$tmp/brief.md" --detach 2>&1); rc=$?
set -e
check "missing repo is refused" test "$rc" -ne 0
check "a refused start leaves no staged brief" test -z "$(ls "$HOME/.remote-session/briefs" 2>/dev/null)"

# claude adapter
id=$("$client" start --repo demo-repo --brief "$tmp/brief.md" --agent claude --detach 2>"$tmp/err1")
check "id is repo name plus UTC stamp" test -n "$(printf '%s' "$id" | grep -E '^demo-repo-[0-9]{14}$' || true)"
err=$(cat "$tmp/err1")
check "claude access shows the URL" contains "$err" "https://$HOST_CLAUDE/code/session_test"
check "claude access shows the paste line" contains "$err" "Read the brief at $HOME/.remote-session/briefs/$id.md"
check "claude runs remote-control with name and auto mode" contains "$("$tmp/bin/tmux" capture-pane -p -J -t "=rs-$id:")" "args: remote-control --spawn=session --name $id --permission-mode auto"
wt=$HOME/.remote-session/worktrees/$id
check "worktree is on branch session/ID" test "$(git -C "$wt" branch --show-current)" = "session/$id"
check "brief is staged outside the repo" test -f "$HOME/.remote-session/briefs/$id.md"
check "main checkout is unchanged" test "$(git -C "$tmp/base/demo-repo" status -sb)" = "$main_status_before"
check "list shows the session" contains "$("$client" list)" "$id"

set +e
out=$("$client" clean "$id" 2>&1); rc=$?
set -e
check "clean refuses while tmux runs" test "$rc" -ne 0 -a -n "$(contains "$out" 'still running' && echo y)"

"$tmp/bin/tmux" kill-session -t "=rs-$id"
echo scratch >"$wt/new.txt"
set +e
out=$("$client" clean "$id" 2>&1); rc=$?
set -e
check "clean refuses an untracked file" test "$rc" -ne 0 -a -n "$(contains "$out" 'untracked' && echo y)"
rm "$wt/new.txt"

echo two >"$wt/b.txt"
git -C "$wt" add b.txt
git -C "$wt" commit -q -m local-only
set +e
out=$("$client" clean "$id" 2>&1); rc=$?
set -e
check "clean refuses unpushed commits" test "$rc" -ne 0 -a -n "$(contains "$out" 'no remote branch' && echo y)"
git -C "$wt" push -q origin "session/$id"
git -C "$tmp/base/demo-repo" fetch -q origin

"$client" clean "$id" >/dev/null
check "clean removes the worktree" test ! -e "$wt"
check "clean removes the local branch" test -z "$(git -C "$tmp/base/demo-repo" branch --list "session/$id")"
check "clean keeps the remote-tracking branch" test -n "$(git -C "$tmp/base/demo-repo" branch -r --list "origin/session/$id")"
check "main checkout is still unchanged" test "$(git -C "$tmp/base/demo-repo" status -sb)" = "$main_status_before"

# tui adapter
set +e
out=$("$client" start --repo demo-repo --brief "$tmp/brief.md" --agent tui --detach 2>&1); rc=$?
set -e
check "tui without a command is refused" test "$rc" -ne 0 -a -z "$(ls "$HOME/.remote-session/worktrees" 2>/dev/null)"

sleep 1
"$client" start --repo demo-repo --slug tui-demo --brief "$tmp/brief.md" --agent tui --agent-cmd "sh -c 'echo PROMPT:\$0; sleep 600'" >"$tmp/out2" 2>"$tmp/err2"
id=$(head -n 1 "$tmp/out2")
check "tui attaches unless --detach" contains "$(cat "$tmp/out2")" "STUB-ATTACH"
sleep 1
check "tui shows the prompt in the pane" contains "$("$tmp/bin/tmux" capture-pane -p -J -t "=rs-$id:")" "PROMPT:Read the brief at"
set +e
"$client" attach "$id" | grep -q "tmux attach -t '=rs-$id'"; rc=$?
set -e
check "attach builds the tmux attach command" test "$rc" -eq 0

set +e
"$client" clean "not-an-id" >/dev/null 2>&1; rc=$?
set -e
check "clean refuses a malformed id" test "$rc" -eq 2

"$tmp/bin/tmux" kill-session -t "=rs-$id"
git -C "$HOME/.remote-session/worktrees/$id" push -q origin "session/$id" 2>/dev/null || true
"$client" clean "$id" >/dev/null
check "clean works for the tui session" test ! -e "$HOME/.remote-session/worktrees/$id"

# claude adapter, trust dialog instead of a URL
touch "$HOME/.stub-trust"
sleep 1
"$client" start --repo demo-repo --slug trust-demo --brief "$tmp/brief.md" --agent claude --detach >"$tmp/out3" 2>"$tmp/err3"
id=$(head -n 1 "$tmp/out3")
err=$(cat "$tmp/err3")
check "trust dialog prints the attach hint" contains "$err" "remote-session attach $id"
check "trust dialog does not print the docs link as the URL" test -z "$(contains "$err" 'Remote Control URL: ' && echo y)"
rm -f "$HOME/.stub-trust"

# claude adapter, only a claude.ai session link is the URL
sleep 1
echo guide-first >"$HOME/.stub-mode"
"$client" start --repo demo-repo --slug guide-demo --brief "$tmp/brief.md" --agent claude --detach >"$tmp/out4" 2>"$tmp/err4"
err=$(cat "$tmp/err4")
check "a security-guide link before the session link prints the session link" contains "$err" "Remote Control URL: https://$HOST_CLAUDE/code/session_abc-123_X"
check "the security-guide link is never the session URL" test -z "$(contains "$err" 'Remote Control URL: https://code.claude.com' && echo y)"

sleep 1
echo guide-only >"$HOME/.stub-mode"
"$client" start --repo demo-repo --slug guide-only --brief "$tmp/brief.md" --agent claude --detach >"$tmp/out5" 2>"$tmp/err5"
err=$(cat "$tmp/err5")
check "only the security-guide link prints no URL" test -z "$(contains "$err" 'Remote Control URL: ' && echo y)"
check "only the security-guide link says no URL was found" contains "$err" "No URL in the pane"
rm -f "$HOME/.stub-mode"

# default adapter is tui
check "usage names tui as the default adapter" contains "$("$client" --help)" "tui (default;"
: >"$STUB_LOG"
set +e
out=$("$client" start --repo demo-repo --slug no-agent --brief "$tmp/brief.md" --detach 2>&1); rc=$?
set -e
check "tui without an agent command exits 2 before any ssh" test "$rc" -eq 2 -a ! -s "$STUB_LOG"
check "start without --agent runs the tui adapter (it asks for an agent command)" test "$rc" -ne 0 -a -n "$(contains "$out" 'tui adapter needs an agent command' && echo y)"
check "a refused default start leaves no worktree for it" test -z "$(ls "$HOME/.remote-session/worktrees" | grep '^no-agent-' || true)"

# send: a follow-up brief goes into the open tui session
cat >"$tmp/bin/fake-tui" <<'EOF'
#!/bin/sh
mode=$(cat "$HOME/.stub-tui-mode" 2>/dev/null || true)
if [ "$mode" = dialog ]; then
  echo "Do you want to proceed?"
  echo "❯ 1. Yes"
  echo "Enter to confirm · Esc to cancel"
  sleep 600
fi
if [ "$mode" = dialog-nofooter ]; then
  echo "Do you want to proceed?"
  echo "❯ 1. Yes"
  echo "  2. No, and tell Claude what to do differently (esc)"
  sleep 600
fi
if [ "$mode" = busyfar ]; then
  echo "✻ Working… (esc to interrupt)"
  for n in 1 2 3 4 5 6 7 8 9 10; do echo "☐ todo $n"; done
fi
[ "$mode" != busy ] || echo "✻ Working… (esc to interrupt)"
printf '─────\n❯ \n─────\n'
IFS= read -r line
echo "GOT:$line"
sleep 600
EOF
chmod +x "$tmp/bin/fake-tui"
echo "follow-up" >"$tmp/brief2.md"

pane_of() { "$tmp/bin/tmux" capture-pane -p -J -t "=rs-$1:"; }
wait_pane() {
  local n=0
  while [ "$n" -lt 40 ]; do
    contains "$(pane_of "$1")" "$2" && return 0
    sleep 0.25
    n=$((n + 1))
  done
  return 1
}
brief_count() { ls "$HOME/.remote-session/briefs" | wc -l | tr -d ' '; }

export REMOTE_SESSION_AGENT_CMD=$tmp/bin/fake-tui
"$client" start --repo demo-repo --slug send-idle --brief "$tmp/brief.md" --detach >"$tmp/out10" 2>/dev/null
idle_id=$(head -n 1 "$tmp/out10")
# The stub reads its mode when the agent starts, so each session shows its screen before the mode changes.
wait_pane "$idle_id" "❯" || true
echo busy >"$HOME/.stub-tui-mode"
"$client" start --repo demo-repo --slug send-busy --brief "$tmp/brief.md" --detach >"$tmp/out11" 2>/dev/null
busy_id=$(head -n 1 "$tmp/out11")
wait_pane "$busy_id" "esc to interrupt" || true
echo dialog >"$HOME/.stub-tui-mode"
"$client" start --repo demo-repo --slug send-dialog --brief "$tmp/brief.md" --detach >"$tmp/out12" 2>/dev/null
dialog_id=$(head -n 1 "$tmp/out12")
wait_pane "$dialog_id" "Enter to confirm" || true
echo dialog-nofooter >"$HOME/.stub-tui-mode"
"$client" start --repo demo-repo --slug send-nofooter --brief "$tmp/brief.md" --detach >"$tmp/out15" 2>/dev/null
nofooter_id=$(head -n 1 "$tmp/out15")
wait_pane "$nofooter_id" "2. No" || true
echo busyfar >"$HOME/.stub-tui-mode"
"$client" start --repo demo-repo --slug send-busyfar --brief "$tmp/brief.md" --detach >"$tmp/out16" 2>/dev/null
busyfar_id=$(head -n 1 "$tmp/out16")
wait_pane "$busyfar_id" "todo 10" || true
rm -f "$HOME/.stub-tui-mode"
unset REMOTE_SESSION_AGENT_CMD
REMOTE_SESSION_AGENT=claude "$client" start --repo demo-repo --slug send-claude --brief "$tmp/brief.md" --detach >"$tmp/out13" 2>/dev/null
claude_id=$(head -n 1 "$tmp/out13")

check "start without --agent records the tui adapter" test "$(cat "$HOME/.remote-session/meta/$idle_id.adapter")" = tui
check "REMOTE_SESSION_AGENT=claude records the claude adapter" test "$(cat "$HOME/.remote-session/meta/$claude_id.adapter")" = claude
check "the idle session shows its prompt" wait_pane "$idle_id" "❯"
check "the busy session shows its busy line" wait_pane "$busy_id" "esc to interrupt"
check "the dialog session shows its dialog" wait_pane "$dialog_id" "Enter to confirm"
wait_pane "$claude_id" "session_test" || true

"$tmp/bin/tmux" send-keys -t "=rs-$idle_id:" -l 'stale draft'
set +e
out=$("$client" send "$idle_id" --brief "$tmp/brief2.md" 2>"$tmp/err14"); rc=$?
set -e
check "send exits 0 for an idle tui session" test "$rc" -eq 0
check "send prints the new remote brief path alone on stdout" test -n "$(printf '%s' "$out" | grep -E "^$HOME/.remote-session/briefs/$idle_id-[0-9]{14}\.md$" || true)"
check "send says what it did on stderr" contains "$(cat "$tmp/err14")" "sent:"
check "the copied brief holds the new text" test "$(cat "$out")" = follow-up
check "the first brief is not overwritten" test "$(cat "$HOME/.remote-session/briefs/$idle_id.md")" = brief
check "the copied brief is private" test "$(ls -l "$out" | cut -c1-10)" = "-rw-------"
check "the keys reached the pane: C-u, the message, Enter" wait_pane "$idle_id" "GOT:Read the brief at $out and follow it. You run on this machine: use local commands, not ssh."
check "C-u cleared the typed draft" test -z "$(contains "$(pane_of "$idle_id")" 'stale draft' && echo y)"

before=$(brief_count)
set +e
out=$("$client" send "$busy_id" --brief "$tmp/brief2.md" 2>&1); rc=$?
set -e
check "send refuses a busy pane" test "$rc" -eq 1 -a -n "$(contains "$out" 'not idle' && echo y)"
check "a refused send leaves no copied brief" test "$(brief_count)" = "$before"
check "a refused send types nothing" test -z "$(contains "$(pane_of "$busy_id")" 'GOT:' && echo y)"
set +e
out=$("$client" send "$dialog_id" --brief "$tmp/brief2.md" 2>&1); rc=$?
set -e
check "send refuses a pane that waits at a dialog" test "$rc" -eq 1 -a -n "$(contains "$out" 'not idle' && echo y)"

before=$(brief_count)
set +e
out=$("$client" send "$nofooter_id" --brief "$tmp/brief2.md" 2>&1); rc=$?
set -e
check "send refuses a numbered choice with no Esc to cancel footer" test "$rc" -eq 1 -a -n "$(contains "$out" 'not idle' && echo y)"
set +e
out=$("$client" send "$busyfar_id" --brief "$tmp/brief2.md" 2>&1); rc=$?
set -e
check "send refuses a busy line more than 8 lines above the prompt" test "$rc" -eq 1 -a -n "$(contains "$out" 'not idle' && echo y)"
check "a refused send for either screen leaves no copied brief" test "$(brief_count)" = "$before"

out=$("$client" send "$busy_id" --brief "$tmp/brief2.md" --force 2>/dev/null)
check "send --force skips the idle check" wait_pane "$busy_id" "GOT:Read the brief at $out and follow it."

"$tmp/bin/tmux" kill-session -t "=rs-$dialog_id"
before=$(brief_count)
set +e
out=$("$client" send "$dialog_id" --brief "$tmp/brief2.md" 2>&1); rc=$?
set -e
check "send refuses when no tmux session runs" test "$rc" -eq 1 -a -n "$(contains "$out" "no tmux session rs-$dialog_id" && echo y)"
set +e
out=$("$client" send "$dialog_id" --brief "$tmp/brief2.md" --force 2>&1); rc=$?
set -e
check "--force never skips the session check" test "$rc" -eq 1 -a -n "$(contains "$out" "no tmux session rs-$dialog_id" && echo y)"
check "a refused send for a stopped session leaves no copied brief" test "$(brief_count)" = "$before"

set +e
out=$("$client" send nosuch-20260101000000 --brief "$tmp/brief2.md" 2>&1); rc=$?
set -e
check "send refuses an unknown id" test "$rc" -eq 1 -a -n "$(contains "$out" 'unknown session nosuch-20260101000000' && echo y)"
check "a refused send for an unknown id leaves no copied brief" test "$(brief_count)" = "$before"

set +e
out=$("$client" send "$claude_id" --brief "$tmp/brief2.md" --force 2>&1); rc=$?
set -e
check "send refuses a claude-adapter session" test "$rc" -eq 1 -a -n "$(contains "$out" 'tui adapter only' && echo y)"
check "a refused send for a claude session leaves no copied brief" test "$(brief_count)" = "$before"

# a session with no adapter record: the launcher tells claude, anything else is refused (--force skips neither)
mv "$HOME/.remote-session/meta/$claude_id.adapter" "$tmp/claude.adapter"
set +e
out=$("$client" send "$claude_id" --brief "$tmp/brief2.md" --force 2>&1); rc=$?
set -e
mv "$tmp/claude.adapter" "$HOME/.remote-session/meta/$claude_id.adapter"
check "send with no adapter record reads a claude launcher as claude" test "$rc" -eq 1 -a -n "$(contains "$out" 'runs the claude adapter' && echo y)"
check "a refused send for an unrecorded claude session leaves no copied brief" test "$(brief_count)" = "$before"
mv "$HOME/.remote-session/meta/$idle_id.adapter" "$tmp/idle.adapter"
# a new second, so the brief name differs from the earlier send to this session
sleep 1
set +e
out=$("$client" send "$idle_id" --brief "$tmp/brief2.md" --force 2>&1); rc=$?
set -e
mv "$tmp/idle.adapter" "$HOME/.remote-session/meta/$idle_id.adapter"
check "send with no adapter record and an unreadable launcher is refused, --force or not" test "$rc" -eq 1 -a -n "$(contains "$out" 'no adapter record' && echo y)"
check "a refused send for an unrecorded session leaves no copied brief" test "$(brief_count)" = "$before"
check "send does not type into the unrecorded tui session" test "$(pane_of "$idle_id" | grep -c 'GOT:')" -eq 1

set +e
"$client" send "$idle_id" --brief "$tmp/does-not-exist.md" >/dev/null 2>&1; rc=$?
set -e
check "send refuses a missing brief file" test "$rc" -eq 2
set +e
"$client" send "$idle_id" >/dev/null 2>&1; rc=$?
set -e
check "send needs --brief" test "$rc" -eq 2
set +e
"$client" send 'not-an-id' --brief "$tmp/brief2.md" >/dev/null 2>&1; rc=$?
set -e
check "send refuses a malformed id" test "$rc" -eq 2

# an id collision must not touch the live session
rs=$HOME/.remote-session
echo first >"$tmp/dup1.md"
echo second >"$tmp/dup2.md"
export REMOTE_SESSION_AGENT_CMD=$tmp/bin/fake-tui
dup_stamp=20260102030405
FAKE_STAMP=$dup_stamp "$client" start --repo demo-repo --slug dup-start --brief "$tmp/dup1.md" --detach >"$tmp/out20" 2>/dev/null
dup_id=$(head -n 1 "$tmp/out20")
unset REMOTE_SESSION_AGENT_CMD
wait_pane "$dup_id" "❯" || true
dup_files() {
  local f
  for f in briefs/$dup_id.md briefs/$dup_id.prompt run/$dup_id.sh meta/$dup_id.repo meta/$dup_id.adapter; do
    [ -f "$rs/$f" ] || return 1
  done
}
dup_content() {
  cat "$rs/briefs/$dup_id.md" "$rs/briefs/$dup_id.prompt" "$rs/run/$dup_id.sh" "$rs/meta/$dup_id.repo" "$rs/meta/$dup_id.adapter"
}
content_before=$(dup_content)
set +e
FAKE_STAMP=$dup_stamp "$client" start --repo demo-repo --slug dup-start --brief "$tmp/dup2.md" --agent tui --agent-cmd "$tmp/bin/fake-tui" --detach >/dev/null 2>&1; rc=$?
set -e
check "a second start with the same id is refused" test "$rc" -ne 0
check "a refused duplicate start keeps every file of the running session" dup_files
check "a refused duplicate start keeps their content" test "$(dup_content)" = "$content_before"
set +e
out=$("$client" clean "$dup_id" 2>&1); rc=$?
set -e
check "clean still knows the session after a refused duplicate start" test "$rc" -ne 0 -a -n "$(contains "$out" 'still running' && echo y)"
# remote.sh alone: the abort trap must not exist yet when the id is taken
set +e
out=$({ cat "$here/adapters/tui.sh"; echo; cat "$here/remote.sh"; } | RS_X=1 bash -s -- start --repo-base "$tmp/base" --repo demo-repo --id "$dup_id" --base origin/main --adapter tui 2>&1); rc=$?
set -e
check "remote start refuses a taken id" test "$rc" -ne 0 -a -n "$(contains "$out" 'already exists' && echo y)"
check "remote start keeps the files of the session that owns the id" dup_files
check "remote start keeps their content" test "$(dup_content)" = "$content_before"

# two sends in the same second
echo first-send >"$tmp/send1.md"
echo second-send >"$tmp/send2.md"
FAKE_STAMP=$dup_stamp "$client" send "$idle_id" --brief "$tmp/send1.md" >/dev/null 2>&1
dup_brief=$rs/briefs/$idle_id-$dup_stamp.md
set +e
FAKE_STAMP=$dup_stamp "$client" send "$idle_id" --brief "$tmp/send2.md" >/dev/null 2>&1; rc=$?
set -e
check "a second send in the same second is refused" test "$rc" -ne 0
check "the refused send neither overwrites nor deletes the first brief" test "$(cat "$dup_brief" 2>/dev/null)" = first-send

# host fallback: the name is primary, the fallback only answers connect failures
primary=tester@testhost
fallback=fbuser@fbhost
export REMOTE_SESSION_HOST_FALLBACK=$fallback
echo "ssh: connect to host testhost port 22: No route to host" >"$tmp/stubfail/$primary"

only_fallback_after_probe() {
  # The log holds one primary probe, then only the fallback.
  [ "$(grep -cx "$primary" "$STUB_LOG")" -eq 1 ] && [ "$(head -n 1 "$STUB_LOG")" = "$primary" ] && [ -z "$(grep -vx -e "$primary" -e "$fallback" "$STUB_LOG")" ] && [ "$(grep -cx "$fallback" "$STUB_LOG")" -ge 2 ]
}

sleep 1
: >"$STUB_LOG"
id=$("$client" start --repo demo-repo --slug fb-demo --brief "$tmp/brief.md" --agent claude --detach 2>"$tmp/err6")
check "fallback: start works and prints the id" test -n "$(printf '%s' "$id" | grep -E '^fb-demo-[0-9]{14}$' || true)"
check "fallback: start prints the notice" contains "$(cat "$tmp/err6")" "using the fallback $fallback"
check "fallback: start uses the fallback for every call" only_fallback_after_probe
: >"$STUB_LOG"
out=$("$client" list 2>"$tmp/err7")
check "fallback: list shows the session" contains "$out" "$id"
check "fallback: list prints the notice" contains "$(cat "$tmp/err7")" "using the fallback $fallback"
check "fallback: list uses the fallback for every call" only_fallback_after_probe
: >"$STUB_LOG"
out=$("$client" attach "$id" 2>"$tmp/err8")
check "fallback: attach runs" contains "$out" "tmux attach -t '=rs-$id'"
check "fallback: attach prints the notice" contains "$(cat "$tmp/err8")" "using the fallback $fallback"
check "fallback: attach uses the fallback for every call" only_fallback_after_probe
"$tmp/bin/tmux" kill-session -t "=rs-$id"
git -C "$HOME/.remote-session/worktrees/$id" push -q origin "session/$id"
git -C "$tmp/base/demo-repo" fetch -q origin
: >"$STUB_LOG"
out=$("$client" clean "$id" 2>"$tmp/err9")
check "fallback: clean works" contains "$out" "cleaned $id"
check "fallback: clean prints the notice" contains "$(cat "$tmp/err9")" "using the fallback $fallback"
check "fallback: clean uses the fallback for every call" only_fallback_after_probe

rm "$tmp/stubfail/$primary"
: >"$STUB_LOG"
"$client" list >/dev/null 2>"$tmp/err11"
check "reachable primary: no notice" test ! -s "$tmp/err11"
check "reachable primary: fallback is never contacted" test -z "$(grep -x "$fallback" "$STUB_LOG" || true)"

echo "ssh: connect to host testhost port 22: Connection timed out" >"$tmp/stubfail/$primary"
echo "ssh: connect to host fbhost port 22: Connection refused" >"$tmp/stubfail/$fallback"
: >"$STUB_LOG"
set +e
out=$("$client" list 2>&1); rc=$?
set -e
check "both unreachable exits 1" test "$rc" -eq 1
check "both unreachable names the primary and its error" contains "$out" "$primary: ssh: connect to host testhost port 22: Connection timed out"
check "both unreachable names the fallback and its error" contains "$out" "$fallback: ssh: connect to host fbhost port 22: Connection refused"
rm "$tmp/stubfail/$fallback"

echo "$primary: Permission denied (publickey)." >"$tmp/stubfail/$primary"
: >"$STUB_LOG"
set +e
out=$("$client" list 2>&1); rc=$?
set -e
check "primary auth failure exits 1" test "$rc" -eq 1
check "primary auth failure shows the ssh error" contains "$out" "Permission denied"
check "primary auth failure does not touch the fallback" test -z "$(grep -x "$fallback" "$STUB_LOG" || true)"
rm "$tmp/stubfail/$primary"

for bad in 'nohost' 'a@b c' '-x@host' 'u@h;id' 'u@@h'; do
  set +e
  REMOTE_SESSION_HOST_FALLBACK=$bad "$client" list >/dev/null 2>&1; rc=$?
  set -e
  check "fallback '$bad' is refused" test "$rc" -eq 2
done
unset REMOTE_SESSION_HOST_FALLBACK

echo
if [ "$fails" -eq 0 ]; then
  echo "all passed"
else
  echo "$fails failed"
  exit 1
fi
