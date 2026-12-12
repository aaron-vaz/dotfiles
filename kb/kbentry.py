"""Parser for knowledge base entries, shared by search and hook scripts.

Standard library only; must run on Python 3.9.

The corpus location is always passed in. Never derive it from __file__: the
installed copy is reached through a symlink whose realpath is inside the public
repo, where the private store does not exist.

API:
    EntryError(reason, path=None, line=None)  ValueError; the message never
        quotes file content, so it is safe to print for private entries.
    parse_entry(path) -> Entry
    Entry      path, slug, meta, body, body_start_line, sections; properties
               name, description, type, status, date, tags, project, critical.
    Section    heading, level (1-3, 0 for the preamble), line (1-based in the
               file), text (the lines below the heading, excluding it). A blank
               preamble is not emitted.
    EXCLUDED_NAMES  file names that are never entries.
    store_dirs(store_root, archived) -> the existing corpus folders of a store.
    iter_corpus(kb_root, private_dir=None, include_archive=False)
               yields (Entry | EntryError, "public" | "private", archived).
    find_live_entry(kb_root, slug, private_dir=None) -> path or None.
    entry_sort_key(entry), sort_newest_first(entries)
    resolve_project(cwd) -> str
    find_kb_root() -> str
"""

import datetime
import os
import re
import subprocess
from dataclasses import dataclass
from typing import Dict, Iterator, List, Optional, Tuple, Union

_KEY_LINE = re.compile(r"([A-Za-z0-9_-]+):(?:[ \t]+(.*))?")
_HEADING = re.compile(r" {0,3}(#{1,3})(?:[ \t]+(.*))?")
_CODE_FENCE = re.compile(r" {0,3}(`{3,}|~{3,})(.*)")
# [0-9] rather than \d, which also matches non-ASCII digits.
_DATE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}")
_SLUG_DATE = re.compile(r"([0-9]{4}-[0-9]{2}-[0-9]{2})-")
_GIT_TIMEOUT_SECONDS = 2
EXCLUDED_NAMES = ("AGENTS.md", "README.md")


class EntryError(ValueError):
    def __init__(self, reason: str, path: Optional[str] = None, line: Optional[int] = None):
        message = reason if line is None else "{} (line {})".format(reason, line)
        super().__init__(message)
        self.reason = reason
        self.path = path
        self.line = line


@dataclass
class Section:
    heading: str
    level: int
    line: int
    text: str


@dataclass
class Entry:
    path: str
    slug: str
    meta: Dict[str, Union[str, List[str]]]
    body: str
    body_start_line: int
    sections: List[Section]

    def _scalar(self, key: str) -> str:
        value = self.meta.get(key, "")
        return value if isinstance(value, str) else ""

    @property
    def name(self) -> str:
        return self._scalar("name")

    @property
    def description(self) -> str:
        return self._scalar("description")

    @property
    def type(self) -> str:
        return self._scalar("type")

    @property
    def status(self) -> str:
        return self._scalar("status")

    @property
    def date(self) -> str:
        return self._scalar("date")

    @property
    def tags(self) -> List[str]:
        value = self.meta.get("tags", [])
        if isinstance(value, list):
            return list(value)
        return _split_items(value)

    @property
    def project(self) -> str:
        return self._scalar("project")

    @property
    def critical(self) -> bool:
        return self.meta.get("critical") == "true"


def _unquote(value: str) -> str:
    if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
        return value[1:-1]
    return value


def _split_items(inner: str) -> List[str]:
    items = []
    current = ""
    quote = ""
    for char in inner:
        if quote:
            if char == quote:
                quote = ""
        elif char in "\"'" and not current.strip():
            # Only a leading quote opens a string; an apostrophe mid-word does not.
            quote = char
        elif char == ",":
            items.append(current)
            current = ""
            continue
        current += char
    items.append(current)
    return [_unquote(item.strip()) for item in items if item.strip()]


def _parse_value(raw: str) -> Union[str, List[str]]:
    value = raw.strip()
    if value.startswith("[") and value.endswith("]"):
        return _split_items(value[1:-1])
    return _unquote(value)


def _find_opening_fence(lines: List[str], path: str) -> int:
    """Index of the opening fence, past any blank lines and HTML comments."""
    in_comment = False
    for index, line in enumerate(lines):
        rest = line.strip()
        while rest:
            if in_comment:
                end = rest.find("-->")
                if end < 0:
                    break
                rest = rest[end + 3:].strip()
                in_comment = False
            elif rest.startswith("<!--"):
                rest = rest[4:]
                in_comment = True
            elif line.rstrip() == "---":
                return index
            else:
                raise EntryError("no frontmatter", path, index + 1)
    raise EntryError("unclosed comment" if in_comment else "no frontmatter", path)


def _parse_frontmatter(lines: List[str], start: int, path: str) -> Tuple[Dict[str, Union[str, List[str]]], int]:
    """Returns the metadata and the index of the closing fence."""
    meta = {}  # type: Dict[str, Union[str, List[str]]]
    for index in range(start + 1, len(lines)):
        line = lines[index].rstrip()
        if line == "---":
            return meta, index
        if not line:
            continue
        if line[0] in " \t":
            raise EntryError("nested or indented metadata", path, index + 1)
        if line == "-" or line.startswith("- "):
            raise EntryError("block list", path, index + 1)
        match = _KEY_LINE.fullmatch(line)
        if not match:
            raise EntryError("not a key: value line", path, index + 1)
        # First wins, as in the shell indexer.
        meta.setdefault(match.group(1), _parse_value(match.group(2) or ""))
    raise EntryError("missing closing fence", path)


def _heading_text(raw: str) -> str:
    # A closing run of hashes is decoration only when a space precedes it ("C#").
    return re.sub(r"(^|[ \t]+)#+$", "", raw.strip()).strip()


def _split_sections(lines: List[str], first_line: int) -> List[Section]:
    sections = []  # type: List[Section]
    heading, level, line_number = "", 0, first_line
    buffer = []  # type: List[str]
    fence = ""

    def flush() -> None:
        text = "\n".join(buffer)
        if level or text.strip():
            sections.append(Section(heading, level, line_number, text))

    for number, line in enumerate(lines, first_line):
        code = _CODE_FENCE.fullmatch(line)
        if fence:
            # Closes only on the same character, at least as long, with no info string.
            if code and code.group(1).startswith(fence) and not code.group(2).strip():
                fence = ""
        elif code and not (code.group(1)[0] == "`" and "`" in code.group(2)):
            fence = code.group(1)
        else:
            match = _HEADING.fullmatch(line)
            if match:
                flush()
                heading = _heading_text(match.group(2) or "")
                level, line_number = len(match.group(1)), number
                buffer = []
                continue
        buffer.append(line)
    flush()
    return sections


def parse_entry(path) -> Entry:
    path = os.fspath(path)
    try:
        # Explicit encoding: hooks can run under LANG=C.
        with open(path, encoding="utf-8-sig") as handle:
            content = handle.read()
    except UnicodeDecodeError:
        raise EntryError("not UTF-8", path) from None
    except OSError:
        raise EntryError("unreadable", path) from None
    if not content.strip():
        raise EntryError("empty file", path)

    # Not splitlines(): it also breaks on form feeds and Unicode separators,
    # shifting line numbers.
    lines = content.split("\n")
    start = _find_opening_fence(lines, path)
    meta, end = _parse_frontmatter(lines, start, path)
    body_lines = lines[end + 1:]
    body = "\n".join(body_lines)
    if body_lines and body_lines[-1] == "":
        body_lines = body_lines[:-1]

    slug = os.path.basename(path)
    if slug.endswith(".md"):
        slug = slug[:-3]
    body_start_line = end + 2
    return Entry(path, slug, meta, body, body_start_line, _split_sections(body_lines, body_start_line))


def store_dirs(store_root, archived: bool) -> List[str]:
    """Existing corpus folders of one store: its top, rules/ and each projects/<name>/."""
    root = os.fspath(store_root)
    if archived:
        root = os.path.join(root, "archive")
    projects = os.path.join(root, "projects")
    try:
        names = sorted(os.listdir(projects))
    except OSError:
        names = []
    candidates = [root, os.path.join(root, "rules")]
    candidates += [os.path.join(projects, name) for name in names if not name.startswith(".")]
    return [directory for directory in candidates if os.path.isdir(directory)]


def _store_roots(kb_root, private_dir) -> List[Tuple[str, str]]:
    root = os.fspath(kb_root)
    private = os.path.join(root, "private") if private_dir is None else os.fspath(private_dir)
    return [(os.path.join(root, "entries"), "public"), (private, "private")]


def iter_corpus(kb_root, private_dir=None, include_archive: bool = False) -> Iterator[Tuple[Union[Entry, EntryError], str, bool]]:
    """*.md of each store_dirs folder, by folder then name. Parse errors are yielded, not raised.

    Archived entries follow the live ones: each store's archive/, then kb_root/archive/.
    """
    stores = _store_roots(kb_root, private_dir)
    states = (False, True) if include_archive else (False,)
    folders = [
        (directory, visibility, archived)
        for archived in states
        for store_root, visibility in stores
        for directory in store_dirs(store_root, archived)
    ]
    if include_archive:
        legacy = os.path.join(os.fspath(kb_root), "archive")
        folders.append((os.path.join(legacy, "entries"), "public", True))
        folders.append((os.path.join(legacy, "private"), "private", True))

    for directory, visibility, archived in folders:
        try:
            names = sorted(os.listdir(directory))
        except OSError:
            continue
        for name in names:
            path = os.path.join(directory, name)
            # Hidden files are skipped, as the shell indexer's glob skips them.
            if name.startswith(".") or not name.endswith(".md") or name in EXCLUDED_NAMES or not os.path.isfile(path):
                continue
            try:
                item = parse_entry(path)  # type: Union[Entry, EntryError]
            except EntryError as error:
                item = error
            yield item, visibility, archived


def find_live_entry(kb_root, slug, private_dir=None) -> Optional[str]:
    """Path of the first live entry with this slug, public before private. Never an archived one."""
    name = slug + ".md"
    if name.startswith(".") or name in EXCLUDED_NAMES or os.path.basename(name) != name:
        return None
    for store_root, _ in _store_roots(kb_root, private_dir):
        for directory in store_dirs(store_root, False):
            path = os.path.join(directory, name)
            if os.path.isfile(path):
                return path
    return None


def _valid_date(text: str) -> Optional[datetime.date]:
    # The regex comes first: fromisoformat accepts more shapes from Python 3.11.
    if not _DATE.fullmatch(text):
        return None
    try:
        return datetime.date.fromisoformat(text)
    except ValueError:
        return None


def entry_sort_key(entry: Entry) -> Tuple[int, int, str]:
    """Ascending order of this key is newest first; undated entries come last."""
    date = _valid_date(entry.date)
    if date is None:
        match = _SLUG_DATE.match(entry.slug)
        date = _valid_date(match.group(1)) if match else None
    if date is None:
        return (1, 0, entry.slug)
    return (0, -date.toordinal(), entry.slug)


def sort_newest_first(entries) -> List[Entry]:
    return sorted(entries, key=entry_sort_key)


def resolve_project(cwd) -> str:
    """Main repository name for cwd, else its basename. Never raises."""
    try:
        if not cwd:
            # git -C "" would silently mean the process's own directory.
            return ""
        cwd = os.fspath(cwd)
        env = dict(os.environ)
        for key in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR"):
            env.pop(key, None)
        output = subprocess.run(
            ["git", "-C", cwd, "rev-parse", "--path-format=absolute", "--git-common-dir"],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            env=env,
            timeout=_GIT_TIMEOUT_SECONDS,
            check=True,
        ).stdout
        common = os.fsdecode(output).rstrip("\n")
        # git older than 2.31 echoes the unknown flag back instead of failing.
        if os.path.isabs(common) and "\n" not in common:
            name = os.path.basename(common)
            if name == ".git":
                name = os.path.basename(os.path.dirname(common))
            elif name.endswith(".git"):
                name = name[:-4]
            if name:
                return name
    except Exception:
        pass
    try:
        return os.path.basename(os.path.abspath(cwd))
    except Exception:
        return ""


def find_kb_root() -> str:
    return os.environ.get("KB_ROOT") or os.path.expanduser("~/.agents/kb")
