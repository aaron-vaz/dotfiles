"""Tests for kb_semantic.py. Run through test-semantic.sh, which isolates the environment."""

import glob
import json
import os
import shutil
import sqlite3
import stat
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(HERE, "kb_semantic.py")
sys.path.insert(0, HERE)

import kb_semantic  # noqa: E402
import kbentry  # noqa: E402


class KbTestCase(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.tmp)
        self.root = os.path.join(self.tmp, "kb")
        self.private = os.path.join(self.root, "private")
        self.cache = os.path.join(self.tmp, "cache")
        for store in ("entries", "private", "entries/archive", "private/archive"):
            os.makedirs(os.path.join(self.root, store))
        self.env = dict(os.environ, KB_SEMANTIC_CACHE=self.cache, KB_SEMANTIC_EMBEDDER="fake",
                        KB_SEMANTIC_STATS="1")

    def entry(self, slug, body="## Notes\nplain filler\n", store="entries", preface="", **meta):
        fields = {"name": slug, "description": "about " + slug, "type": "knowledge", "status": "active",
                  "date": "2026-01-01", "tags": "[]"}
        fields.update(meta)
        header = "".join("{}: {}\n".format(key, value) for key, value in fields.items())
        path = os.path.join(self.root, store, slug + ".md")
        with open(path, "w", encoding="utf-8") as handle:
            handle.write("{}---\n{}---\n{}".format(preface, header, body))
        return path

    def command(self, name, *extra, **kwargs):
        argv = [kwargs.get("python", sys.executable), "-B", SCRIPT, name,
                "--kb-root", kwargs.get("root", self.root), "--private-dir", kwargs.get("private", self.private)]
        return argv + list(extra)

    def run_command(self, name, *extra, **kwargs):
        code = kwargs.pop("code", 0)
        env = kwargs.pop("env", self.env)
        result = subprocess.run(self.command(name, *extra, **kwargs), env=env, cwd=self.tmp,
                                capture_output=True, text=True, timeout=120)
        self.assertEqual(code, result.returncode, result.stderr)
        return result

    def search(self, query, *options, **kwargs):
        mode = kwargs.pop("mode", "hybrid")
        result = self.run_command("search", "--mode", mode, "--json", *options, "--", query, **kwargs)
        return json.loads(result.stdout)["results"]

    def slugs(self, query, *options, **kwargs):
        return [item["slug"] for item in self.search(query, *options, **kwargs)]

    def database(self):
        paths = glob.glob(os.path.join(self.cache, "index", "*.db"))
        self.assertEqual(1, len(paths))
        return paths[0]

    def query_database(self, sql):
        db = sqlite3.connect(self.database())
        try:
            rows = db.execute(sql).fetchall()
            db.commit()
            return rows
        finally:
            db.close()

    def row_counts(self):
        return tuple(self.query_database("SELECT count(*) FROM " + table)[0][0]
                     for table in ("passages", "passages_fts"))


class ParsingTest(KbTestCase):
    def test_entry_with_leading_comment_is_indexed_with_its_metadata(self):
        # Given
        self.entry("banner", store="private", preface="<!-- PRIVATE\nbanner -->\n\n", project="orchard")

        # When
        results = self.search("filler", "--project", "orchard")

        # Then
        self.assertEqual(["banner"], [item["slug"] for item in results])
        self.assertEqual("private", results[0]["visibility"])

    def test_empty_and_malformed_files_are_skipped_and_counted(self):
        # Given
        self.entry("good")
        for name, content in (("empty.md", ""), ("broken.md", "---\nname: x\n")):
            with open(os.path.join(self.root, "entries", name), "w") as handle:
                handle.write(content)

        # When
        result = self.run_command("search", "--mode", "semantic", "--json", "--", "filler")

        # Then
        self.assertIn("skipped 2 entries", result.stderr)
        self.assertEqual(["good"], [item["slug"] for item in json.loads(result.stdout)["results"]])

    def test_long_sections_split_into_bounded_passages_with_source_lines(self):
        # Given
        lines = "".join(" ".join("w{}".format(n) for n in range(50)) + "\n" for _ in range(6))
        tail = "tail " * 24 + "end"
        path = self.entry("long", body="## First\n" + lines + "## Second\n\n" + tail + "\n")
        with open(path) as handle:
            source = handle.read().split("\n")
        first_line = source.index("## First") + 2

        # When
        passages = kb_semantic.split_passages(kbentry.parse_entry(path))

        # Then
        self.assertEqual([120, 120, 60, 25], [len(text.split()) for _, _, text in passages])
        self.assertEqual(["First", "First", "First", "Second"], [heading for heading, _, _ in passages])
        self.assertEqual([first_line, first_line + 2, first_line + 4, source.index(tail) + 1],
                         [line for _, line, _ in passages])

    def passages(self, body):
        path = self.entry("shaped", body=body)
        with open(path) as handle:
            source = handle.read().split("\n")
        return kb_semantic.split_passages(kbentry.parse_entry(path)), source

    def test_link_only_sections_are_left_out(self):
        # Given
        body = ("Related: [[first-note]]\n\n## Body\n" + "plain " * 25
                + "\n\n## Related\n\n- [[other-note]]\n- [[third-note|label]], [[fourth-note]]\n")

        # When
        passages, _ = self.passages(body)

        # Then
        self.assertEqual(["Body"], [heading for heading, _, _ in passages])
        self.assertNotIn("[[", passages[0][2])

    def test_short_tail_of_a_long_section_does_not_stand_alone(self):
        # Given
        body = "## Body\n" + "plain " * 120 + "\nRelated: [[first-note]], [[second-note]]\n"

        # When
        passages, _ = self.passages(body)

        # Then
        self.assertEqual(1, len(passages))
        self.assertTrue(passages[0][2].endswith("Related: [[first-note]], [[second-note]]"), passages[0][2])

    def test_a_shell_test_is_not_taken_for_a_link(self):
        # Given
        body = "## Check\n```sh\n[[ -f marker ]]\n```\n"

        # When
        passages, _ = self.passages(body)

        # Then
        self.assertIn("[[ -f marker ]]", passages[0][2])

    def test_short_section_joins_the_previous_passage(self):
        # Given
        body = "## Host\n" + "plain " * 25 + "\n## Small ABC-12\ntiny remark [[a-note]]\n"

        # When
        passages, source = self.passages(body)

        # Then
        self.assertEqual(1, len(passages))
        heading, line, text = passages[0]
        self.assertEqual(("Host", source.index("## Host") + 2), (heading, line))
        self.assertTrue(text.endswith("plain ## Small ABC-12 tiny remark [[a-note]]"), text)

    def test_leading_short_section_joins_the_next_passage(self):
        # Given
        body = "# Title\nopening remark\n## Body\n" + "plain " * 25 + "\n"

        # When
        passages, source = self.passages(body)

        # Then
        self.assertEqual([("Title", source.index("opening remark") + 1,
                           "opening remark ## Body " + " ".join(["plain"] * 25))], passages)

    def test_heading_without_text_leaves_the_next_section_in_charge(self):
        # Given
        body = "# Title\n## Body\n" + "plain " * 25 + "\n"

        # When
        passages, source = self.passages(body)

        # Then
        self.assertEqual([("Body", source.index("## Body") + 2, "# Title " + " ".join(["plain"] * 25))],
                         passages)

    def test_many_short_sections_stay_bounded_and_lose_no_words(self):
        # Given
        body = "".join("## Part {0}\nalpha{0} beta{0} gamma{0} delta{0} epsilon{0}\n".format(n) for n in range(60))
        body = "## Long\n" + "plain " * 130 + "\n" + body

        # When
        passages, source = self.passages(body)

        # Then
        limit = kb_semantic.PASSAGE_WORDS + 2 * kb_semantic.MIN_SECTION_WORDS
        self.assertLessEqual(max(len(text.split()) for _, _, text in passages), limit)
        found = " ".join(heading + " " + text for heading, _, text in passages).split()
        self.assertLessEqual({word for word in body.split() if word != "##"}, set(found))
        for _, line, text in passages:
            self.assertIn(text.split()[0], source[line - 1].split())

    def test_identifier_in_a_short_section_is_still_found(self):
        # Given
        self.entry("holder", body="## Host\n" + "plain " * 25 + "\n## Code\n`ERR_ZX81`\n")
        self.entry("other", body="## Host\n" + "plain " * 25 + "\n")

        # When
        results = self.search("ERR_ZX81")

        # Then
        self.assertEqual("holder", results[0]["slug"])
        self.assertIn("`ERR_ZX81`", results[0]["passage"])

    def test_headings_inside_code_fences_do_not_start_sections(self):
        # Given
        self.entry("fenced", body="## Real\n```sh\n## not a heading\necho zebra\n```\n")

        # When
        results = self.search("zebra")

        # Then
        self.assertEqual("Real", results[0]["heading"])
        self.assertEqual((1, 1), self.row_counts())

    def test_bodiless_entry_is_findable_by_its_description(self):
        # Given
        self.entry("bare", body="", description="quokka habits")

        # When
        results = self.search("quokka")

        # Then
        self.assertEqual(["bare"], [item["slug"] for item in results])


class RankingTest(KbTestCase):
    def crowd(self):
        for number in range(12):
            self.entry("crowd-{:02d}".format(number), body="## Notes\nzebra zebra zebra\n",
                       description="zebra zebra", tags="[common-extra]")

    def test_exact_slug_ranks_first_without_prefix_matching(self):
        # Given
        self.entry("ticket-123", body="## Notes\nticket 12 ticket 12 ticket 12\n", description="ticket 12")
        self.entry("ticket-12", body="## Notes\nunrelated words entirely\n", description="other")

        for mode in ("hybrid", "semantic"):
            # When
            exact = self.slugs("ticket-12", mode=mode)
            longer = self.slugs("ticket-123", mode=mode)

            # Then
            self.assertEqual("ticket-12", exact[0])
            self.assertEqual("ticket-123", longer[0])

    def test_filters_apply_before_the_limit(self):
        # Given
        self.crowd()
        weak = "## Notes\nzebra among many other unrelated words about gardens and rivers\n"
        self.entry("tagged", body=weak, tags="[common]")
        self.entry("typed", body=weak, type="feedback")
        self.entry("projected", body=weak, project="orchard")
        self.entry("tag-projected", body=weak, tags="[meadow]")
        self.entry("done", body=weak, status="completed")
        self.entry("hidden", body=weak, store="private")
        cases = [
            (["--tag", "common"], ["tagged"]),
            (["--type", "feedback"], ["typed"]),
            (["--project", "orchard"], ["projected"]),
            (["--project", "meadow"], ["tag-projected"]),
            (["--status", "completed"], ["done"]),
            (["--visibility", "private"], ["hidden"]),
            (["--project", "orch"], []),
        ]

        # the filtered entries must be out of reach of an unfiltered top three
        unfiltered = self.slugs("zebra", "--limit", "3")
        self.assertEqual([], [slug for slug in unfiltered if not slug.startswith("crowd-")])

        for options, expected in cases:
            for mode in ("hybrid", "semantic"):
                # When
                found = self.slugs("zebra", "--limit", "3", *options, mode=mode)

                # Then
                self.assertEqual(expected, found, options)

    def test_status_plan_and_archive_defaults(self):
        # Given
        self.entry("live")
        self.entry("finished", status="completed")
        self.entry("roadmap", type="plan")
        self.entry("old", store="entries/archive", status="completed")
        self.entry("old-plan", store="private/archive", type="plan")

        # When
        default = self.slugs("filler")
        everything = self.slugs("filler", "--all")
        plans = self.slugs("filler", "--include-plans")
        typed = self.slugs("filler", "--type", "plan")
        archived = self.slugs("filler", "--include-archive")
        excluded_slug = self.slugs("finished")

        # Then
        self.assertEqual({"live"}, set(default))
        self.assertEqual({"live", "finished"}, set(everything))
        self.assertEqual({"live", "roadmap"}, set(plans))
        self.assertEqual({"roadmap"}, set(typed))
        self.assertEqual({"live", "old"}, set(archived))
        self.assertNotIn("finished", excluded_slug)

    def test_excluded_exact_slug_returns_nothing_but_a_note(self):
        # Given
        self.entry("retired", status="completed")
        self.entry("neighbour", body="## Notes\nretired\n")
        env = dict(self.env)
        del env["KB_SEMANTIC_STATS"]

        for mode in ("hybrid", "semantic"):
            # When
            as_json = self.run_command("search", "--mode", mode, "--json", "--", " retired ", env=env)
            as_text = self.run_command("search", "--mode", mode, "--", "retired", env=env)
            unfiltered = self.slugs("retired", "--all", mode=mode)

            # Then
            self.assertEqual([], json.loads(as_json.stdout)["results"])
            self.assertEqual("", as_text.stdout)
            for result in (as_json, as_text):
                self.assertEqual(1, len(result.stderr.splitlines()), result.stderr)
                self.assertIn('"retired" is an entry', result.stderr)
            self.assertEqual("retired", unfiltered[0])

    def test_hidden_plans_and_archive_do_not_use_up_the_limit(self):
        # Given
        for number in range(4):
            self.entry("plan-{}".format(number), body="zebra zebra\n", description="zebra", type="plan")
            self.entry("old-{}".format(number), body="zebra zebra\n", description="zebra",
                       store="entries/archive")
        self.entry("live", body="zebra among many other unrelated words about gardens and rivers\n")

        for mode in ("hybrid", "semantic"):
            # When
            found = self.slugs("zebra", "--limit", "3", mode=mode)

            # Then
            self.assertEqual(["live"], found)

    def test_default_limit_is_ten_and_one_result_per_entry(self):
        # Given
        self.crowd()
        self.entry("twice", body="## A\nzebra\n## B\nzebra\n")

        # When
        limited = self.slugs("zebra")
        all_found = self.slugs("zebra", "--limit", "50")

        # Then
        self.assertEqual(10, len(limited))
        self.assertEqual(13, len(set(all_found)))
        self.assertEqual(13, len(all_found))

    def test_query_syntax_is_not_interpreted(self):
        # Given
        self.entry("only")

        for query in ('"unbalanced AND (', "-- --json", "***"):
            # When
            found = self.slugs(query)

            # Then
            self.assertEqual(["only"], found)


class OutputTest(KbTestCase):
    def test_text_output_marks_private_entries_and_trims_passages(self):
        # Given
        path = self.entry("secret", body="## Detail\n" + "walrus " * 100 + "\n", store="private")
        with open(path) as handle:
            line = handle.read().split("\n").index("## Detail") + 2

        # When
        output = self.run_command("search", "--mode", "hybrid", "--", "walrus").stdout.split("\n")

        # Then
        self.assertEqual("1. *secret [active] {}:{} # Detail".format(path, line), output[0])
        self.assertTrue(output[1].startswith("    walrus"))
        self.assertLessEqual(len(output[1]), 4 + 300 + 3)

    def test_preamble_is_shown_as_intro_in_text_but_not_in_json(self):
        # Given
        self.entry("plain", body="walrus notes\n")

        # When
        output = self.run_command("search", "--mode", "hybrid", "--", "walrus").stdout.split("\n")
        results = self.search("walrus")

        # Then
        self.assertTrue(output[0].endswith(" # (intro)"), output[0])
        self.assertEqual("", results[0]["heading"])

    def test_json_has_the_documented_fields(self):
        # Given
        self.entry("shape")

        # When
        result = self.run_command("search", "--mode", "semantic", "--json", "--", "filler")
        document = json.loads(result.stdout)

        # Then
        self.assertEqual(["query", "mode", "results"], list(document))
        self.assertEqual(
            ["rank", "slug", "name", "description", "type", "status", "visibility", "archived", "path",
             "line", "heading", "passage", "score"], list(document["results"][0]))

    def test_no_results_is_a_note_and_success(self):
        # Given
        # an empty corpus

        # When
        result = self.run_command("search", "--mode", "hybrid", "--json", "--", "anything")

        # Then
        self.assertEqual([], json.loads(result.stdout)["results"])
        self.assertIn("no entry passes", result.stderr)


class IndexTest(KbTestCase):
    def test_only_the_edited_document_is_embedded_again(self):
        # Given
        self.entry("one")
        self.entry("two")
        first = self.run_command("search", "--mode", "hybrid", "--", "filler")
        unchanged = self.run_command("search", "--mode", "hybrid", "--", "filler")
        self.entry("two", body="## Notes\nnarwhal\n")

        # When
        edited = self.run_command("search", "--mode", "hybrid", "--", "narwhal")

        # Then
        self.assertIn("embedded 2 documents", first.stderr)
        self.assertIn("embedded 0 documents", unchanged.stderr)
        self.assertIn("embedded 1 documents, 1 passages", edited.stderr)
        self.assertIn("narwhal", edited.stdout)

    def test_new_layout_entries_are_indexed(self):
        # Given
        for folder in ("private/projects/demo", "entries/archive/rules", "private/sources"):
            os.makedirs(os.path.join(self.root, folder))
        self.entry("nested", store="private/projects/demo")
        self.entry("shelved", store="entries/archive/rules")
        self.entry("x", store="private/sources")
        self.entry("AGENTS", store="private")

        # When
        default = self.slugs("filler")
        archived = self.search("filler", "--include-archive")

        # Then
        self.assertEqual(["nested"], default)
        self.assertEqual({"nested": False, "shelved": True},
                         {item["slug"]: item["archived"] for item in archived})

    def test_move_between_folders_updates_path_without_reembedding(self):
        # Given
        old = self.entry("a", store="private")
        self.run_command("search", "--mode", "hybrid", "--", "filler")
        os.makedirs(os.path.join(self.private, "projects", "demo"))
        new = os.path.join(self.private, "projects", "demo", "a.md")
        os.rename(old, new)

        # When
        moved = self.run_command("search", "--mode", "hybrid", "--json", "--", "filler")

        # Then
        self.assertIn("embedded 0 documents", moved.stderr)
        self.assertEqual([new], [item["path"] for item in json.loads(moved.stdout)["results"]])

    def test_deleted_document_leaves_no_passages_or_vectors(self):
        # Given
        self.entry("keep")
        gone = self.entry("gone", body="## A\n" + "alpha " * 25 + "\n## B\n" + "beta " * 25 + "\n")
        self.search("alpha")
        self.assertEqual((3, 3), self.row_counts())
        os.remove(gone)

        # When
        found = self.slugs("alpha")

        # Then
        self.assertEqual(["keep"], found)
        self.assertEqual((1, 1), self.row_counts())
        self.assertEqual([("public/0/keep",)], self.query_database("SELECT ekey FROM docs"))

    def test_mismatched_model_or_schema_exits_4_until_rebuilt(self):
        # Given
        self.entry("one")
        self.search("filler")

        for key in ("model", "dim", "schema", "corpus"):
            self.query_database("UPDATE meta SET value = 'other' WHERE key = '{}'".format(key))

            # When
            failed = self.run_command("search", "--mode", "hybrid", "--", "filler", code=4)
            self.run_command("rebuild")

            # Then
            self.assertIn("--rebuild-semantic", failed.stderr)
            self.assertEqual(["one"], self.slugs("filler"))

    def test_corrupt_index_exits_4_until_rebuilt(self):
        # Given
        self.entry("one")
        self.search("filler")
        with open(self.database(), "wb") as handle:
            handle.write(b"not a database" * 200)

        # When
        failed = self.run_command("search", "--mode", "hybrid", "--", "filler", code=4)
        rebuilt = self.run_command("rebuild")

        # Then
        self.assertIn("--rebuild-semantic", failed.stderr)
        self.assertIn("1 entries, 1 passages, 0 parse errors", rebuilt.stdout)

    def test_each_corpus_has_its_own_index_and_a_symlinked_one_shares_it(self):
        # Given
        self.entry("one")
        other = os.path.join(self.tmp, "other")
        os.makedirs(os.path.join(other, "entries"))
        linked = os.path.join(self.tmp, "linked")
        os.symlink(self.root, linked)
        self.search("filler")
        self.search("filler", root=linked, private=os.path.join(linked, "private"))
        shared = self.database()

        # When
        found = self.slugs("filler", root=other, private=os.path.join(other, "private"))

        # Then
        self.assertEqual([], found)
        databases = glob.glob(os.path.join(self.cache, "index", "*.db"))
        self.assertEqual(2, len(databases))
        self.assertIn(shared, databases)
        self.assertFalse(os.path.exists(os.path.join(self.root, "index.db")))

    def test_concurrent_clients_embed_an_edit_once_and_stay_consistent(self):
        # Given
        for number in range(30):
            self.entry("entry-{:02d}".format(number), body="## A\n" + "word " * 300 + "\n")
        command = self.command("search", "--mode", "hybrid", "--json", "--", "narwhal")

        for expected in (30, 1):
            # When
            processes = [subprocess.Popen(command, env=self.env, cwd=self.tmp, stdout=subprocess.PIPE,
                                          stderr=subprocess.PIPE, text=True) for _ in range(8)]
            outputs = [process.communicate(timeout=120) for process in processes]

            # Then
            self.assertEqual([0] * 8, [process.returncode for process in processes], outputs)
            embedded = sorted(int(errors.split("embedded ")[1].split()[0]) for _, errors in outputs)
            self.assertEqual([0] * 7 + [expected], embedded)
            self.assertEqual((90, 90) if expected == 30 else (88, 88), self.row_counts())
            if expected == 30:
                self.entry("entry-00", body="## A\nnarwhal\n")

    def test_searches_survive_concurrent_rebuilds(self):
        # Given
        for number in range(20):
            self.entry("entry-{:02d}".format(number))
        self.search("filler")
        commands = [self.command("search", "--mode", "hybrid", "--", "filler"), self.command("rebuild")] * 4

        # When
        processes = [subprocess.Popen(command, env=self.env, cwd=self.tmp, stdout=subprocess.PIPE,
                                      stderr=subprocess.PIPE, text=True) for command in commands]
        outputs = [process.communicate(timeout=120) for process in processes]

        # Then
        self.assertEqual([0] * 8, [process.returncode for process in processes], outputs)
        self.assertEqual((20, 20), self.row_counts())

    def test_cache_is_private(self):
        # Given
        self.entry("one")
        os.makedirs(os.path.join(self.cache, "index"), mode=0o755)
        os.chmod(self.cache, 0o755)

        # When
        self.search("filler")

        # Then
        for directory in (self.cache, os.path.join(self.cache, "index")):
            self.assertEqual(0o700, stat.S_IMODE(os.stat(directory).st_mode), directory)
        files = glob.glob(os.path.join(self.cache, "index", "*"))
        self.assertEqual(2, len(files))
        for path in files:
            self.assertEqual(0o600, stat.S_IMODE(os.stat(path).st_mode), path)

    def test_status_reports_path_model_and_counts(self):
        # Given
        self.entry("one")
        before = self.run_command("status").stdout
        self.search("filler")

        # When
        after = self.run_command("status").stdout

        # Then
        self.assertIn("not built", before)
        self.assertIn(self.database(), after)
        self.assertIn("model: fake-hash-384", after)
        self.assertIn("entries: 1\npassages: 1", after)


class NotInstalledTest(KbTestCase):
    def test_python_without_the_dependencies_exits_3(self):
        # Given
        # the interpreter the venv was made from has none of its packages
        python = sys._base_executable
        self.assertNotEqual(sys.prefix, sys.base_prefix)
        self.entry("one")

        # When
        result = self.run_command("search", "--mode", "hybrid", "--", "filler", python=python, code=3)

        # Then
        self.assertIn("setup-semantic.sh", result.stderr)
        self.assertEqual("", result.stdout)

    def test_missing_model_exits_3_without_downloading(self):
        # Given
        self.entry("one")
        env = dict(self.env)
        del env["KB_SEMANTIC_EMBEDDER"]
        # A download attempt would fail here rather than reach the network.
        env.update(HTTPS_PROXY="http://127.0.0.1:9", HTTP_PROXY="http://127.0.0.1:9")

        for name, extra in (("search", ["--mode", "hybrid", "--", "filler"]), ("rebuild", [])):
            # When
            result = self.run_command(name, *extra, env=env, code=3)

            # Then
            self.assertIn("setup-semantic.sh", result.stderr)
            self.assertEqual("", result.stdout)
        self.assertEqual([], [files for _, _, files in os.walk(os.path.join(self.cache, "models")) if files])
        self.assertEqual([], glob.glob(os.path.join(self.cache, "index", "*.db")))


if __name__ == "__main__":
    unittest.main()
