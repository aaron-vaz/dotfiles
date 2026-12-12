"""PreToolUse and PostToolUse(Bash) hook: point at the standing KB entries for the action being run.

Standard library only; must run on Python 3.9.

    kb_reminder.py hook --kb-root DIR < payload.json

Prints nothing or one JSON document, and always exits 0. A pr-merge reminder is
useless after the merge, and added context only arrives with the tool result, so
PreToolUse denies that command once per claim and gives the reminder as the
reason. Every other action is added as context after it ran. The command is only
ever read as text. Anything the scanner cannot split with confidence yields no
reminder, because a wrong reminder costs more context than a missing one.

Routes come from action-routes.json beside this file (public slugs only), with
$KB_ACTION_ROUTES_LOCAL (default DIR/action-routes.local.json) replacing whole
per-action lists.
"""

import argparse
import hashlib
import json
import os
import re
import sys

MAX_CONTEXT = 1400
MAX_DESCRIPTION = 360
# Scan time grows with length and the hook is killed after 10 s. Longer commands get no reminder.
MAX_COMMAND = 256 * 1024

_ASSIGNMENT = re.compile(r"[A-Za-z_][A-Za-z0-9_]*(\[[^\]\n]*\])?\+?=")
_SLUG = re.compile(r"[A-Za-z0-9_][A-Za-z0-9._-]*")
# The scanner leaves $VAR and ${VAR} as text but renders substitutions as "$()", which must not pass as a number.
_REVIEWS_PATH = re.compile(r"/?repos/[^/]+/[^/]+/pulls/([0-9]+|\$\w+|\$\{\w+\})/reviews/?(\?.*)?")
# Longest first, so that a prefix never wins over the full operator.
_REDIRECTS = ("<<<", "<<-", "&>>", "<<", ">>", ">&", "<&", ">|", "<>", "&>", "<", ">")
# Runs with no meaning to the scanner, taken in one step: a Python iteration per character is too slow.
_BLANKS = re.compile(r"[ \t]+")
_PLAIN = re.compile(r"""[^ \t\n\\'"`$<>&;|()]+""")
_PLAIN_QUOTED = re.compile(r"""[^"\\`$]+""")
_COMPOUND = frozenset(
    "if then elif else fi for while until do done case esac select function coproc { }".split()
)
_GRADLE_VALUE_FLAGS = frozenset(
    "--tests -x --exclude-task -p --project-dir -I --init-script -b --build-file -c --settings-file "
    "-g --gradle-user-home --project-cache-dir --max-workers --console --warning-mode --priority -P -D "
    "--project-prop --system-prop --include-build --task --configuration --dependency --group".split()
)
_GRADLE_TASK = re.compile(r"(build|test|check|assemble)([A-Z].*)?|.*(Test|Tests|Check)")
# Shaped like build tasks, but they only delete test output or print a report.
_GRADLE_NOT_WORK = frozenset(("buildEnvironment", "buildHealth", "cleanTest"))
_MAKE_VALUE_FLAGS = frozenset(("-C", "-f", "-I", "-o", "-W"))
_STOPPED_ONCE = "This gh pr merge was stopped once so you can check this first; run it again to proceed."


class Reject(Exception):
    pass


class Scanner:
    """Splits a command line into simple commands: lists of (value, start offset, end offset)."""

    def __init__(self, source):
        self.source = source
        self.pos = 0

    def at(self, text):
        return self.source.startswith(text, self.pos)

    def scan(self):
        commands, words, heredocs = [], [], []
        parts, start, redirect_target = [], None, False

        def end_word():
            nonlocal parts, start, redirect_target
            if start is None:
                return
            if redirect_target:
                redirect_target = False
            else:
                words.append(("".join(parts), start, self.pos))
            parts, start = [], None

        def end_command():
            nonlocal words, redirect_target
            end_word()
            redirect_target = False
            if words:
                commands.append(words)
            words = []

        source = self.source
        while self.pos < len(source):
            char = source[self.pos]
            # Every redirect starts with one of these; trying all operators at every character is too slow.
            redirect = next((op for op in _REDIRECTS if self.at(op)), None) if char in "<>&" else None
            if char == "\\" and self.at("\\\n"):
                self.pos += 2
            elif char in " \t":
                end_word()
                self.pos = _BLANKS.match(source, self.pos).end()
            elif char == "\n":
                end_command()
                self.pos += 1
                self.skip_heredocs(heredocs)
            elif char == "#" and start is None:
                self.skip_comment()
            elif redirect:
                if redirect in ("<", ">") and source.startswith("(", self.pos + 1):
                    raise Reject("process substitution")
                # A bare number glued to the operator is a file descriptor, not an argument.
                if start is not None and source[start:self.pos].isdigit():
                    parts, start = [], None
                end_word()
                self.pos += len(redirect)
                if redirect in ("<<", "<<-"):
                    heredocs.append((self.delimiter(), redirect == "<<-"))
                else:
                    redirect_target = True
            elif self.at("&&") or self.at("||") or self.at("|&"):
                end_command()
                self.pos += 2
            elif char in ";|":
                end_command()
                self.pos += 1
            elif char in "&()":
                raise Reject("background job, subshell or function")
            else:
                if start is None:
                    start = self.pos
                plain = _PLAIN.match(source, self.pos)
                if plain:
                    parts.append(plain.group())
                    self.pos = plain.end()
                else:
                    parts.append(self.word_piece())
        end_command()
        return commands

    def word_piece(self):
        char = self.source[self.pos]
        if char == "\\":
            self.pos += 2
            return self.source[self.pos - 1:self.pos]
        if char == "'":
            self.pos += 1
            return self.until_single_quote()
        if char == '"':
            self.pos += 1
            return self.double_quoted()
        if self.at("$'"):
            self.pos += 2
            return self.until_unescaped("'")
        if self.at("$("):
            self.pos += 2
            self.skip_substitution()
            return "$()"
        if self.at("${"):
            start = self.pos
            self.pos += 2
            self.skip_braced()
            return self.source[start:self.pos]
        if char == "`":
            self.pos += 1
            self.until_unescaped("`")
            return "``"
        self.pos += 1
        return char

    def until_single_quote(self):
        end = self.source.find("'", self.pos)
        if end < 0:
            raise Reject("unbalanced quote")
        text = self.source[self.pos:end]
        self.pos = end + 1
        return text

    def until_unescaped(self, closer):
        start = self.pos
        while self.pos < len(self.source):
            if self.source[self.pos] == "\\":
                self.pos += 2
                continue
            self.pos += 1
            if self.source[self.pos - 1] == closer:
                return self.source[start:self.pos - 1]
        raise Reject("unbalanced quote")

    def double_quoted(self):
        parts = []
        while self.pos < len(self.source):
            char = self.source[self.pos]
            if char == '"':
                self.pos += 1
                return "".join(parts)
            plain = _PLAIN_QUOTED.match(self.source, self.pos)
            if plain:
                parts.append(plain.group())
                self.pos = plain.end()
            elif char == "\\":
                parts.append(self.source[self.pos + 1:self.pos + 2])
                self.pos += 2
            elif self.at("$(") or char == "`":
                parts.append(self.word_piece())
            elif self.at("${"):
                start = self.pos
                self.pos += 2
                self.skip_quoted_braced()
                parts.append(self.source[start:self.pos])
            else:
                # "$$" is the process id, so a brace after it opens nothing.
                step = 2 if self.at("$$") else 1
                parts.append(self.source[self.pos:self.pos + step])
                self.pos += step
        raise Reject("unbalanced quote")

    def skip_quoted_braced(self):
        """${...} inside double quotes: quotes and substitutions nest afresh, a plain { does not."""
        while self.pos < len(self.source):
            char = self.source[self.pos]
            if char == "}":
                self.pos += 1
                return
            if char == "'":
                # Shells disagree on whether it quotes here, so where the string ends is unknown.
                raise Reject("single quote in a quoted expansion")
            if char == "\\":
                self.pos += 2
            elif char == '"' or char == "`" or self.at("$("):
                self.word_piece()
            elif self.at("${"):
                self.pos += 2
                self.skip_quoted_braced()
            else:
                self.pos += 2 if self.at("$$") else 1
        raise Reject("unbalanced brace")

    def skip_braced(self):
        depth = 1
        while self.pos < len(self.source):
            char = self.source[self.pos]
            if char in "\\'\"`" or self.at("$("):
                self.word_piece()
                continue
            self.pos += 1
            depth += {"{": 1, "}": -1}.get(char, 0)
            if not depth:
                return
        raise Reject("unbalanced brace")

    def skip_substitution(self):
        """Consumes up to the matching parenthesis; quotes and heredocs inside nest afresh."""
        # In $(( )) the tokens << and # are arithmetic, not a heredoc or a comment.
        arithmetic = self.at("(")
        depth, heredocs, word_start = 1, [], True
        while self.pos < len(self.source):
            char = self.source[self.pos]
            if char == "#" and word_start and not arithmetic:
                self.skip_comment()
                continue
            word_start = char in " \t\n;&|()"
            if char in "\\'\"`" or self.at("$'") or self.at("$(") or self.at("${"):
                self.word_piece()
            elif self.at("<<<"):
                self.pos += 3
            elif self.at("<<") and not arithmetic:
                strip_tabs = self.at("<<-")
                self.pos += 3 if strip_tabs else 2
                heredocs.append((self.delimiter(), strip_tabs))
            elif char == "\n":
                self.pos += 1
                if not self.skip_heredocs(heredocs):
                    raise Reject("unterminated heredoc")
            else:
                self.pos += 1
                depth += {"(": 1, ")": -1}.get(char, 0)
                if not depth:
                    if heredocs:
                        raise Reject("heredoc body outside its substitution")
                    return
        raise Reject("unterminated substitution")

    def skip_comment(self):
        end = self.source.find("\n", self.pos)
        self.pos = len(self.source) if end < 0 else end

    def delimiter(self):
        while self.at(" ") or self.at("\t"):
            self.pos += 1
        parts = []
        while self.pos < len(self.source) and self.source[self.pos] not in " \t\n;&|<>()":
            parts.append(self.word_piece())
        if not parts:
            raise Reject("heredoc without a delimiter")
        return "".join(parts)

    def skip_heredocs(self, heredocs):
        """Skips the pending bodies in order; False if the input ends inside one."""
        while heredocs:
            delimiter, strip_tabs = heredocs.pop(0)
            while True:
                if self.pos >= len(self.source):
                    return False
                end = self.source.find("\n", self.pos)
                end = len(self.source) if end < 0 else end
                line = self.source[self.pos:end]
                self.pos = end + 1
                if (line.lstrip("\t") if strip_tabs else line) == delimiter:
                    break
        return True


def _is_gradle_work(args):
    skip = False
    for arg in args:
        if skip:
            skip = False
        elif arg.startswith("-"):
            skip = arg in _GRADLE_VALUE_FLAGS
        else:
            task = arg.rsplit(":", 1)[-1]
            if task not in _GRADLE_NOT_WORK and _GRADLE_TASK.fullmatch(task):
                return True
    return False


def _is_make_test(args):
    skip = False
    for arg in args:
        if skip:
            skip = False
        elif arg in _MAKE_VALUE_FLAGS:
            skip = True
        elif arg in ("test", "check"):
            return True
    return False


def _action_of(argv):
    head, args = argv[0], argv[1:]
    if head == "gh":
        if args[:2] in (["pr", "diff"], ["pr", "review"]):
            return "review"
        if args[:2] == ["pr", "create"]:
            return "pr-create"
        if args[:2] == ["pr", "merge"]:
            return "pr-merge"
        if args[:1] == ["api"] and any(_REVIEWS_PATH.fullmatch(arg) for arg in args[1:]):
            return "review"
        return None
    if head in ("gradle", "gradlew") or head.endswith("/gradlew"):
        return "gradle" if _is_gradle_work(args) else None
    name = os.path.basename(head)
    if (
        name == "pytest"
        or (name in ("python", "python3") and args[:2] == ["-m", "pytest"])
        or (name in ("cargo", "go", "yarn", "pnpm", "npm") and args[:1] == ["test"])
        or (name == "npm" and args[:2] == ["run", "test"])
        or (name == "make" and _is_make_test(args))
    ):
        return "test-other"
    return None


def _strip_prefixes(command, words):
    """Drops assignments and wrappers; an unlisted wrapper flag stays as the head, which matches nothing."""
    # Advances an index: reslicing per prefix is quadratic and can outlast the hook timeout.
    total = len(words)

    def value(index):
        return words[index][0] if index < total else None

    def skip_assignments(index):
        while index < total and _ASSIGNMENT.match(command, words[index][1]):
            index += 1
        return index

    head = skip_assignments(0)
    while head < total:
        wrapper, rest = value(head), head + 1
        if wrapper == "!":
            pass
        elif wrapper == "time":
            if value(rest) == "-p":
                rest += 1
        elif wrapper == "nice":
            if value(rest) == "-n":
                rest += 2
        elif wrapper == "env":
            while rest < total:
                if value(rest) == "-i":
                    rest += 1
                elif value(rest) == "-u":
                    rest += 2
                elif _ASSIGNMENT.match(value(rest)):
                    rest += 1
                else:
                    break
        elif wrapper == "sudo":
            while value(rest) in ("-E", "-n"):
                rest += 1
        elif wrapper != "command":
            break
        head = rest
        # Only the shell's own keywords can be followed by shell assignments.
        if wrapper in ("!", "time"):
            head = skip_assignments(head)
    return words[head:]


def _captured_command(command, words):
    """Inside of $( ) when the simple command is only NAME=$(...) or NAME="$(...)", else None."""
    if len(words) != 1:
        return None
    _, start, end = words[0]
    raw = command[start:end]
    assignment = _ASSIGNMENT.match(raw)
    if not assignment:
        return None
    # The source, not the scanned value: '$(x)' scans alike but is literal text.
    value = raw[assignment.end():]
    quote = '"' if value.startswith('"') else ""
    if not value.startswith(quote + "$("):
        return None
    scanner = Scanner(value)
    scanner.pos = len(quote) + 2
    scanner.skip_substitution()
    if value[scanner.pos:] != quote:
        return None
    return value[len(quote) + 2:scanner.pos - 1]


def classify(command, depth=0):
    """Actions in order of appearance, without repeats; [] for anything rejected."""
    actions = []
    try:
        for words in Scanner(command).scan():
            captured = None if depth else _captured_command(command, words)
            if captured is not None:
                actions += [item for item in classify(captured, depth + 1) if item not in actions]
                continue
            words = _strip_prefixes(command, words)
            if not words:
                continue
            head, offset = words[0][:2]
            if command.startswith(("$(", "`"), offset):
                raise Reject("substitution as the command")
            # A quoted "if" is an ordinary command name, so compare against the source too.
            if head in _COMPOUND and command.startswith(head, offset):
                raise Reject("compound command")
            argv = [word[0] for word in words]
            shell = os.path.basename(head) in ("bash", "sh", "zsh", "dash")
            if head == "eval" or (shell and any(re.fullmatch(r"-[A-Za-z]*c", arg) for arg in argv[1:])):
                raise Reject("wrapped command")
            action = _action_of(argv)
            if action and action not in actions:
                actions.append(action)
    except (Reject, RecursionError):
        return []
    return actions


def _read_routes(path):
    try:
        with open(path, encoding="utf-8") as handle:
            routes = json.load(handle)["routes"]
        return {action: slugs for action, slugs in routes.items() if isinstance(slugs, list)}
    except Exception:
        return {}


def load_routes(kb_root):
    here = os.path.dirname(os.path.realpath(__file__))
    routes = _read_routes(os.path.join(here, "action-routes.json"))
    local = os.environ.get("KB_ACTION_ROUTES_LOCAL") or os.path.join(kb_root, "action-routes.local.json")
    routes.update(_read_routes(local))
    return routes


def _entry_line(slug, kb_root, kbentry):
    if not isinstance(slug, str) or not _SLUG.fullmatch(slug):
        return None
    private = os.environ.get("KB_PRIVATE_DIR") or os.path.join(kb_root, "private")
    for directory in (os.path.join(kb_root, "entries"), private):
        path = os.path.join(directory, slug + ".md")
        if not os.path.isfile(path):
            continue
        try:
            entry = kbentry.parse_entry(path)
        except kbentry.EntryError:
            return None
        if entry.status != "active":
            return None
        description = " ".join(entry.description.split())
        if len(description) > MAX_DESCRIPTION:
            description = description[:MAX_DESCRIPTION - 1].rstrip() + "\N{HORIZONTAL ELLIPSIS}"
        return "- {}: {} (full: ~/.agents/kb/search-kb.sh {} --full)".format(slug, description, slug)
    return None


def _claim_path(identity, action):
    state = os.environ.get("KB_REMINDER_STATE_DIR") or os.path.join(
        os.environ.get("TMPDIR") or "/tmp", "claude-kb-action-reminder"
    )
    key = "\0".join(identity + (action,)).encode("utf-8", "surrogatepass")
    return os.path.join(state, hashlib.sha256(key).hexdigest())


def _claim(path, strict):
    """False if someone else holds the claim. An unusable state dir must not mute a reminder, but with
    strict (a deny follows) True only if this call recorded the claim, so nothing is denied twice."""
    try:
        os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
        os.close(os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600))
    except FileExistsError:
        # makedirs raises this too, when the state dir path is a regular file.
        return not strict and not os.path.isfile(path)
    except OSError:
        return not strict
    return True


def build_context(payload, kb_root, pre):
    if payload.get("tool_name") != "Bash":
        return ""
    tool_input = payload.get("tool_input")
    command = tool_input.get("command") or tool_input.get("cmd")
    # The command alone is capped: the payload also carries tool output, which is never scanned.
    if not isinstance(command, str) or len(command) > MAX_COMMAND:
        return ""
    actions = classify(command)
    if not actions:
        return ""

    routes = load_routes(kb_root)
    # pr-merge belongs to PreToolUse and everything else to PostToolUse, so nothing shows twice.
    actions = [action for action in actions if (action == "pr-merge") == pre and routes.get(action)]
    if not actions:
        return ""

    # Imported late and from beside the real file: installed copies are symlinks.
    sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))
    import kbentry

    session = payload.get("session_id")
    identity = None
    context = ""
    for action in actions:
        separator = "\n" if context else ""
        header = "KB reminders for {}:".format(action)
        block = header
        for slug in dict.fromkeys(item for item in routes[action] if isinstance(item, str)):
            line = _entry_line(slug, kb_root, kbentry)
            if line and len(context + separator + block + "\n" + line) <= MAX_CONTEXT:
                block += "\n" + line
        if block == header:
            continue
        # Keyed only once there is something to show: resolving the project forks git,
        # and a claim made earlier would mute an entry that is fixed later.
        # Without a session there is nothing safe to key on: a shared key would mute other sessions.
        if isinstance(session, str) and session:
            if identity is None:
                agent = payload.get("agent_id")
                cwd = payload.get("cwd")
                identity = (
                    session,
                    agent if isinstance(agent, str) and agent else "main",
                    kbentry.resolve_project(cwd if isinstance(cwd, str) else ""),
                )
            if not _claim(_claim_path(identity, action), strict=pre):
                continue
        elif pre:
            continue
        context += separator + block
    return context


def main(argv=None):
    try:
        parser = argparse.ArgumentParser()
        parser.add_argument("mode", choices=["hook"])
        parser.add_argument("--kb-root", required=True)
        args = parser.parse_args(argv)
        payload = json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))
        pre = payload.get("hook_event_name") == "PreToolUse"
        context = build_context(payload, args.kb_root, pre)
        if context:
            if pre:
                fields = {"permissionDecision": "deny", "permissionDecisionReason": _STOPPED_ONCE + "\n" + context}
            else:
                fields = {"additionalContext": context}
            output = {"hookSpecificOutput": dict(fields, hookEventName="PreToolUse" if pre else "PostToolUse")}
            # ensure_ascii (the default) keeps the print safe under LANG=C.
            sys.stdout.write(json.dumps(output, separators=(",", ":")) + "\n")
    except BaseException:
        # A hook failure must never surface in the session.
        pass
    return 0


if __name__ == "__main__":
    sys.exit(main())
