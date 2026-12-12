#!/usr/bin/env bash
# SessionStart: list git worktrees that are clean and merged so the standing
# permission in KB `remove-merged-clean-worktrees` gets used instead of ignored.
# Merged means HEAD reaches the default branch through a merge's side parent: a
# HEAD on its first-parent line has no commits of its own, so it may be a new
# worktree in use. Fast-forward and rebase merges are therefore not listed.
# A gone upstream does not prove a merge, so it is listed apart.
# Local refs only (no fetch), silent on every failure, always exit 0.
set -uo pipefail

cat >/dev/null 2>&1 || true  # drain stdin JSON payload; not needed here

# With both groups full and the kept line, output stays under 15 lines.
MAX_LISTED=3
MAX_VERIFY=2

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
removable=()
verify=()
kept=0

fp_loaded=0
first_parents=""
# True when $head is on the default ref's first-parent line. Listed once, on
# first need. A failed listing counts as on the line, so the worktree is kept.
on_first_parent_line() {
  if [[ "$fp_loaded" == 0 ]]; then
    first_parents="$(git rev-list --first-parent "$default_ref" 2>/dev/null)" || first_parents=""
    fp_loaded=1
  fi
  [[ -z "$first_parents" || "$first_parents" == *"$head"* ]]
}

# Judge one worktree block. Globals: path head branch skip (locked, prunable, bare).
classify() {
  [[ -n "$path" ]] || return 0
  [[ "$path" == "$toplevel" ]] && return 0
  [[ "$skip" == 1 ]] && return 0
  [[ -d "$path" ]] || return 0

  local dirty track
  if ! dirty="$(git -C "$path" status --porcelain 2>/dev/null)" || [[ -n "$dirty" ]]; then
    kept=$((kept+1))
    return 0
  fi
  # A HEAD on the first-parent line (the tip, or a stale start point) is
  # indistinguishable from a just-created worktree: not merged.
  if [[ -n "$head" ]] && git merge-base --is-ancestor "$head" "$default_ref" 2>/dev/null && ! on_first_parent_line; then
    removable+=("$path"$'\t'"$branch")
    return 0
  fi
  track=""
  [[ -n "$branch" ]] && track="$(git for-each-ref --format='%(upstream:track)' "refs/heads/$branch" 2>/dev/null || true)"
  if [[ "$track" == "[gone]" ]]; then
    verify+=("$path ($branch)")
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

[[ $(( ${#removable[@]} + ${#verify[@]} )) -gt 0 ]] || exit 0

# Length checks guard every loop: bash 3.2 treats an empty array as unbound.
if [[ "${#removable[@]}" -gt 0 ]]; then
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
fi
if [[ "${#verify[@]}" -gt 0 ]]; then
  echo "## Upstream gone, merge not proven: remove only if gh pr list --state merged --head <branch> shows a PR, else ask"
  listed=0
  for entry in "${verify[@]}"; do
    if [[ "$listed" -ge "$MAX_VERIFY" ]]; then
      echo "- ... and $(( ${#verify[@]} - MAX_VERIFY )) more upstream-gone: see git branch -vv"
      break
    fi
    echo "- $entry"
    listed=$((listed+1))
  done
fi
[[ "$kept" -gt 0 ]] && echo "$kept other worktree(s) are dirty, unpushed or unmerged: ask before touching them."
exit 0
