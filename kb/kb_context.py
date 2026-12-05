"""Selective knowledge base context for the SessionStart hook, and its budget audit.

Standard library only; must run on Python 3.9.

Budgets count characters (len) of everything `startup` prints, newlines
included. The blank line between the two blocks counts only when both exist.
"""

import argparse
import os
import re
import sys

# Not find_kb_root(): the corpus comes from --kb-root, the code from beside this file.
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
import kbentry  # noqa: E402

DEFAULT_TOTAL_BUDGET = 6000
DEFAULT_NAV_BUDGET = 1200
NAV_TYPES = ("project", "reference", "knowledge")
HEADINGS_PER_ENTRY = 2
SEPARATOR = "\n"
MANDATORY_HEADER = "## Mandatory KB rules (critical: true)"
NAV_HEADER = "## KB navigation for '{}' (read a section: ~/.agents/kb/search-kb.sh <slug> --section <heading>)"


def env_budget(name, default):
    value = os.environ.get(name, "")
    return int(value) if re.fullmatch(r"[0-9]{1,9}", value) else default


def live_entries(kb_root, private_dir=None):
    """(entry, visibility) for every parseable live entry; broken ones must not stop a session."""
    return [
        (item, visibility)
        for item, visibility, _ in kbentry.iter_corpus(kb_root, private_dir)
        if isinstance(item, kbentry.Entry)
    ]


def is_critical(entry):
    return entry.critical and entry.status == "active"


def mandatory_block(entries, project):
    """Never truncated: a rule marked critical is worth more than the budget."""
    chosen = [e for e in entries if is_critical(e) and (not e.project or e.project == project)]
    if not chosen:
        return ""
    lines = [MANDATORY_HEADER]
    for entry in kbentry.sort_newest_first(chosen):
        lines.append("- {0}: {1} (full: ~/.agents/kb/search-kb.sh {0} --full)".format(entry.slug, entry.description))
    return "".join(line + "\n" for line in lines)


def budget_plan(mandatory):
    """(total budget, characters left for navigation, mandatory alone over budget)."""
    total = env_budget("KB_CONTEXT_BUDGET", DEFAULT_TOTAL_BUDGET)
    used = len(mandatory) + len(SEPARATOR) if mandatory else 0
    allowance = max(0, min(env_budget("KB_NAV_BUDGET", DEFAULT_NAV_BUDGET), total - used))
    return total, allowance, len(mandatory) > total


def nav_line(entry):
    headings = [s.heading for s in entry.sections if s.level == 2][:HEADINGS_PER_ENTRY]
    if not headings:
        return "- " + entry.slug
    return "- {} — {}".format(entry.slug, "; ".join("## " + h for h in headings))


def wants_nav(entry, project):
    # One odd entry must cost only its own line, not the whole block.
    try:
        return entry.type in NAV_TYPES and entry.status == "active" and (
            entry.project == project or project in entry.tags)
    except Exception:
        return False


def nav_block(entries, project, allowance):
    # Test seam: no corpus content can be relied on to make navigation raise.
    if os.environ.get("KB_CONTEXT_TEST_FAIL_NAV") == "1":
        raise RuntimeError("injected navigation failure")
    # A critical entry may also appear here: this block adds its headings.
    chosen = [e for e in entries if wants_nav(e, project)]
    header = NAV_HEADER.format(project) + "\n"
    block = header
    for entry in kbentry.sort_newest_first(chosen):
        try:
            line = nav_line(entry) + "\n"
        except Exception:
            continue
        if len(block) + len(line) > allowance:
            break
        block += line
    return "" if block == header else block


def env_private_dir():
    # Empty means unset, as in the shell tools' ${KB_PRIVATE_DIR:-...}.
    return os.environ.get("KB_PRIVATE_DIR") or None


def startup(kb_root, project, part=None):
    """Both blocks, or one of them (part "mandatory" or "nav") for the hook's separate calls."""
    entries = [entry for entry, _ in live_entries(kb_root, env_private_dir())]
    mandatory = mandatory_block(entries, project)
    if part == "mandatory":
        return mandatory
    _, allowance, _ = budget_plan(mandatory)
    # Navigation is optional: its failure must not take the mandatory rules with it.
    try:
        # An empty project would match every entry that has no project field.
        nav = nav_block(entries, project, allowance) if project else ""
    except Exception:
        nav = ""
    if part == "nav":
        return nav
    return SEPARATOR.join(block for block in (mandatory, nav) if block)


def audit(kb_root, private_dir=None, visibility=None):
    # --no-private must hold here too: a project name can itself be private.
    entries = [e for e, v in live_entries(kb_root, private_dir or env_private_dir()) if visibility in (None, v)]
    projects = sorted({e.project for e in entries if is_critical(e) and e.project})
    warnings = []
    # "" is the global set, which every session gets.
    for project in [""] + projects:
        mandatory = mandatory_block(entries, project)
        total, _, oversubscribed = budget_plan(mandatory)
        if oversubscribed:
            warnings.append("WARN: mandatory KB context {} chars exceeds budget {} (project: {})".format(
                len(mandatory), total, project or "global"))
    return warnings


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("startup", "mandatory", "nav"):
        start = commands.add_parser(name)
        start.add_argument("--kb-root", required=True)
        start.add_argument("--project", required=True)
    check = commands.add_parser("audit")
    check.add_argument("--kb-root", required=True)
    check.add_argument("--private-dir")
    check.add_argument("--visibility", choices=("public", "private"))
    args = parser.parse_args(argv)

    # Hooks can run under LANG=C, where printing an em dash would raise.
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    if args.command != "audit":
        part = None if args.command == "startup" else args.command
        sys.stdout.write(startup(args.kb_root, args.project, part))
    else:
        for warning in audit(args.kb_root, args.private_dir, args.visibility):
            print(warning)
    return 0


if __name__ == "__main__":
    sys.exit(main())
