import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT = Path(__file__).resolve().parent.parent / "collectors" / "agent-usage-agy"


class SqliteFallbackTests(unittest.TestCase):
  def run_script(self, extra_env):
    with tempfile.TemporaryDirectory() as d:
      # A fake sqlite3 that fails to import, like Homebrew python with a missing dylib.
      Path(d, "sqlite3.py").write_text("raise ImportError('simulated missing libsqlite3')\n")
      env = dict(os.environ, PYTHONPATH=d, **extra_env)
      return subprocess.run([sys.executable, str(SCRIPT), "--print"], env=env,
                            capture_output=True, text=True, timeout=60)

  def test_clear_error_when_already_retried(self):
    r = self.run_script({"AGENT_USAGE_SQLITE_RETRY": "1"})
    self.assertNotEqual(r.returncode, 0)
    self.assertEqual(len(r.stderr.strip().splitlines()), 1, r.stderr)
    self.assertIn("sqlite3", r.stderr)
    self.assertNotIn("Traceback", r.stderr)

  def test_retry_marker_set_before_exec(self):
    # No marker: it tries /usr/bin/python3 (when present) with the marker set, so it cannot loop.
    r = self.run_script({})
    if os.path.exists("/usr/bin/python3") and os.path.realpath(sys.executable) != os.path.realpath("/usr/bin/python3"):
      # The fake module still shadows sqlite3 in the retried process, so it must end with the one-line error.
      self.assertNotEqual(r.returncode, 0)
      self.assertEqual(len(r.stderr.strip().splitlines()), 1, r.stderr)
    else:
      self.assertNotEqual(r.returncode, 0)


if __name__ == "__main__":
  unittest.main()
