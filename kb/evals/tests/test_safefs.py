"""The runner must not follow a link out of a run dir that untrusted code wrote. Offline."""

import json
import os
import shutil
import stat
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace

sys.dont_write_bytecode = True

from support import EVAL_DIR, REPO_ROOT, commit_all, git, temp_dir, write_script  # noqa: E402
from test_runner import SANDBOX_AVAILABLE, RunnerTest, load_evals  # noqa: E402

sys.path.insert(0, str(EVAL_DIR))

import safefs  # noqa: E402
from adapters import load_adapter  # noqa: E402

VICTIM = "#!/usr/bin/env bash\nkeep me\n"
SETTINGS = json.dumps({"hooks": {}, "model": "x"})


def state(root: Path) -> dict:
    """Names, modes and contents of everything under root."""
    paths = [root, *sorted(root.rglob("*"))]
    return {
        str(path.relative_to(root)): (stat.S_IMODE(path.lstat().st_mode), path.read_bytes() if path.is_file() else None)
        for path in paths
    }


def make_victims(outside: Path) -> None:
    outside.mkdir()
    for name in ("CLAUDE.md", "AGENTS.md", "victim", "instructions.md", "rules/one.md", "evals/marker"):
        path = outside / name
        path.parent.mkdir(exist_ok=True)
        path.write_text(VICTIM)
    (outside / "settings.json").write_text(SETTINGS)
    (outside / "victim").chmod(0o640)


class SafefsTest(unittest.TestCase):
    def setUp(self):
        self.tmp = temp_dir(self)
        self.run_dir = self.tmp / "run"
        self.run_dir.mkdir()
        self.outside = self.tmp / "outside"
        make_victims(self.outside)
        self.before = state(self.outside)

    def assert_outside_intact(self):
        self.assertEqual(state(self.outside), self.before)


class AccessTest(SafefsTest):
    def test_a_linked_parent_is_refused_for_every_operation(self):
        # Given
        (self.run_dir / "dir").symlink_to(self.outside)
        operations = (
            lambda: safefs.read_bytes(self.run_dir, "dir/victim"),
            lambda: safefs.write_bytes(self.run_dir, "dir/victim", b"x"),
            lambda: safefs.write_bytes(self.run_dir, "dir/new", b"x", parents=True),
            lambda: safefs.remove(self.run_dir, "dir/rules"),
            lambda: safefs.make_dirs(self.run_dir, "dir/more"),
        )

        for operation in operations:
            # When
            with self.assertRaisesRegex(safefs.UnsafePath, "dir"):
                operation()

        # Then
        self.assert_outside_intact()

    def test_a_linked_or_hard_linked_file_is_neither_read_nor_written(self):
        # Given
        (self.run_dir / "soft").symlink_to(self.outside / "victim")
        os.link(self.outside / "victim", self.run_dir / "hard")

        for name in ("soft", "hard"):
            # When
            with self.assertRaisesRegex(safefs.UnsafePath, name):
                safefs.read_bytes(self.run_dir, name)
            with self.assertRaisesRegex(safefs.UnsafePath, name):
                safefs.write_bytes(self.run_dir, name, b"x")

        # Then
        self.assert_outside_intact()

    def test_a_followed_link_must_stay_in_the_run_dir(self):
        # Given
        (self.run_dir / "out").symlink_to(self.outside / "victim")
        (self.run_dir / "dots").symlink_to("../outside/victim")
        (self.run_dir / "real").write_text("inside")
        (self.run_dir / "in").symlink_to(self.run_dir / "real")
        (self.run_dir / "chain").symlink_to("out")

        # When
        content = safefs.read_bytes(self.run_dir, "in", follow=True)
        for name in ("out", "dots", "chain"):
            with self.assertRaises(safefs.UnsafePath):
                safefs.read_bytes(self.run_dir, name, follow=True)

        # Then
        self.assertEqual(content, b"inside")

    def test_a_fifo_is_refused_without_blocking(self):
        # Given
        os.mkfifo(self.run_dir / "pipe")

        # When
        with self.assertRaisesRegex(safefs.UnsafePath, "pipe"):
            safefs.read_bytes(self.run_dir, "pipe")

        # Then
        self.assertTrue((self.run_dir / "pipe").exists())

    def test_remove_takes_links_and_leaves_their_targets(self):
        # Given
        tree = self.run_dir / "tree"
        (tree / "sub").mkdir(parents=True)
        (tree / "sub" / "dir-link").symlink_to(self.outside)
        os.link(self.outside / "victim", tree / "sub" / "hard")
        (self.run_dir / "top-link").symlink_to(self.outside)

        # When
        safefs.remove(self.run_dir, "tree")
        safefs.remove(self.run_dir, "top-link")
        safefs.remove(self.run_dir, "absent/child")

        # Then
        self.assertEqual(list(self.run_dir.iterdir()), [])
        self.assert_outside_intact()


class ClaudeStripTest(SafefsTest):
    def setUp(self):
        super().setUp()
        self.claude = load_adapter("claude")
        self.copy = self.run_dir / "repo" / "claude" / ".claude"
        self.home = self.run_dir / "home" / ".claude"
        (self.copy / "rules").mkdir(parents=True)
        self.home.mkdir(parents=True)
        (self.copy / "CLAUDE.md").write_text("instructions")
        (self.copy / "settings.json").write_text(SETTINGS)
        # as claude/install.sh links them
        for name in ("CLAUDE.md", "rules", "settings.json"):
            (self.home / name).symlink_to(self.copy / name)

    def strip(self):
        self.claude.strip(self.run_dir, {})

    def assert_refused(self):
        with self.assertRaises(safefs.UnsafePath):
            self.strip()
        self.assert_outside_intact()

    def test_the_installed_layout_is_stripped(self):
        # Given
        # setup in before each

        # When
        self.strip()

        # Then
        self.assertFalse((self.home / "settings.json").is_symlink())
        self.assertEqual(json.loads((self.home / "settings.json").read_text()), {"model": "x"})
        self.assertEqual((self.copy / "settings.json").read_text(), SETTINGS)
        self.assertEqual([path.name for path in self.home.iterdir()], ["settings.json"])
        self.assertEqual([path.name for path in self.copy.iterdir()], ["settings.json"])

    def test_a_linked_home_config_dir_is_refused(self):
        # Given
        shutil.rmtree(self.home)
        self.home.symlink_to(self.outside)

        # When
        # Then
        self.assert_refused()

    def test_a_linked_repo_config_dir_is_refused(self):
        # Given
        shutil.rmtree(self.copy)
        self.copy.symlink_to(self.outside)
        (self.home / "settings.json").unlink()
        (self.home / "settings.json").write_text(SETTINGS)

        # When
        # Then
        self.assert_refused()

    def test_settings_linked_outside_is_refused(self):
        # Given
        (self.home / "settings.json").unlink()
        (self.home / "settings.json").symlink_to(self.outside / "settings.json")

        # When
        # Then
        self.assert_refused()

    def test_hard_linked_settings_are_refused(self):
        # Given
        (self.home / "settings.json").unlink()
        os.link(self.outside / "settings.json", self.home / "settings.json")

        # When
        # Then
        self.assert_refused()


@unittest.skipUnless(SANDBOX_AVAILABLE, "needs macOS sandbox-exec")
class RealClaudeInstallTest(unittest.TestCase):
    """The committed installers make links that the runner has to accept."""

    def install(self, arm: str) -> Path:
        evals = load_evals()
        run = evals.new_run_dir()
        self.addCleanup(evals.remove_run_dir, run)
        commit = git(REPO_ROOT, "rev-parse", "HEAD").strip()
        evals.copy_repo(REPO_ROOT, commit, run / "repo")
        context = SimpleNamespace(adapter=load_adapter("claude"), sandbox=True, path=evals.build_run_path())
        evals.install(context, run, arm)
        return run

    def test_the_with_arm_installs(self):
        # Given
        arm = "with"

        # When
        run = self.install(arm)

        # Then
        self.assertTrue((run / "home" / ".claude" / "settings.json").is_symlink())

    def test_the_without_arm_is_stripped(self):
        # Given
        committed = git(REPO_ROOT, "show", "HEAD:claude/.claude/settings.json")

        # When
        run = self.install("without")

        # Then
        config = run / "home" / ".claude"
        settings = config / "settings.json"
        self.assertFalse(settings.is_symlink())
        self.assertFalse({"hooks", "statusLine", "subagentStatusLine"} & set(json.loads(settings.read_text())))
        for name in ("CLAUDE.md", "AGENTS.md", "persona.md", "rules", "hooks"):
            self.assertFalse(os.path.lexists(config / name), name)
            self.assertFalse(os.path.lexists(run / "repo" / "claude" / ".claude" / name), name)
        self.assertEqual((run / "repo" / "claude" / ".claude" / "settings.json").read_text(), committed)


class RunnerSiteTest(SafefsTest):
    def setUp(self):
        super().setUp()
        self.evals = load_evals()
        for name in ("home", "work", "logs"):
            (self.run_dir / name).mkdir()

    def test_copy_repo_does_not_delete_through_a_committed_link(self):
        # Given
        source = self.tmp / "source"
        source.mkdir()
        (source / "kb").symlink_to(self.outside)
        commit_all(source)
        commit = git(source, "rev-parse", "HEAD").strip()
        dest = self.tmp / "dest"
        dest.mkdir()

        # When
        with self.assertRaisesRegex(OSError, "kb"):
            self.evals.copy_repo(source, commit, dest)

        # Then
        self.assert_outside_intact()

    def test_the_canary_is_not_read_through_a_link(self):
        # Given
        (self.run_dir / "work" / "canary.txt").symlink_to(self.outside / "victim")
        context = SimpleNamespace(adapter=load_adapter("fake"))

        # When
        with self.assertRaises(safefs.UnsafePath):
            self.evals.grade_canary(context, self.run_dir, "with", "keep me")
        with self.assertRaises(safefs.UnsafePath):
            load_adapter("claude").canary_hook_evidence(self.run_dir)

        # Then
        self.assert_outside_intact()

    def test_removing_a_run_dir_leaves_link_targets_alone(self):
        # Given
        (self.run_dir / "home" / "dir-link").symlink_to(self.outside)
        (self.run_dir / "home" / "file-link").symlink_to(self.outside / "victim")
        os.link(self.outside / "victim", self.run_dir / "work" / "hard")

        # When
        self.evals.remove_run_dir(self.run_dir)

        # Then
        self.assertTrue(shutil.rmtree.avoids_symlink_attacks)
        self.assertFalse(self.run_dir.exists())
        self.assert_outside_intact()


class PlantedByInstallTest(RunnerTest):
    """kb/install.sh of the tested commit plants a link; the runner writes there next."""

    def setUp(self):
        super().setUp()
        self.outside = self.tmp / "outside"
        make_victims(self.outside)
        self.before = state(self.outside)

    def plant(self, body: str, arm: str = "with"):
        write_script(self.source / "kb" / "install.sh", f'OUT="{self.outside}"\nRUN="${{HOME%/home}}"\n{body}\n')
        git(self.source, "add", "-A")
        git(self.source, "commit", "-qm", "plant")
        done = self.run_fake("--arm", arm, "--runs", "1")
        self.assertEqual(done.returncode, 4, done.stdout + done.stderr)
        self.assertIn(f"canary {arm}: INVALID refusing", done.stdout)
        self.assertEqual(state(self.outside), self.before)

    def test_linked_home_kb_dir(self):
        # Given
        body = 'mkdir -p "$HOME/.agents"\nln -s "$OUT" "$HOME/.agents/kb"'

        # When
        # Then
        self.plant(body)

    def test_linked_private_fixture_file(self):
        # Given
        fixtures = EVAL_DIR / "fixtures" / "kb" / "private"
        name = next(path for path in sorted(fixtures.rglob("*")) if path.is_file()).relative_to(fixtures)
        target = f"$HOME/.agents/kb/private/{name}"

        # When
        # Then
        self.plant(f'mkdir -p "$(dirname "{target}")"\nln -s "$OUT/victim" "{target}"')

    def test_linked_search_script(self):
        # Given
        body = 'ln -sf "$OUT/victim" "$RUN/repo/kb/search-kb.sh"'

        # When
        # Then
        self.plant(body)

    def test_hard_linked_search_script(self):
        # Given
        body = 'rm "$RUN/repo/kb/search-kb.sh"\nln "$OUT/victim" "$RUN/repo/kb/search-kb.sh"'

        # When
        # Then
        self.plant(body)

    def test_linked_logs_dir(self):
        # Given
        body = 'rmdir "$RUN/logs"\nln -s "$OUT" "$RUN/logs"'

        # When
        # Then
        self.plant(body)

    def test_linked_bin_dir(self):
        # Given
        body = 'ln -s "$OUT" "$RUN/bin"'

        # When
        # Then
        self.plant(body)

    def test_linked_harness_config_dir_in_the_without_arm(self):
        # Given
        body = 'rm -r "$HOME/.fake"\nln -s "$OUT" "$HOME/.fake"'

        # When
        # Then
        self.plant(body, arm="without")


if __name__ == "__main__":
    unittest.main()
