#!/usr/bin/env python3
import json
import os
import stat
import subprocess
import sys
import tempfile
import tomllib
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SCRIPT = ROOT / "common/.local/bin/disable-agent-memory"


class DisableAgentMemoryTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.home = Path(self.tmp.name)
        self.env = {k: v for k, v in os.environ.items()
                    if k not in ("CODEX_HOME", "CLAUDE_CONFIG_DIR", "T3CODE_HOME")}
        self.env["HOME"] = str(self.home)

    def run_script(self, *args, expected=0):
        p = subprocess.run([sys.executable, str(SCRIPT), *args], env=self.env,
                           capture_output=True, text=True)
        self.assertEqual(p.returncode, expected, p.stdout + p.stderr)
        return p

    def write(self, name, content):
        p = self.home / name
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content)
        return p

    def assert_codex(self, p):
        d = tomllib.loads(p.read_text())
        self.assertIs(d["features"]["memories"], False)
        self.assertIs(d["memories"]["generate_memories"], False)
        self.assertIs(d["memories"]["use_memories"], False)
        return d

    def test_fresh_home_and_idempotence(self):
        self.run_script("--dry-run")
        self.assertEqual(list(self.home.iterdir()), [])
        self.run_script("--check", expected=1)
        self.run_script()
        self.assert_codex(self.home / ".codex/config.toml")
        self.assertEqual(json.loads((self.home / ".claude/settings.json").read_text()),
                         {"autoMemoryEnabled": False})
        self.run_script("--check")
        self.run_script()
        self.assertFalse((self.home / "dotfiles-local-backups").exists())
        self.assertFalse((self.home / ".claude_hydra").exists())

    def test_existing_profiles_are_preserved(self):
        original = 'model = "example"\n\n[features]\nmemories = true # memory\napps = true\n\n[history]\npersistence = "save-all"\n'
        codex = self.write(".codex/config.toml", original)
        codex.chmod(0o600)
        claude = self.write(".claude/settings.json", '{\n  "hooks": {},\n  "autoMemoryEnabled": true\n}\n')
        hydra = self.write(".claude_hydra/settings.json", '{"env": {"EXAMPLE": "1"}}')
        custom = self.home / "custom-codex"
        self.write(".t3/userdata/settings.json", json.dumps({"providerInstances": {
            "codex_custom": {"driver": "codex", "config": {"homePath": str(custom)}}
        }}))
        instructions = self.write(".codex/AGENTS.md", "Keep these instructions.\n")
        claude_instructions = self.write(".claude/CLAUDE.md", "Keep these too.\n")

        self.run_script()
        d = self.assert_codex(codex)
        self.assertEqual(d["model"], "example")
        self.assertTrue(d["features"]["apps"])
        self.assertEqual(d["history"]["persistence"], "save-all")
        self.assertIn("# memory", codex.read_text())
        self.assertEqual(stat.S_IMODE(codex.stat().st_mode), 0o600)
        self.assertEqual(json.loads(claude.read_text()), {"hooks": {}, "autoMemoryEnabled": False})
        self.assertEqual(json.loads(hydra.read_text()), {"env": {"EXAMPLE": "1"}, "autoMemoryEnabled": False})
        self.assert_codex(custom / "config.toml")
        backups = list((self.home / "dotfiles-local-backups/agent-memory").glob("*/*"))
        self.assertEqual(len(backups), 3)
        self.assertIn(original, [p.read_text() for p in backups])
        for p in backups:
            self.assertEqual(stat.S_IMODE(p.stat().st_mode), 0o600)
        self.assertEqual(instructions.read_text(), "Keep these instructions.\n")
        self.assertEqual(claude_instructions.read_text(), "Keep these too.\n")

    def test_symlink_and_invalid_file(self):
        target = self.write("linked.json", '{"theme": "dark"}\n')
        link = self.home / ".claude/settings.json"
        link.parent.mkdir()
        link.symlink_to(target)
        bad = self.write(".codex/config.toml", "this is not valid toml [\n")
        self.run_script(expected=1)
        self.assertEqual(bad.read_text(), "this is not valid toml [\n")
        self.assertTrue(link.is_symlink())
        self.assertEqual(json.loads(target.read_text()), {"theme": "dark", "autoMemoryEnabled": False})

    def test_update_hook(self):
        lib = (ROOT / "common/.local/share/dotfiles/update.bash").read_text()
        start = lib.index("_dotfiles_disable_agent_memory() {")
        end = lib.index("# Steps after a fast-forward:", start)
        fn = lib[start:end]
        script = '_dotfiles_dir() { printf "%s\\n" "$TEST_ROOT"; }\n' + fn + "\n_dotfiles_disable_agent_memory\n"
        p = subprocess.run(["bash", "-eu", "-c", script], env=dict(self.env, TEST_ROOT=str(ROOT)),
                           capture_output=True, text=True)
        self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        self.run_script("--check")


if __name__ == "__main__":
    unittest.main()
