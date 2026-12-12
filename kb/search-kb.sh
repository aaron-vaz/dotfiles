#!/usr/bin/env bash
# search-kb.sh — Search the Claude Code knowledge base
# Usage: search-kb.sh [--tag TAG] [--type TYPE] [--project NAME] [--status STATUS]
#                     [--brief|--medium|--full] [--section HEADING]
#                     [--no-private|--only-private] [--limit N] [--include-archive]
#                     [--exact] [--include-plans] [QUERY]
#        search-kb.sh --semantic|--hybrid [--json] [filters] [--limit N] QUERY
#        search-kb.sh --rebuild-semantic
#        search-kb.sh --usage
# TYPE is the frontmatter `type:` field — one of: user, preference, feedback, project, reference, knowledge, plan.
# See ~/.agents/kb/TEMPLATE-feedback.md for the feedback/user/reference entry shape.
#
# Disclosure layers (cheapest first — escalate only when the layer above is not enough):
#   --brief    one line per entry: date | slug | [tags] | description   (default)
#   --medium   the brief line, then the entry's `## ` headings (indented two
#              spaces), then its file size in KB
#   --section  only the section(s) whose `## ` heading contains HEADING
#              (case-insensitive substring), from the heading line up to the next
#              `## ` or `# ` heading or EOF. Sub-headings (`###`) stay inside the
#              section. Every matched entry that has such a section is printed,
#              each preceded by a `=== slug ===` header line (and the private
#              banner for private entries); entries with no matching section are
#              skipped, and if none has one a note goes to stderr (exit 0). An
#              entry with several matching headings prints all of them.
#   --full     the whole file
#
# A QUERY that is exactly one entry's slug (basename minus .md; surrounding space
# ignored) is a bounded read of that entry alone, in any output mode and under
# --exact too; a slug held by both stores returns both. If the filters exclude it,
# one note goes to stderr and nothing is searched (exit 0). Archived slugs need
# --include-archive (and sqlite3).
#
# Entries with `type: plan` are left out of listings and searches unless
# --include-plans or --type plan is given; an exact slug read still returns them.
#
# --semantic / --hybrid hand the QUERY to kb_semantic.py (beside this script), run
# by KB_SEMANTIC_PYTHON (default ~/.local/share/agent-kb/venv/bin/python); its
# output and exit code pass through. They return passages, so they reject
# --full/--medium/--section/--exact; --json is only for them. --rebuild-semantic
# rebuilds that backend's index. A missing backend exits 3 (kb/setup-semantic.sh
# installs it) rather than answering from keyword search.
#
# Otherwise QUERY is ranked full text search (SQLite FTS5, porter stemming, so "tests" finds
# "testing"). Each whitespace-separated term is cut down to [A-Za-z0-9] tokens, and
# the tokens are OR-joined: an entry matches if ANY term does, and bm25 ranks the
# entries with the most (and rarest) terms first. Entries are indexed per "## "
# section, the name/slug/description/tags weigh 3x body text, and an entry scores
# as its best section. Ties go newest first. At most --limit N results (default
# 10) are printed after the filters apply. Listings without a QUERY are newest
# first and uncapped. Zero hits print one stderr line and then the brief listing of
# every entry that passes the filters (whatever the output mode), exit 0.
#   --exact            the old literal search instead: every term must match (AND,
#                      any order, case-insensitive, not a regex) against the index
#                      row, with BODY-only matches ranked last. Live entries only;
#                      uncapped unless --limit is given; no fallback listing.
#   --include-archive  also search the archived entries (see the layout below). Archived
#                      rows are tagged "[archived]" after the slug, are exempt from
#                      the --status filter, and keep the private marker/banner.
#                      Only meaningful with a QUERY (and not with --exact).
# The FTS index is $KB_ROOT/index.db, built from every entry of both stores, live and
# archived, and rebuilt with the same staleness rule as index.tsv (built lazily, on
# the first QUERY after a change; --rebuild-index forces it).
#
# Usage log: --full and --section append `timestamp<TAB>slug<TAB>visibility` per
# entry printed to $KB_ROOT/usage.log (override: KB_USAGE_LOG). Logging can never
# fail or alter a search. --brief/--medium never write it.
# --usage prints open counts per slug (most opened first), then the active
# entries that have never been opened.
#
# Two entry stores:
#   entries/   public  — safe to track in the (public) dotfiles repo
#   private/   private — never tracked, never symlinked into a repo. Anything
#                        naming an employer, a private product, internal hosts,
#                        or a private repo's internals lives here.
#
# Which files of a store S are entries (this allowlist and no others; it matches
# store_dirs and EXCLUDED_NAMES in kbentry.py):
#   live      S/*.md  S/rules/*.md  S/projects/*/*.md
#   archived  S/archive/*.md  S/archive/rules/*.md  S/archive/projects/*/*.md
# plus, archived, $KB_ROOT/archive/entries/*.md and $KB_ROOT/archive/private/*.md.
# Never S/sources/, deeper folders, hidden names, AGENTS.md or README.md.
# Column 8 of index.tsv is the path relative to the store root; an entry's slug is
# always its file name minus .md, wherever it is filed.
#
# Private entries are INCLUDED BY DEFAULT and marked with a `*` in brief/medium
# output. Excluding them by default would recreate the failure this split was
# made to prevent: knowledge existing where search cannot see it, so advice gets
# given in ignorance of decisions already recorded. Use --no-private when the
# output is headed somewhere public (a PR comment, an issue, a shared doc).

set -euo pipefail

KB_ROOT="$(cd "$(dirname "$0")" && pwd)"
PUBLIC_DIR="$KB_ROOT/entries"
PRIVATE_DIR="${KB_PRIVATE_DIR:-$KB_ROOT/private}"
INDEX="$KB_ROOT/index.tsv"
INDEX_DB="$KB_ROOT/index.db"
ARCHIVE_PUBLIC_DIR="$KB_ROOT/archive/entries"
ARCHIVE_PRIVATE_DIR="$KB_ROOT/archive/private"
# Bump when the index.db schema or chunking changes: forces a rebuild.
DB_SCHEMA=2
# An index.tsv with any other header line is from another layout and is rebuilt.
TSV_HEADER=$'date\tstatus\tproject\ttags\tname\ttype\tdescription\tpath\tvisibility'
USAGE_LOG="${KB_USAGE_LOG:-$KB_ROOT/usage.log}"

# Defaults
TAG=""
TYPE=""
PROJECT=""
STATUS="active"
MODE="brief"  # brief | medium | full
SECTION=""  # non-empty = print only the matching section(s); wins over MODE
VISIBILITY=""  # "" = both | public | private
REBUILD=false
LIST_TAGS=false
LIST_PROJECTS=false
USAGE=false
QUERY=""
EXACT=false
INCLUDE_ARCHIVE=false
INCLUDE_PLANS=false
SEMANTIC=false
HYBRID=false
JSON=false
REBUILD_SEMANTIC=false
LIMIT=""  # "" = 10 for ranked search, uncapped for --exact

while [[ $# -gt 0 ]]; do
  case $1 in
    --tag)           TAG="$2"; shift 2 ;;
    --type)          TYPE="$2"; shift 2 ;;
    --project)       PROJECT="$2"; shift 2 ;;
    --status)        STATUS="$2"; shift 2 ;;
    --all)           STATUS=""; shift ;;
    --full)          MODE="full"; shift ;;
    --medium)        MODE="medium"; shift ;;
    --brief)         MODE="brief"; shift ;;
    --section)       SECTION="$2"; shift 2 ;;
    --usage)         USAGE=true; shift ;;
    --no-private)    VISIBILITY="public"; shift ;;
    --only-private)  VISIBILITY="private"; shift ;;
    --rebuild-index) REBUILD=true; shift ;;
    --exact)         EXACT=true; shift ;;
    --include-archive) INCLUDE_ARCHIVE=true; shift ;;
    --include-plans) INCLUDE_PLANS=true; shift ;;
    --semantic)      SEMANTIC=true; shift ;;
    --hybrid)        HYBRID=true; shift ;;
    --json)          JSON=true; shift ;;
    --rebuild-semantic) REBUILD_SEMANTIC=true; shift ;;
    --limit)         LIMIT="$2"; shift 2 ;;
    --list-tags)     LIST_TAGS=true; shift ;;
    --list-projects) LIST_PROJECTS=true; shift ;;
    --)              shift; QUERY="$*"; break ;;
    -*)              echo "Unknown option: $1" >&2; exit 1 ;;
    *)               QUERY="${QUERY:+$QUERY }$1"; shift ;;
  esac
done

[[ -z "$LIMIT" || "$LIMIT" =~ ^[1-9][0-9]*$ ]] || { echo "--limit needs a positive number" >&2; exit 1; }

usage_error() { echo "$1" >&2; exit 2; }

[[ "$SEMANTIC" == true && "$HYBRID" == true ]] && usage_error "--semantic and --hybrid are mutually exclusive"
SEMANTIC_MODE=""
[[ "$SEMANTIC" == true ]] && SEMANTIC_MODE="semantic"
[[ "$HYBRID" == true ]] && SEMANTIC_MODE="hybrid"
[[ "$JSON" == true && -z "$SEMANTIC_MODE" ]] && usage_error "--json needs --semantic or --hybrid"

# Delegation happens before any index work: the backend keeps its own index, and a
# failure here must never turn into keyword output.
if [[ -n "$SEMANTIC_MODE" || "$REBUILD_SEMANTIC" == true ]]; then
  if [[ "$REBUILD_SEMANTIC" == true ]]; then
    [[ -z "$SEMANTIC_MODE" && -z "$QUERY" ]] || usage_error "--rebuild-semantic takes no search mode or QUERY"
    backend_args=(rebuild --kb-root "$KB_ROOT" --private-dir "$PRIVATE_DIR")
  else
    [[ "$MODE" == "brief" && -z "$SECTION" && "$EXACT" == false ]] || \
      usage_error "--$SEMANTIC_MODE returns passages: drop --full/--medium/--section/--exact and read an entry with its slug"
    [[ "$QUERY" == *[![:space:]]* ]] || usage_error "--$SEMANTIC_MODE needs a QUERY"
    backend_args=(search --kb-root "$KB_ROOT" --private-dir "$PRIVATE_DIR" --mode "$SEMANTIC_MODE")
    [[ "$JSON" == true ]] && backend_args+=(--json)
    [[ -n "$LIMIT" ]] && backend_args+=(--limit "$LIMIT")
    [[ -n "$TAG" ]] && backend_args+=(--tag "$TAG")
    [[ -n "$TYPE" ]] && backend_args+=(--type "$TYPE")
    [[ -n "$PROJECT" ]] && backend_args+=(--project "$PROJECT")
    if [[ -n "$STATUS" ]]; then backend_args+=(--status "$STATUS"); else backend_args+=(--all); fi
    [[ -n "$VISIBILITY" ]] && backend_args+=(--visibility "$VISIBILITY")
    [[ "$INCLUDE_PLANS" == true ]] && backend_args+=(--include-plans)
    [[ "$INCLUDE_ARCHIVE" == true ]] && backend_args+=(--include-archive)
    backend_args+=(-- "$QUERY")
  fi
  semantic_python="${KB_SEMANTIC_PYTHON:-$HOME/.local/share/agent-kb/venv/bin/python}"
  if [[ ! -f "$semantic_python" || ! -x "$semantic_python" || ! -f "$KB_ROOT/kb_semantic.py" ]]; then
    echo "semantic search is not installed (need $semantic_python and $KB_ROOT/kb_semantic.py) - run kb/setup-semantic.sh from the dotfiles repo" >&2
    exit 3
  fi
  exec "$semantic_python" "$KB_ROOT/kb_semantic.py" "${backend_args[@]}"
fi

# Sets FOLDERS to the folders of one store that the allowlist reads, existing or not.
#   $1=store dir  $2=live|archive|flat (flat = the top only, for $KB_ROOT/archive/)
# It sets a global instead of printing: a writer with a child of its own gets SIGCHLD
# while blocked on a pipe, and bash 3.2 then drops the line ("Interrupted system call").
set_folders() {
  local root="$1"
  [[ "$2" == archive ]] && root="$1/archive"
  FOLDERS=("$root")
  [[ "$2" == flat ]] && return 0
  # A glob skips hidden names. With no project folder it stays literal, which the
  # callers' -d and -f guards drop.
  FOLDERS+=("$root/rules" "$root"/projects/*)
}

# Entry files of one store, one path per line. $1, $2 as set_folders.
corpus_files() {
  local folder f
  set_folders "$1" "$2"
  for folder in "${FOLDERS[@]}"; do
    for f in "$folder"/*.md; do
      [[ -f "$f" ]] || continue
      case "${f##*/}" in AGENTS.md|README.md) continue ;; esac
      echo "$f"
    done
  done
}

# Existing folders whose mtime shows that an entry was added, moved or deleted: the
# ones corpus_files reads, plus their parents (a renamed project folder changes only
# its parent's mtime). $1, $2 as set_folders.
corpus_dirs() {
  local folder
  set_folders "$1" "$2"
  case "$2" in
    live)    FOLDERS+=("$1/projects") ;;
    archive) FOLDERS+=("$1/archive/projects") ;;
  esac
  for folder in "${FOLDERS[@]}"; do
    [[ ! -d "$folder" ]] || echo "$folder"
  done
}

# $1 = an index file, then "store dir" "mode" pairs. Sets CORPUS_COUNT to the number
# of entry files and CORPUS_NEWER to the files and folders newer than the index.
scan_corpus() {
  local index="$1" path
  local paths=()
  shift
  CORPUS_COUNT=0
  CORPUS_NEWER=""
  while [[ $# -gt 0 ]]; do
    while IFS= read -r path; do
      paths+=("$path")
      CORPUS_COUNT=$((CORPUS_COUNT + 1))
    done < <(corpus_files "$1" "$2")
    while IFS= read -r path; do
      paths+=("$path")
    done < <(corpus_dirs "$1" "$2")
    shift 2
  done
  [[ ${#paths[@]} -gt 0 ]] || return 0
  # -L is required: entries/ is a symlink into the dotfiles repo, and plain find
  # does not follow it. || true: with no index yet, find fails on the missing
  # -newer reference, and under set -e that killed a first run silently.
  CORPUS_NEWER=$(find -L "${paths[@]}" -maxdepth 0 -newer "$index" 2>/dev/null || true)
}

# Moves a built index into place with the mtime of a marker file made before the
# build listed the entries, so anything moved while it ran is newer than the index.
#   $1=built file  $2=index  $3=marker
publish_index() {
  touch -r "$3" "$1"
  mv "$1" "$2"
  rm -f "$3"
}

# Build TSV index from YAML frontmatter.
# Column 8 is the path relative to the store root; column 9 carries visibility,
# which is what resolves the path back to a directory. The slug is the basename
# minus .md.
build_index() {
  local tmpfile marker
  tmpfile=$(mktemp)
  marker=$(mktemp)
  printf '%s\n' "$TSV_HEADER" > "$tmpfile"
  local dir visibility
  for dir in "$PUBLIC_DIR" "$PRIVATE_DIR"; do
    [[ -d "$dir" ]] || continue
    visibility="public"
    [[ "$dir" == "$PRIVATE_DIR" ]] && visibility="private"
    while IFS= read -r f; do
      local frontmatter date status project tags name type description
      frontmatter=$(awk '/^---$/{found++; next} found==1{print}' "$f")
      date=$(echo        "$frontmatter" | grep '^date:'        | sed 's/date: *//'        || true)
      status=$(echo      "$frontmatter" | grep '^status:'      | sed 's/status: *//'       || true)
      project=$(echo     "$frontmatter" | grep '^project:'     | sed 's/project: *//'      || true)
      tags=$(echo        "$frontmatter" | grep '^tags:'        | sed 's/tags: *\[//;s/\]//' || true)
      name=$(echo        "$frontmatter" | grep '^name:'        | sed 's/name: *"*//;s/"$//' || true)
      type=$(echo        "$frontmatter" | grep '^type:'        | sed 's/type: *//'          || true)
      description=$(echo "$frontmatter" | grep '^description:' | sed 's/description: *"*//;s/"$//' || true)
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
        "$date" "$status" "$project" "$tags" "$name" "$type" "$description" \
        "${f#"$dir"/}" "$visibility"
    done < <(corpus_files "$dir" live)
  done >> "$tmpfile"
  publish_index "$tmpfile" "$INDEX" "$marker"
}

# Emit SQL that fills the index.db tables from the entries of one store.
# $1=dir $2=visibility $3=archived (0|1) $4=corpus_files mode. One entries row per file (the index.tsv
# columns plus archived) and one chunks row per "## " section, split again every
# ~1800 chars. Every chunk carries the entry's name/slug/description/tags in its own
# "meta" column so the query can weight them above body text. Frontmatter parsing
# mirrors build_index; ''-doubling is the only escaping a SQL string literal needs.
emit_db_sql() {
  [[ -d "$1" ]] || return 0
  # BSD xargs runs nothing on empty input (GNU would run awk with no files).
  corpus_files "$1" "$4" | tr '\n' '\0' | KB_STORE="$1" xargs -0 awk -v vis="$2" -v arch="$3" -v q="'" '
    function esc(s) { gsub(q, q q, s); return s }
    function insert_chunk(text) {
      if (!meta_done) {
        meta = slug " " name " " description " " tags
        meta_done = 1
      }
      printf "INSERT INTO chunks(meta, body, ekey) VALUES(\047%s\047,\047%s\047,\047%s\047);\n", esc(meta), esc(text), esc(ekey)
      nchunks++
    }
    function flush_chunk() {
      if (buf ~ /[^ \t\n]/) insert_chunk(buf)
      buf = ""; len = 0
    }
    function finish_file() {
      if (cur == "") return
      flush_chunk()
      if (!nchunks) insert_chunk("")
      printf "INSERT INTO entries VALUES(\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047%s\047,\047%s\047,%d);\n", \
        esc(ekey), esc(date), esc(status), esc(project), esc(tags), esc(name), esc(type), esc(description), esc(rel), esc(slug), vis, arch
      cur = ""
    }
    FNR == 1 {
      finish_file()
      cur = FILENAME; n = split(FILENAME, parts, "/"); slug = parts[n]; sub(/\.md$/, "", slug)
      rel = substr(FILENAME, length(ENVIRON["KB_STORE"]) + 2)
      ekey = vis "/" arch "/" rel
      date = status = project = tags = name = type = description = ""
      split("", seen)
      fm = 0; fmdone = 0; fence = 0; meta_done = 0; nchunks = 0; buf = ""; len = 0
    }
    # Frontmatter is between the first two "---" lines ANYWHERE in the file, as
    # build_index reads it: some private entries open with a PRIVATE banner line.
    $0 == "---" && !fmdone { fm = !fm; fmdone = !fm; next }
    fm {
      if (!match($0, /^[A-Za-z_-]+:/)) next
      k = substr($0, 1, RLENGTH - 1); v = substr($0, RLENGTH + 1); sub(/^ */, "", v)
      if (k in seen) next
      seen[k] = 1
      if (k == "name" || k == "description") { sub(/^"+/, "", v); sub(/"$/, "", v) }
      if (k == "tags") { sub(/^\[/, "", v); sub(/\]/, "", v) }
      if (k == "date") date = v
      else if (k == "status") status = v
      else if (k == "project") project = v
      else if (k == "tags") tags = v
      else if (k == "name") name = v
      else if (k == "type") type = v
      else if (k == "description") description = v
      next
    }
    {
      if ($0 ~ /^```/) fence = !fence
      if (!fence && $0 ~ /^##? /) flush_chunk()
      buf = buf $0 "\n"; len += length($0) + 1
      if (len > 1800) flush_chunk()
    }
    END { finish_file() }'
}

# (Re)build index.db: whole-file rebuild into a temp file, then an atomic mv, so a
# concurrent search never sees a half-written index. Porter stemming on top of
# unicode61 is what lets "tests" find "testing". Live AND archived entries are
# indexed; archived rows only surface under --include-archive.
build_db() {
  local tmpdb marker
  tmpdb=$(mktemp "$INDEX_DB.XXXXXX")
  marker=$(mktemp)
  {
    echo "PRAGMA user_version=$DB_SCHEMA;"
    echo "CREATE TABLE entries(ekey TEXT PRIMARY KEY, date, status, project, tags, name, type, description, file, slug, visibility, archived INTEGER);"
    echo "CREATE VIRTUAL TABLE chunks USING fts5(meta, body, ekey UNINDEXED, tokenize='porter unicode61');"
    # Column weights: meta (name/slug/description/tags) 3x body; ekey is unindexed.
    # Set as the table's rank because bm25() cannot be called inside the GROUP BY
    # subquery the search needs ("unable to use function bm25 in the requested context").
    echo "INSERT INTO chunks(chunks, rank) VALUES('rank', 'bm25(3.0, 1.0, 0.0)');"
    echo "BEGIN;"
    emit_db_sql "$PUBLIC_DIR" public 0 live
    emit_db_sql "$PRIVATE_DIR" private 0 live
    emit_db_sql "$PUBLIC_DIR" public 1 archive
    emit_db_sql "$PRIVATE_DIR" private 1 archive
    emit_db_sql "$ARCHIVE_PUBLIC_DIR" public 1 flat
    emit_db_sql "$ARCHIVE_PRIVATE_DIR" private 1 flat
    echo "COMMIT;"
  } | sqlite3 -batch -init /dev/null "$tmpdb" || { rm -f "$tmpdb" "$marker"; echo "index.db build failed" >&2; exit 1; }
  publish_index "$tmpdb" "$INDEX_DB" "$marker"
}

# Rebuild index.db when requested, missing, any entry or corpus folder is newer, the
# entry count differs from the entries rows, or the schema version changed. Same rule
# as index.tsv, but over the archived entries too.
ensure_db() {
  local stored
  if [[ "$REBUILD" != true && -f "$INDEX_DB" ]]; then
    scan_corpus "$INDEX_DB" \
      "$PUBLIC_DIR" live "$PRIVATE_DIR" live \
      "$PUBLIC_DIR" archive "$PRIVATE_DIR" archive \
      "$ARCHIVE_PUBLIC_DIR" flat "$ARCHIVE_PRIVATE_DIR" flat
    stored=$(sqlite3 -batch -init /dev/null "$INDEX_DB" "PRAGMA user_version; SELECT count(*) FROM entries;" 2>/dev/null | tr '\n' ' ' || true)
    [[ -z "$CORPUS_NEWER" && "$stored" == "$DB_SCHEMA $CORPUS_COUNT " ]] && return 0
  fi
  build_db
}

# Rebuild if requested, missing, stale in EITHER store, or from another layout.
# A move or a folder rename keeps file mtimes and the entry count; only the folder
# mtimes show it, and scan_corpus checks them.
scan_corpus "$INDEX" "$PUBLIC_DIR" live "$PRIVATE_DIR" live

# -newer can miss a delete (a folder that is gone has no mtime), and a stale row
# then points at a file that no longer exists. Compare counts as well as mtimes.
index_rows=0
[[ -f "$INDEX" ]] && index_rows=$(( $(wc -l < "$INDEX") - 1 ))

if [[ "$REBUILD" == true ]] || \
   [[ ! -f "$INDEX" ]] || \
   [[ -n "$CORPUS_NEWER" ]] || \
   [[ "$index_rows" -ne "$CORPUS_COUNT" ]] || \
   [[ "$(head -1 "$INDEX" 2>/dev/null)" != "$TSV_HEADER" ]]; then
  build_index
fi
[[ "$REBUILD" == true ]] && command -v sqlite3 >/dev/null && ensure_db

# Handle list modes
if [[ "$LIST_TAGS" == true ]]; then
  tail -n +2 "$INDEX" | cut -f4 | tr ',' '\n' | sed 's/^ *//;s/ *$//' | \
    grep -v '^$' | sort | uniq -c | sort -rn
  exit 0
fi

if [[ "$LIST_PROJECTS" == true ]]; then
  tail -n +2 "$INDEX" | cut -f3 | grep -v '^$' | sort | uniq -c | sort -rn
  exit 0
fi

# Index rows (stdin) that pass the VISIBILITY/TAG/TYPE/PROJECT filters and the
# status given as $1 ("" = any). Plans are dropped unless asked for: by $2=true
# (default INCLUDE_PLANS) or --type plan. One awk pass; row order is preserved. Archived rows (10th column = 1, only from the FTS query) are exempt
# from the status test: archiving does not imply any particular status.
filter_rows() {
  awk -F'\t' -v plans="${2:-$INCLUDE_PLANS}" -v s="$1" -v v="$VISIBILITY" -v t="$TAG" -v ty="$TYPE" -v p="$PROJECT" '
    (plans == "true" || ty == "plan" || $6 != "plan") &&
    (v == "" || $9 == v) &&
    (s == "" || $2 == s || $10 == 1) &&
    (t == "" || index($4, t) > 0) &&
    (ty == "" || $6 == ty) &&
    (p == "" || tolower($3) ~ tolower(p) || tolower($5) ~ tolower(p) || tolower($7) ~ tolower(p))'
}

# The slug of an index path (column 8), for every awk program that needs one.
SLUG_FN='function slug_of(p) { sub(/.*\//, "", p); sub(/\.md$/, "", p); return p }'

# Usage log — one `timestamp<TAB>slug<TAB>visibility` line per entry opened.
# Must never fail or alter a search, so every error is swallowed; the braces put
# the stderr redirect in force before the log redirect is attempted.
log_open() {
  { printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "$2" >> "$USAGE_LOG"; } 2>/dev/null || true
}

if [[ "$USAGE" == true ]]; then
  echo "Open counts (most opened first):"
  if [[ -s "$USAGE_LOG" ]]; then
    awk -F'\t' 'NF >= 3 { c[$2 "\t" $3]++ } END { for (k in c) printf "%d\t%s\n", c[k], k }' "$USAGE_LOG" | \
      sort -t$'\t' -k1,1nr -k2,2 | \
      awk -F'\t' '{ printf "  %d  %s  (%s)\n", $1, $2, $3 }'
  else
    echo "  (none)"
  fi
  echo ""
  echo "Active entries never opened:"
  # \037-joined "slug<TAB>visibility" keys of everything that was ever opened.
  opened=""
  [[ -s "$USAGE_LOG" ]] && opened=$(awk -F'\t' 'NF >= 3 { print $2 "\t" $3 }' "$USAGE_LOG" | sort -u | tr '\n' '\037')
  # `opened` goes in via the environment, not `-v`: BSD awk processes escape
  # sequences in -v values, so a backslash in a slug would be mangled.
  unopened=$(tail -n +2 "$INDEX" | filter_rows "active" | sort -t$'\t' -k1,1 -r | \
    KB_OPENED="$opened" awk -F'\t' "$SLUG_FN"'
      BEGIN { n = split(ENVIRON["KB_OPENED"], o, "\037"); for (i = 1; i <= n; i++) seen[o[i]] = 1 }
      { slug = slug_of($8) }
      !((slug "\t" $9) in seen) { printf "  %s  %s  (%s)\n", $1, slug, $9 }')
  if [[ -z "$unopened" ]]; then
    echo "  (none)"
  else
    echo "$unopened"
  fi
  exit 0
fi

# Query terms: whitespace-split, all must match. `read -a` does not glob.
# Only expand TERMS after checking its length — an empty array under `set -u`
# is an unbound-variable error on the bash 3.2 that macOS ships.
TERMS=()
[[ -n "$QUERY" ]] && read -r -a TERMS <<< "$QUERY"
[[ ${#TERMS[@]} -eq 0 ]] && QUERY=""

# Keys ("visibility/path", one per line) of entry files whose text contains EVERY
# term. Narrows the file list one term at a time with grep -F (literal).
body_hit_keys() {
  local dir vis files term
  for dir in "$PUBLIC_DIR" "$PRIVATE_DIR"; do
    [[ -d "$dir" ]] || continue
    vis="public"
    [[ "$dir" == "$PRIVATE_DIR" ]] && vis="private"
    if [[ -n "$VISIBILITY" && "$VISIBILITY" != "$vis" ]]; then continue; fi
    files=$(corpus_files "$dir" live)
    for term in "${TERMS[@]}"; do
      if [[ -z "$files" ]]; then break; fi
      files=$(printf '%s\n' "$files" | tr '\n' '\0' | xargs -0 grep -Fli -- "$term" 2>/dev/null || true)
    done
    if [[ -n "$files" ]]; then
      printf '%s\n' "$files" | KB_STORE="$dir" awk -v v="$vis" '{ print v "/" substr($0, length(ENVIRON["KB_STORE"]) + 2) }'
    fi
  done
}

# Ranked search needs the sqlite3 CLI (FTS5); without it fall back to the literal one.
USE_FTS=false
[[ -n "$QUERY" && "$EXACT" == false ]] && USE_FTS=true
if [[ "$USE_FTS" == true ]] && ! command -v sqlite3 >/dev/null; then
  echo "sqlite3 not found - using --exact search" >&2
  USE_FTS=false
fi

# FTS5 query -> ranked index rows (tab-separated, the index.tsv columns plus a 10th,
# archived = 0|1). Each term is cut to [A-Za-z0-9] tokens and every token is
# double-quoted, so no query text can reach FTS5 as syntax (-, :, ", *, (, AND...).
# An entry ranks as its best chunk; the weighted bm25 rank is lower-is-better.
fts_rows() {
  local match archived_max=0
  match=$(printf '%s' "$QUERY" | LC_ALL=C tr -c 'A-Za-z0-9' ' ' | \
    awk '{ for (i = 1; i <= NF; i++) printf "%s\"%s\"", (n++ ? " OR " : ""), $i }')
  [[ -n "$match" ]] || return 0
  [[ "$INCLUDE_ARCHIVE" == true ]] && archived_max=1
  # -init /dev/null: ignore any ~/.sqliterc (.headers/.mode would corrupt the rows).
  sqlite3 -batch -init /dev/null -noheader -list -separator $'\t' "$INDEX_DB" "
    SELECT e.date, e.status, e.project, e.tags, e.name, e.type, e.description, e.file, e.visibility, e.archived
    FROM (SELECT ekey, MIN(rank) AS score FROM chunks WHERE chunks MATCH '$match' GROUP BY ekey) r
    JOIN entries e ON e.ekey = r.ekey
    WHERE e.archived <= $archived_max
    ORDER BY r.score, e.date DESC;"
}

# Unfiltered rows of the entries whose slug is exactly $1. Compared as strings
# against indexed filenames, never with -f: a case-insensitive filesystem would
# accept "Foo" for foo.md. index.tsv holds live entries only, so archived rows come
# from index.db.
slug_rows() {
  tail -n +2 "$INDEX" | KB_SLUG="$1" awk -F'\t' "$SLUG_FN"'slug_of($8) == ENVIRON["KB_SLUG"]'
  [[ "$INCLUDE_ARCHIVE" == true ]] || return 0
  # The slug is spliced into SQL, so anything outside filename characters is out.
  [[ "$1" =~ ^[A-Za-z0-9._-]+$ ]] || return 0
  command -v sqlite3 >/dev/null || return 0
  ensure_db
  sqlite3 -batch -init /dev/null -noheader -list -separator $'\t' "$INDEX_DB" "
    SELECT date, status, project, tags, name, type, description, file, visibility, archived
    FROM entries WHERE archived = 1 AND slug = '$1';"
}

# A one-word QUERY may be a slug; TERMS has already trimmed it.
SLUG_ROWS=""
[[ ${#TERMS[@]} -eq 1 ]] && SLUG_ROWS=$(slug_rows "${TERMS[0]}")

# Search: filter index
results=$(tail -n +2 "$INDEX" | filter_rows "$STATUS")

if [[ -n "$SLUG_ROWS" ]]; then
  results=$(echo "$SLUG_ROWS" | filter_rows "$STATUS" true | sort -t$'\t' -k1,1 -r)
  if [[ -z "$results" ]]; then
    # No fall-through: ranked neighbours would look like the entry that was asked for.
    echo "\"${TERMS[0]}\" is an entry, but the active filters exclude it (try --all)" >&2
    exit 0
  fi
  [[ -n "$LIMIT" ]] && results=$(echo "$results" | awk -v n="$LIMIT" 'NR <= n')
elif [[ "$USE_FTS" == true ]]; then
  ensure_db
  results=$(fts_rows | filter_rows "$STATUS" | awk -v n="${LIMIT:-10}" 'NR <= n')
  if [[ -z "$results" ]]; then
    # Must set results before the empty-results exit below. Listing mode is forced
    # to brief: --full or --section over every entry would dump the whole KB.
    echo "no match for \"$QUERY\" - listing all entries" >&2
    MODE="brief"
    SECTION=""
    results=$(tail -n +2 "$INDEX" | filter_rows "$STATUS")
    [[ -n "$results" ]] && results=$(echo "$results" | sort -t$'\t' -k1,1 -r)
  fi
elif [[ -n "$QUERY" ]]; then
  # The full-text pass ALWAYS runs: a body-only hit (every term in the file, but
  # not all in the index row) is unioned in at the bottom of the ranking. It used
  # to run only when the index had zero hits, so a query with one weak index
  # match hid every entry whose body was the real answer.
  # Matched on visibility AND path — the path alone can hit the wrong row once the
  # same file exists in both stores.
  body_keys=$(body_hit_keys | tr '\n' '\037')
  terms_joined=$(printf '%s\037' "${TERMS[@]}")
  # Score: per term 2 if it is in name/slug/description, else 1 (tags or any other
  # column); body-only rows score 0, below every index hit. `score<TAB>row`.
  # The terms and keys reach awk through the environment (ENVIRON), NOT `-v`: BSD
  # awk processes escape sequences in -v values, so a term like `\d` became `d`
  # (matching every row via ".md") and `C:\temp` became `C:<TAB>emp`, while the
  # body pass (grep -F) used the raw term and the two disagreed.
  results=$(echo "$results" | KB_TERMS="$terms_joined" KB_KEYS="$body_keys" awk -F'\t' "$SLUG_FN"'
    BEGIN {
      n = split(tolower(ENVIRON["KB_TERMS"]), raw, "\037")
      for (i = 1; i <= n; i++) if (raw[i] != "") T[++nt] = raw[i]
      n = split(ENVIRON["KB_KEYS"], k, "\037")
      for (i = 1; i <= n; i++) if (k[i] != "") body[k[i]] = 1
    }
    {
      # Folder names must never match, so the path is cut to its basename.
      file = $8; sub(/.*\//, "", file)
      row = ""
      for (i = 1; i <= NF; i++) row = row (i > 1 ? "\t" : "") (i == 8 ? file : $i)
      row = tolower(row)
      slug = tolower(slug_of($8))
      name = tolower($5); desc = tolower($7)
      score = 0; hit = 1
      for (i = 1; i <= nt; i++) {
        if (index(row, T[i]) == 0) { hit = 0; break }
        score += (index(name, T[i]) || index(slug, T[i]) || index(desc, T[i])) ? 2 : 1
      }
      if (!hit) score = 0
      if (hit || (($9 "/" $8) in body)) printf "%d\t%s\n", score, $0
    }' | sort -t$'\t' -k1,1nr -k2,2r | cut -f2-)
  [[ -n "$LIMIT" && -n "$results" ]] && results=$(echo "$results" | awk -v n="$LIMIT" 'NR <= n')
else
  # Latest first — filenames are date-prefixed but index build order (filesystem glob)
  # is not guaranteed sorted, so sort explicitly on the date column.
  [[ -n "$results" ]] && results=$(echo "$results" | sort -t$'\t' -k1,1 -r)
fi

[[ -z "$results" ]] && exit 0

# Output
# NOTE: use awk, not `read` with IFS=tab — bash's `read` collapses consecutive
# IFS-whitespace delimiters (tab counts as whitespace), which silently shifts
# columns whenever two adjacent fields (e.g. empty project + empty tags) are
# both empty. awk -F'\t' does not have this problem.

# The brief line for the row in $0: date | slug | [tags] | description, with a
# leading "*" for private entries. Shared so --medium can never drift from it.
BRIEF_FN="$SLUG_FN"'
function brief_line(  slug, mark) {
  slug=slug_of($8)
  if ($10 == 1) slug = slug " [archived]"
  mark=($9 == "private") ? "*" : " "
  return sprintf("%s%s | %s | [%s] | %s", mark, $1, slug, $4, $7)
}'

# The file path of the row in $0. Column 8 is relative to the store, except on a row
# from $KB_ROOT/archive/ (archived, bare file name; only the FTS query returns those).
PATH_FN='function entry_path(  d) {
  if ($10 == 1 && $8 !~ /\//) d = ($9 == "private") ? apriv : apub
  else d = ($9 == "private") ? priv : pub
  return d "/" $8
}'

# Result rows -> "<P|-><path>" lines, one per entry. The one-char marker says
# whether the entry is private.
row_paths() {
  awk -F'\t' -v pub="$PUBLIC_DIR" -v priv="$PRIVATE_DIR" -v apub="$ARCHIVE_PUBLIC_DIR" -v apriv="$ARCHIVE_PRIVATE_DIR" "$PATH_FN"'{
    printf "%s%s\n", ($9 == "private" ? "P" : "-"), entry_path()
  }'
}

# Walk one entry body: frontmatter skipped, ``` fences respected so a `# comment`
# inside a code block is not taken for a heading.
#   $1=headings  print each `## ` heading line, indented two spaces
#   $1=section   print every `## ` section whose heading contains $2
#                (case-insensitive) up to the next `## `/`# ` heading or EOF
walk_entry() {
  # The heading arrives via ENVIRON, not `-v` (see the ranking awk above).
  KB_WANT="$2" awk -v mode="$1" '
    BEGIN { want = tolower(ENVIRON["KB_WANT"]) }
    NR == 1 && $0 == "---" { fm = 1; next }
    fm == 1 { if ($0 == "---") fm = 0; next }
    /^```/ { fence = !fence }
    {
      if (mode == "headings") {
        if (!fence && $0 ~ /^## /) print "  " $0
        next
      }
      if (!fence && $0 ~ /^##? /) printing = ($0 ~ /^## / && index(tolower(substr($0, 4)), want) > 0)
      if (printing) print
    }' "$3"
}

if [[ -n "$SECTION" ]]; then
  # The loop runs in a pipeline subshell, so it reports "something printed" back
  # through a flag file (one line per entry) rather than a variable.
  flag=$(mktemp)
  # A pipeline that dies under set -e (e.g. SIGPIPE into `head`) would skip the rm
  # below and leak the flag file.
  trap 'rm -f "$flag"' EXIT
  echo "$results" | row_paths | while IFS= read -r line; do
    marker="${line:0:1}"
    path="${line:1}"
    [[ -f "$path" ]] || continue
    body=$(walk_entry section "$SECTION" "$path")
    [[ -n "$body" ]] || continue
    slug=$(basename "$path" .md)
    vis="public"
    [[ "$marker" == "P" ]] && vis="private"
    [[ "$marker" == "P" ]] && echo "<!-- PRIVATE KB ENTRY — do not paste into public or external content -->"
    echo "=== $slug ==="
    echo "$body"
    echo ""
    echo x >> "$flag"
    log_open "$slug" "$vis"
  done
  found=$(wc -l < "$flag" | tr -d ' ')
  rm -f "$flag"
  trap - EXIT
  [[ "$found" -gt 0 ]] || echo "No entry has a section matching '$SECTION'." >&2
elif [[ "$MODE" == "full" ]]; then
  # awk resolves the path and prefixes a one-char visibility marker. Deliberately
  # NOT `read -r ... file visibility` with IFS=tab — see the NOTE above; bash's
  # read collapses adjacent tabs and would shift the columns.
  echo "$results" | row_paths | while IFS= read -r line; do
    marker="${line:0:1}"
    path="${line:1}"
    [[ -f "$path" ]] || continue
    [[ "$marker" == "P" ]] && echo "<!-- PRIVATE KB ENTRY — do not paste into public or external content -->"
    cat "$path"
    echo ""
    if [[ "$marker" == "P" ]]; then log_open "$(basename "$path" .md)" "private"; else log_open "$(basename "$path" .md)" "public"; fi
  done
elif [[ "$MODE" == "medium" ]]; then
  # Medium: the exact brief line, then the `## ` headings, then the size in KB.
  # awk emits "<marker><path><TAB><brief line>"; the loop splits on the first tab
  # with parameter expansion, not `read` (see the NOTE above).
  echo "$results" | awk -F'\t' -v pub="$PUBLIC_DIR" -v priv="$PRIVATE_DIR" -v apub="$ARCHIVE_PUBLIC_DIR" -v apriv="$ARCHIVE_PRIVATE_DIR" "$BRIEF_FN$PATH_FN"'{
    printf "%s%s\t%s\n", ($9 == "private" ? "P" : "-"), entry_path(), brief_line()
  }' | while IFS= read -r line; do
    path="${line%%$'\t'*}"
    path="${path:1}"
    echo "${line#*$'\t'}"
    [[ -f "$path" ]] || continue
    walk_entry headings "" "$path"
    wc -c < "$path" | awk '{ printf "  size: %.1f KB\n", $1 / 1024 }'
  done
else
  # Brief: date | slug | [tags] | description   ("*" prefix marks private)
  echo "$results" | awk -F'\t' "$BRIEF_FN"'{ print brief_line() }'
fi
