"""A config change starts the next cycle early instead of waiting out
the interval.
"""

import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import pathwatchd as pw


class _Clock:
    def __init__(self):
        self.t = 0.0
        self.hooks = {}

    def now(self):
        return self.t

    def sleep(self, s):
        self.t += s
        for at, fn in list(self.hooks.items()):
            if self.t >= at:
                fn()
                del self.hooks[at]


class TestConfigWake(unittest.TestCase):
    def setUp(self):
        fd, self.path = tempfile.mkstemp()
        os.close(fd)
        os.utime(self.path, ns=(1, 1))

    def tearDown(self):
        os.unlink(self.path)

    def test_sleeps_full_interval_without_change(self):
        c = _Clock()
        woke = pw.sleep_until_due_or_config_change(
            self.path, 60, clock=c.now, sleep=c.sleep)
        self.assertFalse(woke)
        self.assertAlmostEqual(c.t, 60)

    def test_config_write_wakes_early(self):
        c = _Clock()
        c.hooks[10] = lambda: os.utime(self.path, ns=(2, 2))
        woke = pw.sleep_until_due_or_config_change(
            self.path, 60, clock=c.now, sleep=c.sleep)
        self.assertTrue(woke)
        self.assertLess(c.t, 13)

    def test_missing_file_appearing_counts(self):
        os.unlink(self.path)
        c = _Clock()
        c.hooks[5] = lambda: open(self.path, "w").close()
        woke = pw.sleep_until_due_or_config_change(
            self.path, 60, clock=c.now, sleep=c.sleep)
        self.assertTrue(woke)

    def test_save_during_the_cycle_wakes_at_once(self):
        # The baseline is the revision the cycle read, captured before
        # it ran; a save while probing is newer.
        before = pw._mtime(self.path)
        os.utime(self.path, ns=(3, 3))      # saved mid-cycle
        c = _Clock()
        woke = pw.sleep_until_due_or_config_change(
            self.path, 50, clock=c.now, sleep=c.sleep, seen=before)
        self.assertTrue(woke)
        self.assertLessEqual(c.t, 1.0)


if __name__ == "__main__":
    unittest.main()
