"""Hosts can't read as options, the config patch can come over stdin,
and the daemon stops once its parent is gone or the plugin was
removed.
"""

import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import pathwatchd as pw


class TestHostValidation(unittest.TestCase):
    def test_option_like_and_spaced_hosts_are_dropped(self):
        cfg = pw.normalize_config({"targets": [
            {"name": "ok", "host": " example.test "},
            {"name": "opt", "host": "-c1"},
            {"name": "space", "host": "a b.test"},
            {"name": "tab", "host": "a\tb"},
        ]})
        self.assertEqual([t["host"] for t in cfg["targets"]], ["example.test"])


class TestApplyConfigStdin(unittest.TestCase):
    def test_dash_reads_one_line_from_stdin(self):
        d = tempfile.mkdtemp()
        old_env = os.environ.get("PATHWATCH_CONFIG_DIR")
        old_stdin = sys.stdin
        os.environ["PATHWATCH_CONFIG_DIR"] = d
        sys.stdin = io.StringIO(json.dumps({"cycle_seconds": 90}) + "\n")
        try:
            rc = pw.main(["--apply-config", "-"])
        finally:
            sys.stdin = old_stdin
            if old_env is None:
                os.environ.pop("PATHWATCH_CONFIG_DIR", None)
            else:
                os.environ["PATHWATCH_CONFIG_DIR"] = old_env
        self.assertEqual(rc, 0)
        with open(os.path.join(d, "config.json")) as fh:
            self.assertEqual(json.load(fh)["cycle_seconds"], 90)


class TestShouldExit(unittest.TestCase):
    def test_parent_and_script_checks(self):
        self.assertFalse(pw.should_exit(os.getppid(), __file__))
        self.assertTrue(pw.should_exit(os.getppid() + 100000, __file__))
        self.assertTrue(pw.should_exit(os.getppid(), "/nonexistent/pathwatchd.py"))

    def test_sleep_stops_early(self):
        calls = {"n": 0}
        t = {"now": 0.0}
        def clock():
            return t["now"]
        def sleep(s):
            t["now"] += s
        def stop():
            calls["n"] += 1
            return calls["n"] >= 3
        woke = pw.sleep_until_due_or_config_change(
            "/nonexistent/config.json", 60, clock=clock, sleep=sleep, stop=stop)
        self.assertFalse(woke)
        self.assertLess(t["now"], 5)


if __name__ == "__main__":
    unittest.main()
