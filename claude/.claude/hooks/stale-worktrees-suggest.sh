#!/usr/bin/env bash
# SessionStart: list git worktrees that are clean and merged so the standing
# permission in KB `remove-merged-clean-worktrees` gets used instead of ignored.
# Local refs only (no fetch), silent on every failure, always exit 0.
set -uo pipefail

cat >/dev/null 2>&1 || true  # drain stdin JSON payload; not needed here

MAX_LISTED=4

toplevel="$(git rev-parse --show-toplevel 2>/dev/null)" || exit 0
[[ -n "$toplevel" ]] || exit 0

default_ref=""
origin_head="$(git symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null || true)"
for candidate in "$origin_head" refs/remotes/origin/main refs/remotes/origin/master; do
  [[ -n "$candidate" ]] || continue
  if git rev-parse --verify -q "$candidate^{commit}" >/dev/null 2>&1; then
    default_ref="$candidate"
    break
  fi
done
[[ -n "$default_ref" ]] || exit 0
default_tip="$(git rev-parse --verify -q "$default_ref^{commit}" 2>/dev/null)" || exit 0

removable=()
kept=0

# Judge one worktree block. Globals: path head branch skip (locked, prunable, bare).
classify() {
  [[ -n "$path" ]] || return 0
  [[ "$path" == "$toplevel" ]] && return 0
  [[ "$skip" == 1 ]] && return 0
  [[ -d "$path" ]] || return 0

  local dirty merged=0 track
  if ! dirty="$(git -C "$path" status --porcelain 2>/dev/null)" || [[ -n "$dirty" ]]; then
    kept=$((kept+1))
    return 0
  fi
  # HEAD equal to the tip is indistinguishable from a just-created worktree: not merged.
  if [[ -n "$head" && "$head" != "$default_tip" ]] && git merge-base --is-ancestor "$head" "$default_ref" 2>/dev/null; then
    merged=1
  elif [[ -n "$branch" ]]; then
    track="$(git for-each-ref --format='%(upstream:track)' "refs/heads/$branch" 2>/dev/null || true)"
    [[ "$track" == "[gone]" ]] && merged=1
  fi
  if [[ "$merged" == 1 ]]; then
    removable+=("$path"$'\t'"$branch")
  else
    kept=$((kept+1))
  fi
}

path=""; head=""; branch=""; skip=0; index=0
while IFS= read -r line || [[ -n "$line" ]]; do
  if [[ -z "$line" ]]; then
    if [[ -n "$path" ]]; then
      [[ "$index" -gt 0 ]] && classify
      index=$((index+1))
    fi
    path=""; head=""; branch=""; skip=0
    continue
  fi
  case "$line" in
    "worktree "*) path="${line#worktree }" ;;
    "HEAD "*) head="${line#HEAD }" ;;
    "branch "*) branch="${line#branch refs/heads/}" ;;
    bare|locked*|prunable*) skip=1 ;;
  esac
done < <(git worktree list --porcelain 2>/dev/null; echo)

[[ "${#removable[@]}" -gt 0 ]] || exit 0

echo "## Removable git worktrees (clean and merged). Standing permission: remove without asking"
listed=0
for entry in "${removable[@]}"; do
  if [[ "$listed" -ge "$MAX_LISTED" ]]; then
    echo "- ... and $(( ${#removable[@]} - MAX_LISTED )) more: see git worktree list"
    break
  fi
  wt_path="${entry%%$'\t'*}"
  wt_branch="${entry#*$'\t'}"
  quoted_path="$(printf '%q' "$wt_path")"
  if [[ -n "$wt_branch" ]]; then
    echo "- $wt_path ($wt_branch)"
    echo "  git worktree remove $quoted_path && git branch -d $(printf '%q' "$wt_branch")"
  else
    echo "- $wt_path (detached)"
    echo "  git worktree remove $quoted_path"
  fi
  listed=$((listed+1))
done
echo "Then: git worktree prune"
[[ "$kept" -gt 0 ]] && echo "$kept other worktree(s) are dirty, unpushed or unmerged: ask before touching them."
echo "A squash-merged branch is not an ancestor: check gh pr list --state merged --head <branch> before treating it as merged."
exit 0
