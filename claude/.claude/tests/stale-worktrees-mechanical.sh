#!/usr/bin/env bash
# Mechanical test for stale-worktrees-suggest.sh (SessionStart).
# Every case builds a throwaway bare origin + clone under a temp dir, so nothing
# outside $TMPROOT is touched. The hook must list only worktrees that are clean
# and merged (ancestor of the default branch, or upstream gone), count the rest,
# never list the session's own worktree, and stay silent outside a git repo.
set -uo pipefail
PASS=0; FAIL=0
ok()  { echo "PASS: $1"; PASS=$((PASS+1)); }
bad() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }

HOOKS_DIR="${CLAUDE_HOOKS_DIR:-$HOME/.claude/hooks}"
HOOK="$HOOKS_DIR/stale-worktrees-suggest.sh"

TMPROOT=$(mktemp -d)
cleanup() { rm -rf "$TMPROOT"; }
trap cleanup EXIT

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null

# new_repo <name>: bare origin with main pushed, clone at $REPO with origin/HEAD set.
new_repo() {
  local base="$TMPROOT/$1"
  mkdir -p "$base"
  git init -q --bare -b main "$base/origin.git"
  git clone -q "$base/origin.git" "$base/repo" 2>/dev/null
  REPO="$(cd "$base/repo" && pwd -P)"
  git -C "$REPO" checkout -q -b main 2>/dev/null
  git -C "$REPO" commit -q --allow-empty -m init
  git -C "$REPO" push -q -u origin main 2>/dev/null
  git -C "$REPO" remote set-head origin main >/dev/null 2>&1
  WT_BASE="$base/wt"
  mkdir -p "$WT_BASE"
}

# advance_main: one new commit on origin's default branch, so worktrees made at the old tip are strictly behind it.
advance_main() {
  git -C "$REPO" commit -q --allow-empty -m "advance main"
  git -C "$REPO" push -q origin main 2>/dev/null
}

# run_hook <cwd>; sets OUT and RC
run_hook() {
  OUT=$(cd "$1" && printf '{"hook_event_name":"SessionStart"}' | bash "$HOOK" 2>&1)
  RC=$?
}

echo "=== T1: no extra worktrees prints nothing ==="
new_repo t1
run_hook "$REPO"
[[ -z "$OUT" && "$RC" -eq 0 ]] && ok "T1: silent with only the main checkout" || bad "T1: rc=$RC out=$OUT"

echo "=== T2: clean worktree on a merged branch is REMOVABLE ==="
new_repo t2
git -C "$REPO" worktree add -q -b feat/done "$WT_BASE/done" main 2>/dev/null
advance_main
run_hook "$REPO"
if [[ "$RC" -eq 0 ]] && grep -q "Removable git worktrees" <<<"$OUT" \
   && grep -qF -- "- $(cd "$WT_BASE/done" && pwd -P) (feat/done)" <<<"$OUT" \
   && grep -q "git branch -d feat/done" <<<"$OUT"; then
  ok "T2: lists path, branch and branch -d command"
else
  bad "T2: rc=$RC out=$OUT"
fi
[[ $(wc -l <<<"$OUT") -lt 15 ]] && ok "T2b: output under 15 lines" || bad "T2b: too long: $OUT"

echo "=== T3: dirty worktree on a merged branch is counted, not listed ==="
new_repo t3
git -C "$REPO" worktree add -q -b feat/dirty "$WT_BASE/dirty" main 2>/dev/null
git -C "$REPO" worktree add -q -b feat/clean "$WT_BASE/clean" main 2>/dev/null
echo scratch > "$WT_BASE/dirty/untracked.txt"
advance_main
run_hook "$REPO"
if grep -q "feat/clean" <<<"$OUT" && ! grep -q "feat/dirty" <<<"$OUT" \
   && grep -q "1 other worktree(s) are dirty, unpushed or unmerged" <<<"$OUT"; then
  ok "T3: untracked file keeps the worktree off the list and counts it"
else
  bad "T3: out=$OUT"
fi

echo "=== T4: clean worktree with an unmerged commit is not listed ==="
new_repo t4
git -C "$REPO" worktree add -q -b feat/ahead "$WT_BASE/ahead" main 2>/dev/null
git -C "$WT_BASE/ahead" commit -q --allow-empty -m "unmerged work"
run_hook "$REPO"
[[ -z "$OUT" && "$RC" -eq 0 ]] && ok "T4: silent when the only extra worktree is unmerged" || bad "T4: rc=$RC out=$OUT"

echo "=== T5: detached HEAD at an ancestor of the default branch is listed ==="
new_repo t5
git -C "$REPO" worktree add -q --detach "$WT_BASE/detached" main 2>/dev/null
advance_main
run_hook "$REPO"
if grep -qF -- "- $(cd "$WT_BASE/detached" && pwd -P) (detached)" <<<"$OUT" && ! grep -q "branch -d" <<<"$OUT"; then
  ok "T5: detached listed without a branch command"
else
  bad "T5: out=$OUT"
fi

echo "=== T6: upstream gone is listed ==="
new_repo t6
git -C "$REPO" worktree add -q -b feat/gone "$WT_BASE/gone" main 2>/dev/null
git -C "$WT_BASE/gone" commit -q --allow-empty -m "squash-merged elsewhere"
git -C "$WT_BASE/gone" push -q -u origin feat/gone 2>/dev/null
git -C "$REPO" push -q origin --delete feat/gone 2>/dev/null
git -C "$REPO" fetch -q --prune origin 2>/dev/null
run_hook "$REPO"
if grep -q "(feat/gone)" <<<"$OUT"; then
  ok "T6: gone upstream makes a clean worktree removable"
else
  bad "T6: out=$OUT"
fi

echo "=== T7: the session's own worktree is never listed ==="
new_repo t7
git -C "$REPO" worktree add -q -b feat/mine "$WT_BASE/mine" main 2>/dev/null
advance_main
run_hook "$WT_BASE/mine"
[[ -z "$OUT" && "$RC" -eq 0 ]] && ok "T7: silent when cwd is the only removable worktree" || bad "T7: rc=$RC out=$OUT"
mkdir -p "$WT_BASE/mine/sub"
run_hook "$WT_BASE/mine/sub"
[[ -z "$OUT" && "$RC" -eq 0 ]] && ok "T7b: silent from a subdirectory of it" || bad "T7b: rc=$RC out=$OUT"

echo "=== T8: locked worktree is skipped ==="
new_repo t8
git -C "$REPO" worktree add -q -b feat/locked "$WT_BASE/locked" main 2>/dev/null
git -C "$REPO" worktree lock "$WT_BASE/locked" 2>/dev/null
advance_main
run_hook "$REPO"
[[ -z "$OUT" && "$RC" -eq 0 ]] && ok "T8: locked worktree not listed" || bad "T8: rc=$RC out=$OUT"

echo "=== T9: non-git cwd prints nothing and exits 0 ==="
NOGIT="$TMPROOT/not-a-repo"
mkdir -p "$NOGIT"
run_hook "$NOGIT"
[[ -z "$OUT" && "$RC" -eq 0 ]] && ok "T9: silent outside a git repo" || bad "T9: rc=$RC out=$OUT"

echo "=== T10: repo without an origin default branch prints nothing ==="
mkdir -p "$TMPROOT/t10"
git init -q -b main "$TMPROOT/t10/repo"
git -C "$TMPROOT/t10/repo" commit -q --allow-empty -m init
git -C "$TMPROOT/t10/repo" worktree add -q -b feat/x "$TMPROOT/t10/wt" main 2>/dev/null
run_hook "$TMPROOT/t10/repo"
[[ -z "$OUT" && "$RC" -eq 0 ]] && ok "T10: silent with no origin ref" || bad "T10: rc=$RC out=$OUT"

echo "=== T11: finishes in under 2 seconds with several worktrees ==="
new_repo t11
for i in 1 2 3 4 5; do
  git -C "$REPO" worktree add -q -b "feat/w$i" "$WT_BASE/w$i" main 2>/dev/null
done
advance_main
START=$(date +%s)
run_hook "$REPO"
ELAPSED=$(( $(date +%s) - START ))
if [[ "$ELAPSED" -lt 2 ]] && [[ $(wc -l <<<"$OUT") -lt 15 ]] && grep -q "and 1 more" <<<"$OUT"; then
  ok "T11: ${ELAPSED}s, output capped under 15 lines for 5 removable worktrees"
else
  bad "T11: ${ELAPSED}s out=$OUT"
fi

echo "=== T12: worktree at the default tip is kept, one strictly behind is listed ==="
new_repo t12
git -C "$REPO" worktree add -q -b feat/behind "$WT_BASE/behind" main 2>/dev/null
advance_main
git -C "$REPO" worktree add -q -b feat/fresh "$WT_BASE/fresh" main 2>/dev/null
run_hook "$REPO"
if grep -q "(feat/behind)" <<<"$OUT" && ! grep -q "feat/fresh" <<<"$OUT" \
   && grep -q "1 other worktree(s) are dirty, unpushed or unmerged" <<<"$OUT"; then
  ok "T12: fresh worktree at the tip not listed but counted; strictly-behind one listed"
else
  bad "T12: out=$OUT"
fi

echo "=== T13: only a fresh worktree at the tip prints nothing ==="
new_repo t13
git -C "$REPO" worktree add -q -b feat/fresh "$WT_BASE/fresh" main 2>/dev/null
run_hook "$REPO"
[[ -z "$OUT" && "$RC" -eq 0 ]] && ok "T13: silent for a just-created worktree" || bad "T13: rc=$RC out=$OUT"

echo ""
echo "=================================="
echo "RESULT: $PASS passed, $FAIL failed"
echo "=================================="
exit $FAIL
