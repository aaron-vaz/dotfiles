"""Tests for kbentry. Run through test-kbentry.sh, which isolates HOME and git."""

import os
import shutil
import subprocess
import tempfile
import unittest
from unittest import mock

import kbentry

FRONTMATTER = "---\nname: sample\n---\n"


class TempDirTest(unittest.TestCase):
    def setUp(self):
        self.root = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.root)

    def write(self, relative, content):
        path = os.path.join(self.root, relative)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", encoding="utf-8", newline="") as handle:
            handle.write(content)
        return path

    def parse(self, content, name="entry.md"):
        return kbentry.parse_entry(self.write(name, content))


class ParseEntryTest(TempDirTest):
    def test_metadata_and_properties(self):
        # Given
        content = (
            "---\n"
            'name: "Quoted name"\n'
            "description: first: second # not a comment\n"
            "type: feedback\n"
            "status: active\n"
            "date: 2030-01-02\n"
            'tags: [a, "b", \'c, d\', don\'t]\n'
            "project: demo\n"
            "critical: true\n"
            'promoted_to: ""\n'
            "---\n"
            "body\n"
        )

        # When
        entry = self.parse(content, "2030-01-02-demo.md")

        # Then
        self.assertEqual("2030-01-02-demo", entry.slug)
        self.assertEqual("Quoted name", entry.name)
        self.assertEqual("first: second # not a comment", entry.description)
        self.assertEqual("feedback", entry.type)
        self.assertEqual("active", entry.status)
        self.assertEqual("2030-01-02", entry.date)
        self.assertEqual(["a", "b", "c, d", "don't"], entry.tags)
        self.assertEqual("demo", entry.project)
        self.assertTrue(entry.critical)
        self.assertEqual("", entry.meta["promoted_to"])
        self.assertEqual("body\n", entry.body)
        self.assertEqual(12, entry.body_start_line)

    def test_absent_fields(self):
        # Given
        content = "---\ntags: []\ncritical: yes\n---\n"

        # When
        entry = self.parse(content)

        # Then
        self.assertEqual("", entry.project)
        self.assertEqual("", entry.date)
        self.assertEqual([], entry.tags)
        self.assertFalse(entry.critical)
        self.assertEqual([], entry.sections)

    def test_leading_comments_and_blank_lines(self):
        cases = {
            "single line banner": ("<!-- banner -->\n", 5),
            "multi-line banner holding a fence": ("<!--\n---\nbanner\n-->\n", 8),
            "several comments": ("<!-- a --> <!-- b\n --> <!-- c -->\n\n<!-- d -->\n", 8),
            "blank lines": ("\n\n\n", 7),
            "byte order mark": ("\ufeff", 4),
        }
        for label, (prefix, body_start_line) in cases.items():
            with self.subTest(label):
                # Given
                content = prefix + FRONTMATTER + "text\n"

                # When
                entry = self.parse(content)

                # Then
                self.assertEqual("sample", entry.name)
                self.assertEqual(body_start_line, entry.body_start_line)

    def test_crlf_line_endings(self):
        # Given
        content = "---\r\nname: sample\r\n---\r\n## Head\r\ntext\r\n"

        # When
        entry = self.parse(content)

        # Then
        self.assertEqual("sample", entry.name)
        self.assertEqual([kbentry.Section("Head", 2, 4, "text")], entry.sections)

    def test_first_duplicate_key_wins(self):
        # Given
        content = "---\nname: first\nname: second\n---\n"

        # When
        entry = self.parse(content)

        # Then
        self.assertEqual("first", entry.name)

    def test_rejected_shapes(self):
        cases = {
            "": "empty file",
            "\n  \n": "empty file",
            "# Title\n\ntext\n": "no frontmatter",
            "<!-- only a comment -->\n": "no frontmatter",
            "<!-- a --> trailing\n" + FRONTMATTER: "no frontmatter",
            "<!-- open\n" + FRONTMATTER: "unclosed comment",
            "---\nname: sample\n": "missing closing fence",
            "---\nouter:\n  inner: value\n---\n": "nested or indented metadata",
            "---\ntags:\n- a\n---\n": "block list",
            "---\ntags:\n  - a\n---\n": "nested or indented metadata",
            "---\njust words\n---\n": "not a key: value line",
        }
        for content, reason in cases.items():
            with self.subTest(content=content):
                # Given
                path = self.write("bad.md", content)

                # When
                with self.assertRaises(kbentry.EntryError) as raised:
                    kbentry.parse_entry(path)

                # Then
                self.assertEqual(reason, raised.exception.reason)
                self.assertEqual(path, raised.exception.path)

    def test_error_message_does_not_quote_content(self):
        # Given
        path = self.write("bad.md", "---\nsensitive words\n---\n")

        # When
        with self.assertRaises(kbentry.EntryError) as raised:
            kbentry.parse_entry(path)

        # Then
        self.assertEqual("not a key: value line (line 2)", str(raised.exception))

    def test_unreadable_and_undecodable_files(self):
        # Given
        binary = os.path.join(self.root, "binary.md")
        with open(binary, "wb") as handle:
            handle.write(bytes([255, 254, 0]))
        cases = {binary: "not UTF-8", os.path.join(self.root, "missing.md"): "unreadable"}

        for path, reason in cases.items():
            # When
            with self.assertRaises(kbentry.EntryError) as raised:
                kbentry.parse_entry(path)

            # Then
            self.assertEqual(reason, raised.exception.reason)


class SectionTest(TempDirTest):
    def test_sections_and_line_numbers(self):
        # Given
        content = FRONTMATTER + (
            "intro\n"
            "# One\n"
            "a\x0cb\u2028c\n"
            "## Two ##\n"
            "#### deeper\n"
            "#tag\n"
            "### Three in C#\n"
        )

        # When
        entry = self.parse(content)

        # Then
        self.assertEqual(
            [
                kbentry.Section("", 0, 4, "intro"),
                kbentry.Section("One", 1, 5, "a\x0cb\u2028c"),
                kbentry.Section("Two", 2, 7, "#### deeper\n#tag"),
                kbentry.Section("Three in C#", 3, 10, ""),
            ],
            entry.sections,
        )

    def test_headings_inside_fenced_code_are_ignored(self):
        # Given
        content = FRONTMATTER + (
            "## Real\n"
            "```bash\n# comment\n```\n"
            "~~~\n```\n## inside tildes\n~~~\n"
            "````\n```\n## inside long fence\n````\n"
            "```inline``` code\n"
            "## Also real\n"
            "```\n## never closed\n"
        )

        # When
        entry = self.parse(content)

        # Then
        self.assertEqual(["Real", "Also real"], [section.heading for section in entry.sections])
        self.assertEqual(17, entry.sections[1].line)


class CorpusTest(TempDirTest):
    def test_stores_order_and_errors(self):
        # Given
        self.write("kb/entries/b.md", FRONTMATTER)
        self.write("kb/entries/a.md", "")
        self.write("kb/entries/notes.txt", FRONTMATTER)
        self.write("kb/entries/.hidden.md", FRONTMATTER)
        self.write("kb/entries/dir.md/nested.md", FRONTMATTER)
        self.write("real-private/p.md", FRONTMATTER)
        self.write("real-private/sources/nested.md", FRONTMATTER)
        os.symlink(os.path.join(self.root, "real-private"), os.path.join(self.root, "kb", "private"))
        self.write("kb/entries/archive/old.md", FRONTMATTER)
        self.write("kb/private/archive/older.md", FRONTMATTER)
        kb_root = os.path.join(self.root, "kb")

        def summary(**kwargs):
            return [
                (os.path.basename(item.path), type(item).__name__, visibility, archived)
                for item, visibility, archived in kbentry.iter_corpus(kb_root, **kwargs)
            ]

        # When
        live = summary()
        everything = summary(include_archive=True)

        # Then
        expected = [
            ("a.md", "EntryError", "public", False),
            ("b.md", "Entry", "public", False),
            ("p.md", "Entry", "private", False),
        ]
        self.assertEqual(expected, live)
        self.assertEqual(
            expected + [("old.md", "Entry", "public", True), ("older.md", "Entry", "private", True)],
            everything,
        )

    def test_private_dir_override_and_missing_stores(self):
        # Given
        self.write("elsewhere/x.md", FRONTMATTER)

        # When
        found = list(kbentry.iter_corpus(
            os.path.join(self.root, "absent"),
            private_dir=os.path.join(self.root, "elsewhere"),
            include_archive=True,
        ))

        # Then
        self.assertEqual([("x", "private", False)], [(item.slug, vis, arch) for item, vis, arch in found])

    def summary(self, **kwargs):
        return [
            (os.path.basename(item.path), type(item).__name__, visibility, archived)
            for item, visibility, archived in kbentry.iter_corpus(os.path.join(self.root, "kb"), **kwargs)
        ]

    def test_nested_folders_are_corpus(self):
        # Given
        self.write("kb/entries/rules/r.md", FRONTMATTER)
        self.write("kb/private/projects/demo/p.md", FRONTMATTER)
        self.write("kb/private/top.md", FRONTMATTER)

        # When
        found = self.summary()

        # Then
        self.assertEqual(
            [
                ("r.md", "Entry", "public", False),
                ("top.md", "Entry", "private", False),
                ("p.md", "Entry", "private", False),
            ],
            found,
        )

    def test_non_entry_markdown_is_not_corpus(self):
        # Given
        self.write("kb/private/AGENTS.md", "# no frontmatter\n")
        self.write("kb/private/README.md", "# no frontmatter\n")
        self.write("kb/private/projects/demo/AGENTS.md", FRONTMATTER)
        self.write("kb/private/sources/s.md", FRONTMATTER)
        self.write("kb/private/projects/demo/companion/BRIEF.md", FRONTMATTER)
        self.write("kb/private/projects/.hidden/h.md", FRONTMATTER)
        self.write("kb/private/projects/loose.md", FRONTMATTER)
        self.write("kb/private/rules/deeper/d.md", FRONTMATTER)
        self.write("kb/private/2026-10-18-audit/x.md", FRONTMATTER)

        # When
        found = self.summary(include_archive=True)

        # Then
        self.assertEqual([], found)

    def test_store_archive_folder_is_archived(self):
        # Given
        self.write("kb/private/archive/projects/demo/a.md", FRONTMATTER)
        self.write("kb/entries/archive/rules/b.md", FRONTMATTER)

        # When
        live = self.summary()
        everything = self.summary(include_archive=True)

        # Then
        self.assertEqual([], live)
        self.assertEqual(
            [
                ("b.md", "Entry", "public", True),
                ("a.md", "Entry", "private", True),
            ],
            everything,
        )

    def test_legacy_archive_is_ignored(self):
        # Given
        self.write("kb/archive/entries/old.md", FRONTMATTER)
        self.write("kb/archive/private/older.md", FRONTMATTER)

        # When
        found = self.summary(include_archive=True)

        # Then
        self.assertEqual([], found)

    def test_find_live_entry(self):
        # Given
        kb_root = os.path.join(self.root, "kb")
        rule = self.write("kb/entries/rules/r.md", FRONTMATTER)
        project = self.write("kb/private/projects/demo/p.md", FRONTMATTER)
        self.write("kb/private/archive/rules/shelved.md", FRONTMATTER)
        self.write("kb/private/AGENTS.md", FRONTMATTER)
        elsewhere = self.write("elsewhere/rules/e.md", FRONTMATTER)
        cases = {"r": rule, "p": project, "shelved": None, "AGENTS": None, "absent": None}

        for slug, expected in cases.items():
            with self.subTest(slug):
                # When
                found = kbentry.find_live_entry(kb_root, slug)

                # Then
                self.assertEqual(expected, found)

        # When
        overridden = kbentry.find_live_entry(kb_root, "e", private_dir=os.path.join(self.root, "elsewhere"))

        # Then
        self.assertEqual(elsewhere, overridden)
        self.assertIsNone(kbentry.find_live_entry(kb_root, "p", private_dir=os.path.join(self.root, "elsewhere")))


class SortTest(TempDirTest):
    def test_newest_first(self):
        # Given
        dates = {
            "zz-field": "2030-03-01",
            "2030-02-01-slug-only": "",
            "2030-01-01-field-beats-slug": "2030-04-01",
            "2030-02-15-bad-field": "2030-02-30",
            "b-tie": "2030-01-01",
            "a-tie": "2030-01-01",
            "undated-b": "YYYY-MM-DD",
            "undated-a": "",
            "2030-13-01-bad-slug": "20300501",
        }
        entries = [
            self.parse("---\ndate: {}\n---\n".format(date), slug + ".md")
            for slug, date in dates.items()
        ]

        # When
        result = [entry.slug for entry in kbentry.sort_newest_first(entries)]

        # Then
        self.assertEqual(
            [
                "2030-01-01-field-beats-slug",
                "zz-field",
                "2030-02-15-bad-field",
                "2030-02-01-slug-only",
                "a-tie",
                "b-tie",
                "2030-13-01-bad-slug",
                "undated-a",
                "undated-b",
            ],
            result,
        )


class ResolveProjectTest(TempDirTest):
    def git(self, cwd, *args):
        subprocess.run(["git"] + list(args), cwd=cwd, check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def make_repo(self, name):
        repo = os.path.join(self.root, name)
        os.mkdir(repo)
        self.git(repo, "init", "-q")
        self.git(repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid",
                 "-c", "commit.gpgsign=false", "commit", "-q", "--allow-empty", "-m", "init")
        return repo

    def test_repo_root_nested_dir_and_linked_worktree(self):
        # Given
        repo = self.make_repo("main-repo")
        nested = os.path.join(repo, "one", "two")
        os.makedirs(nested)
        worktree = os.path.join(self.root, "other-name")
        self.git(repo, "worktree", "add", "-q", worktree)

        for cwd in (repo, repo + os.sep, nested, worktree, os.path.join(repo, ".git")):
            with self.subTest(cwd=cwd):
                # When
                project = kbentry.resolve_project(cwd)

                # Then
                self.assertEqual("main-repo", project)

    def test_bare_repo(self):
        # Given
        self.git(self.root, "init", "-q", "--bare", "stored.git")

        # When
        project = kbentry.resolve_project(os.path.join(self.root, "stored.git"))

        # Then
        self.assertEqual("stored", project)

    def test_git_environment_cannot_redirect(self):
        # Given
        repo = self.make_repo("wanted")
        decoy = os.path.join(self.make_repo("decoy"), ".git")
        env = {"GIT_DIR": decoy, "GIT_COMMON_DIR": decoy, "GIT_WORK_TREE": self.root,
               "GIT_INDEX_FILE": os.path.join(decoy, "index")}

        # When
        with mock.patch.dict(os.environ, env):
            project = kbentry.resolve_project(repo)

        # Then
        self.assertEqual("wanted", project)

    def test_fallbacks(self):
        # Given
        plain = os.path.join(self.root, "plain-dir")
        os.mkdir(plain)
        cases = {
            plain: "plain-dir",
            plain + os.sep: "plain-dir",
            os.path.join(self.root, "does-not-exist"): "does-not-exist",
            "": "",
            None: "",
        }

        for cwd, expected in cases.items():
            with self.subTest(cwd=cwd):
                # When
                project = kbentry.resolve_project(cwd)

                # Then
                self.assertEqual(expected, project)

    def test_git_failures_never_raise(self):
        failures = [OSError("no git"), subprocess.TimeoutExpired("git", 1)]
        for failure in failures:
            with self.subTest(failure=type(failure).__name__):
                # Given
                with mock.patch.object(kbentry.subprocess, "run", side_effect=failure):
                    # When
                    project = kbentry.resolve_project(self.root)

                # Then
                self.assertEqual(os.path.basename(self.root), project)


class FindKbRootTest(unittest.TestCase):
    def test_environment_override_and_default(self):
        # Given
        default = os.path.expanduser("~/.agents/kb")

        for value, expected in (("/somewhere/kb", "/somewhere/kb"), ("", default)):
            with mock.patch.dict(os.environ, {"KB_ROOT": value}):
                # When
                root = kbentry.find_kb_root()

            # Then
            self.assertEqual(expected, root)


if __name__ == "__main__":
    unittest.main()
