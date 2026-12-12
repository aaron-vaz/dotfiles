# Knowledge base

Shared agent knowledge base, used from `~/.agents/kb`. Public entries are in `entries/` (published with this repo); private entries are in `~/.agents/kb/private/` and never enter the repo. Each store files them in `rules/` and `projects/<name>/`, with retired ones under its `archive/`; [AGENTS.md](AGENTS.md) says what goes where. Only `*.md` directly in a store, its `rules/`, its `projects/<name>/` and the same places under `archive/` is corpus, never `AGENTS.md`, `README.md` or a hidden name. The older `~/.agents/kb/archive/{entries,private}` is still read as archived.

## Layers

| Layer | What | If lost or disabled |
|-------|------|---------------------|
| Markdown entries | the only authoritative data | - |
| SQLite and TSV caches | `index.tsv` and `index.db` (keyword); an optional semantic index under `~/.cache/agent-kb` | rebuilt from the Markdown |
| Hooks | mandatory rules and project navigation at session start, reminders around some shell commands | search still works |

They are independent: embeddings never decide what is mandatory (only `critical: true` does), and the hooks never need the semantic venv.

## Install

`kb/install.sh` links the scripts, Python modules, templates, `AGENTS.md` and `entries/` into `~/.agents/kb`; re-run it after a file is added. If the modules are missing there, the session hook prints only the brief project lines, the reminder hook is silent and `--semantic`/`--hybrid` exit 3. `action-routes.json` is read from the repo through the `kb_reminder.py` link.

## Entry format

Start from `TEMPLATE.md`, or `TEMPLATE-feedback.md` for `feedback`/`user`/`reference`. Write to `private/` unless the entry is publishable, in the folder [AGENTS.md](AGENTS.md) gives for its type. The slug is the file name without `.md`.

- Frontmatter is flat `key: value` lines (inline `[a, b]` lists). Nested or block metadata is rejected by the Python parser, so hooks and semantic search skip such an entry. Blank lines and HTML comments may precede the opening `---`.
- Optional `critical: true`: the description is injected at every session start, or only in its `project:` if set. Only the literal `true` counts. Keep these rare.
- `type: plan` entries are hidden from listings and searches unless `--include-plans` or `--type plan` is given. In keyword mode, reading one by exact slug still works; `--semantic`/`--hybrid` need `--include-plans` or `--type plan` even for an exact slug.
- `audit-kb.sh` reports missing metadata, stale entries, bad `critical:` values, mandatory context over budget, duplicate slugs, and unfiled or misfiled entries.

## Search

```bash
~/.agents/kb/search-kb.sh <keywords>                  # ranked full text, any term may match
~/.agents/kb/search-kb.sh <slug> --full               # bounded read of that one entry
~/.agents/kb/search-kb.sh <slug> --section <heading>  # only the matching "## " section
~/.agents/kb/search-kb.sh <keywords> --medium         # adds headings and size
~/.agents/kb/search-kb.sh <keywords> --include-archive --include-plans
~/.agents/kb/search-kb.sh --hybrid "my bicycle wheel has gone flat"
~/.agents/kb/search-kb.sh --semantic --json <question>
~/.agents/kb/search-kb.sh --rebuild-semantic
```

- Keyword mode: a query that is exactly one slug reads only that entry (both stores if both hold it), including a `type: plan` one. If the filters exclude it, nothing is printed apart from a note on stderr.
- `--semantic`/`--hybrid`: an exact slug ranks first. If the filters exclude it (a plan without `--include-plans` or `--type plan` counts), nothing is returned and a note goes to stderr.
- Filters: `--tag`, `--type`, `--project`, `--status`/`--all`, `--no-private`/`--only-private`, `--limit`. Use `--no-private` when the output is headed anywhere public.
- `--tag` and `--project` differ by mode. Keyword: `--tag` is a substring match, `--project` a case-insensitive match over project, name and description. Semantic/hybrid: `--tag` is an exact tag, `--project` the exact project field or an exact tag.
- The default `--status active` filter hides entries with no `status:` field, in both modes; use `--all`.
- Private rows are marked `*`. The header of `search-kb.sh` documents every flag.
- `--semantic` ranks passages by embedding similarity; `--hybrid` fuses that with keyword rank. Both return passages, so they reject `--full`, `--medium`, `--section` and `--exact`; `--json` works only with them.
- Passages are about 120 words of one `##`/`###` section. A section, or the tail of a long one, under about 20 words shares a neighbour's passage, and one holding only `[[links]]` is not indexed. Text output shows the heading of the preamble as `(intro)`.
- They never fall back to keyword search. Exit codes: 2 invalid combination, 3 backend or model not installed, 4 index unusable (run `--rebuild-semantic`).

## Semantic search (optional)

```bash
kb/setup-semantic.sh   # from the dotfiles repo; needs uv; safe to re-run
```

It creates a Python 3.14 venv through `uv` (onnxruntime has no 3.15 wheel), installs the hash-pinned `requirements-semantic.txt` and downloads the model (about 64 MB). The first index build embeds the whole corpus and takes minutes; later searches re-embed only changed entries. Queries run offline: only packages and model weights are downloaded, and no KB text leaves the machine.

**Model:** `BAAI/bge-small-en-v1.5`, 384 dimensions, CPU, fixed. To change it, edit `MODEL` and `DIM` in `kb_semantic.py`, then run `kb/setup-semantic.sh` and `search-kb.sh --rebuild-semantic`. The index file name carries model, dimension and schema, so caches never mix.

| Path | Holds | Override |
|------|-------|----------|
| `~/.local/share/agent-kb/venv` | venv | `KB_SEMANTIC_HOME` (setup), `KB_SEMANTIC_PYTHON` (search) |
| `~/.cache/agent-kb/models` | model weights | `KB_SEMANTIC_CACHE` |
| `~/.cache/agent-kb/index` | one database per corpus, model, dimension and schema (owner-only) | `KB_SEMANTIC_CACHE` |

`search-kb.sh` looks for the venv at the default path, so with `KB_SEMANTIC_HOME` set also set `KB_SEMANTIC_PYTHON`.

- Rebuild: `search-kb.sh --rebuild-semantic`.
- Remove the index: `rm -rf ~/.cache/agent-kb/index`.
- Remove everything: also delete `~/.local/share/agent-kb` and `~/.cache/agent-kb/models`.

## Hooks

Both are wired in `claude/.claude/settings.json`.

### Session start: `kb-session-context.sh`

Prints up to 8 brief lines for the current project (shell only), then, with Python 3.9+, every active `critical: true` rule (global or for this project) and a navigation list of the project's `project`/`reference`/`knowledge` entries. The project is the main repository's name, also from worktrees and subdirectories.

| Variable | Default | Effect |
|----------|---------|--------|
| `KB_CONTEXT_BUDGET` | 6000 | characters for rules and navigation combined (not the brief lines) |
| `KB_NAV_BUDGET` | 1200 | cap for navigation |
| `KB_HOOK_PYTHON` | `python3` | interpreter (also used by the reminder hook and the audit) |
| `KB_HOOK_TIMEOUT` | 5 | seconds per Python call in this hook only |
| `KB_HOOK_DEADLINE` | 12 | seconds from hook start for all its Python calls; keep it under the hook timeout in `settings.json` |

Rules and navigation come from separate calls, rules first, so slow or failing navigation never loses them. Mandatory rules are never truncated. If they exceed the budget, navigation is dropped and `audit-kb.sh` warns.

### Around shell commands: `kb-action-reminder.sh`

A PreToolUse and PostToolUse(Bash) hook that points at mapped entries for these actions:

| Action | Commands | Shown |
|--------|----------|-------|
| `review` | `gh pr diff`, `gh pr review`, `gh api .../pulls/N/reviews` | after |
| `pr-create` | `gh pr create` | after |
| `pr-merge` | `gh pr merge` | before: the command is denied once |
| `gradle` | `gradle`/`gradlew` build, test, check and assemble tasks, including camelCase forms such as `testDebugUnitTest` or `integrationTest` | after |
| `test-other` | pytest, cargo/go/npm/yarn/pnpm test, make test/check | after |

Added context only reaches the model with the tool result, too late for a merge. So PreToolUse denies the first `gh pr merge`, with the entries as the reason; nothing in that shell command runs, and running it again goes through. It never denies without a session id or when it cannot write the claim file, and then the `pr-merge` reminder is not shown at all. Nothing else is ever denied, and the hook never approves a command.

Before starting Python, the launcher greps the whole hook payload (not just the command) for a supported tool word; a payload with none exits without Python. The classifier sees through the wrapper prefixes `time`, `nice`, `env`, `command`, `sudo` and `!`. An assignment whose value is one `$(...)`, such as `NAME=$(gh pr create ...)`, is classified one level deep. Gradle tasks are matched one at a time on the last `:` segment; `buildEnvironment`, `help`, `tasks` and `dependencies` do not trigger. Loops, subshells, groups and `eval`/`bash -c` are deliberately not classified; neither are background jobs or process substitution. Such commands produce nothing. A mapped entry that is missing or not active is skipped.

Routes come from `action-routes.json` (tracked, so public slugs only). `~/.agents/kb/action-routes.local.json` (per machine; path override `KB_ACTION_ROUTES_LOCAL`) replaces the whole list of each action it names. To add a route, add the slug of a reviewed `feedback` entry; never map by broad tags.

```json
{"version": 1, "routes": {"gradle": ["example-gradle-rule"]}}
```

Each action fires once per session, agent and project. Claim files are in `${TMPDIR:-/tmp}/claude-kb-action-reminder` (`KB_REMINDER_STATE_DIR`); delete them to see reminders again.

### Client coverage

Tested with Claude Code only. The hooks see shell commands Claude Code runs, including inner commands in code mode; standalone MCP tool calls are not covered. Codex CLI and OpenCode are not wired, and there is no MCP server.

## Disabling

- A hook: remove its entries from `claude/.claude/settings.json`.
- One route: set the action to `[]` in the local routes file. Deleting that file restores the tracked routes.
- Semantic search: skip `setup-semantic.sh`, or remove the venv and cache.

## Tests

```bash
/bin/bash claude/.claude/tests/kb-session-context-mechanical.sh   # also run by the commit gate
/bin/bash claude/.claude/tests/kb-action-reminder-mechanical.sh   # also run by the commit gate
/bin/bash kb/test-search-kb.sh
/bin/bash kb/test-kbentry.sh      # PYTHON=<interpreter> to pick one
/bin/bash kb/test-semantic.sh     # needs the venv; uses a fake embedder
/bin/bash kb/smoke-semantic.sh    # needs the venv and the real model
```
