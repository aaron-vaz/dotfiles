#!/usr/bin/env bash
# Real-model smoke test of kb_semantic.py against a small synthetic knowledge base.
# Needs setup-semantic.sh to have run. The index goes to a temporary cache; only
# the downloaded model is reused. Prints the cold build time.

set -euo pipefail

script_dir="$(cd "$(dirname "$0")" && pwd)"
python="${KB_SEMANTIC_PYTHON:-$HOME/.local/share/agent-kb/venv/bin/python}"
models="${KB_SEMANTIC_CACHE:-$HOME/.cache/agent-kb}/models"
[[ -x "$python" && -d "$models" ]] || { echo "not installed - run $script_dir/setup-semantic.sh" >&2; exit 1; }

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/home" "$tmp/tmp" "$tmp/cache" "$tmp/kb/entries" "$tmp/kb/private"
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR
export GIT_CONFIG_GLOBAL=/dev/null GIT_CEILING_DIRECTORIES="$tmp"
cd "$tmp"
ln -s "$models" "$tmp/cache/models"

entry() {
  printf -- '---\nname: %s\ndescription: %s\ntype: knowledge\nstatus: active\ntags: []\n---\n## Notes\n%s\n' \
    "$1" "$2" "$3" > "$tmp/kb/entries/$1.md"
}
entry puncture-repair "Mending a punctured inner tube" \
  "Lever the tyre off the rim, find the hole, roughen the rubber, glue on a patch and reinflate."
entry sourdough-starter "Keeping a sourdough starter alive" \
  "Feed equal weights of flour and water daily and keep the jar somewhere warm."
entry houseplant-watering "How often to water houseplants" \
  "Let the top of the soil dry out, then soak the pot and let it drain."
entry backup-rotation "Rotating backup drives" \
  "Keep three copies on two kinds of media with one stored off site, and test a restore."
entry tent-storage "Storing a tent over winter" \
  "Dry the fabric completely before packing it loosely, or mildew will ruin the coating."

semantic() {
  HOME="$tmp/home" TMPDIR="$tmp/tmp" KB_SEMANTIC_CACHE="$tmp/cache" KB_SEMANTIC_EMBEDDER="" \
    "$python" -B "$script_dir/kb_semantic.py" "$@" --kb-root "$tmp/kb" --private-dir "$tmp/kb/private"
}

SECONDS=0
semantic rebuild
echo "cold build: ${SECONDS}s (whole seconds, includes model load)"
TIMEFORMAT='cold build precise: %Rs'
time semantic rebuild > /dev/null

# No content word is shared with the intended entry, so keyword ranking alone cannot find it.
query="my bicycle wheel has gone flat"
results=$(HOME="$tmp/home" TMPDIR="$tmp/tmp" KB_SEMANTIC_CACHE="$tmp/cache" KB_SEMANTIC_EMBEDDER="" \
  "$python" -B "$script_dir/kb_semantic.py" search --kb-root "$tmp/kb" --private-dir "$tmp/kb/private" \
  --mode hybrid --json -- "$query")
top=$(printf '%s' "$results" | "$python" -B -c 'import json,sys; print(json.load(sys.stdin)["results"][0]["slug"])')
[[ "$top" == "puncture-repair" ]] || { echo "FAIL: top result was $top" >&2; exit 1; }
echo "PASS: paraphrase query found $top"
