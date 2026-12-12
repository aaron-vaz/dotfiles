# KB layout and filing

Where a knowledge base entry goes. Entry format, search and hooks: [README.md](README.md) (in the dotfiles repo, `kb/`).

## Layout

The two stores, `entries/` (public: published with this repo) and `private/`, have the same tree:

```
<store>/
  rules/                    feedback, user, reference, preference
  projects/<name>/          project, knowledge, plan
  archive/rules/            retired rules
  archive/projects/<name>/  retired project entries
```

## Filing

| Question | Answer |
|----------|--------|
| Which store? | `private/`, unless the entry is publishable: it names no employer, private product, internal host or private repo internals |
| Which folder? | by `type:`: `feedback`, `user`, `reference`, `preference` in `rules/`; `project`, `knowledge`, `plan` in `projects/<name>/` |
| Which `<name>`? | the repo's project. The private folder list and repo mapping are in `~/.agents/kb/private/AGENTS.md`; a repo with no row goes to `general` and gets a row when it earns a folder |
| Which public folders? | `dotfiles` and `general` only |
| Folder missing? | `mkdir -p` it |
| Retiring an entry? | move the file to the same place under `archive/`; never rename it |

Slugs (file name minus `.md`) are unique across both stores, archive included: `--full` and `[[links]]` resolve by slug, not by path.

## What is read as an entry

Only `*.md` directly in a store, in `rules/`, in `projects/<name>/` and in the same places under `archive/`. Other folders (`sources/`, anything deeper such as an entry's companion files), hidden names, `AGENTS.md` and `README.md` are never entries. A file left at the top of a store is still found, but is unfiled.

## Check

`~/.agents/kb/audit-kb.sh` reports `UNFILED` (top of a store), `MISFILED` (type does not match the folder) and `DUPLICATE SLUG`.
