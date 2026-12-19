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
id=$("$client" start --repo demo-repo --brief "$tmp/brief.md" --detach 2>"$tmp/err1")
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
"$client" start --repo demo-repo --slug trust-demo --brief "$tmp/brief.md" --detach >"$tmp/out3" 2>"$tmp/err3"
id=$(head -n 1 "$tmp/out3")
err=$(cat "$tmp/err3")
check "trust dialog prints the attach hint" contains "$err" "remote-session attach $id"
check "trust dialog does not print the docs link as the URL" test -z "$(contains "$err" 'Remote Control URL: ' && echo y)"
rm -f "$HOME/.stub-trust"

# claude adapter, only a claude.ai session link is the URL
sleep 1
echo guide-first >"$HOME/.stub-mode"
"$client" start --repo demo-repo --slug guide-demo --brief "$tmp/brief.md" --detach >"$tmp/out4" 2>"$tmp/err4"
err=$(cat "$tmp/err4")
check "a security-guide link before the session link prints the session link" contains "$err" "Remote Control URL: https://$HOST_CLAUDE/code/session_abc-123_X"
check "the security-guide link is never the session URL" test -z "$(contains "$err" 'Remote Control URL: https://code.claude.com' && echo y)"

sleep 1
echo guide-only >"$HOME/.stub-mode"
"$client" start --repo demo-repo --slug guide-only --brief "$tmp/brief.md" --detach >"$tmp/out5" 2>"$tmp/err5"
err=$(cat "$tmp/err5")
check "only the security-guide link prints no URL" test -z "$(contains "$err" 'Remote Control URL: ' && echo y)"
check "only the security-guide link says no URL was found" contains "$err" "No URL in the pane"
rm -f "$HOME/.stub-mode"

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
id=$("$client" start --repo demo-repo --slug fb-demo --brief "$tmp/brief.md" --detach 2>"$tmp/err6")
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
