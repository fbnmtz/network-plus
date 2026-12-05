"""Restart continuity: warm-up carries each path's previous reading for
the same destination, the config status is reported honestly, the
first cycle publishes per path with progress, and segment reasons
use whole milliseconds.
"""

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import pathwatchd as pw


class _Env:
    """An isolated config dir + state dir for a real Daemon."""

    def __enter__(self):
        self.cfg_dir = tempfile.mkdtemp()
        self.out_dir = tempfile.mkdtemp()
        self._old = os.environ.get("PATHWATCH_CONFIG_DIR")
        os.environ["PATHWATCH_CONFIG_DIR"] = self.cfg_dir
        return self

    def __exit__(self, *exc):
        if self._old is None:
            os.environ.pop("PATHWATCH_CONFIG_DIR", None)
        else:
            os.environ["PATHWATCH_CONFIG_DIR"] = self._old

    def write_config(self, targets, raw=None):
        with open(os.path.join(self.cfg_dir, "config.json"), "w") as fh:
            fh.write(raw if raw is not None else json.dumps({"targets": targets}))

    def write_state(self, snap):
        with open(os.path.join(self.out_dir, "state.json"), "w") as fh:
            json.dump(snap, fh)

    def read_state(self):
        with open(os.path.join(self.out_dir, "state.json")) as fh:
            return json.load(fh)


TARGETS = [
    {"id": "a", "name": "A", "host": "a.test"},
    {"id": "b", "name": "B", "host": "b.test", "protocol": "tcp", "port": 443},
]

PREV = {
    "cycle": 42,
    "updated_at": "2026-10-16T17:00:00+00:00",
    "targets": [
        {"id": "a", "host": "a.test", "protocol": "icmp", "port": None,
         "state": "crit", "endpoint": {"rtt_avg_ms": 12.0},
         "worst_hop": {"ttl": 3, "reason": "segment 120 ms"}},
        # Same id, different port: not the same destination.
        {"id": "b", "host": "b.test", "protocol": "tcp", "port": 8443,
         "state": "ok", "endpoint": {"tcp": {"connect_ms": 9.0}}},
    ],
}


class TestWarmupPrevious(unittest.TestCase):
    def test_previous_only_for_same_destination(self):
        with _Env() as env:
            env.write_config(TARGETS)
            env.write_state(PREV)
            d = pw.Daemon(env.out_dir)
            d.publish_warmup()
            snap = env.read_state()
        by_id = {t["id"]: t for t in snap["targets"]}
        self.assertEqual(snap["cycle"], 0)
        self.assertEqual(by_id["a"]["state"], "unknown")
        prev = by_id["a"]["previous"]
        self.assertEqual(prev["state"], "crit")
        self.assertEqual(prev["at"], PREV["updated_at"])
        self.assertEqual(prev["endpoint"]["rtt_avg_ms"], 12.0)
        self.assertIsNone(by_id["b"]["previous"])
        self.assertEqual(snap["progress"], {"done": 0, "total": 2})
        self.assertTrue(all(t["pending"] for t in snap["targets"]))

    def test_restart_during_warmup_passes_previous_on(self):
        older = {"at": "2026-10-16T16:00:00+00:00", "state": "warn",
                 "endpoint": {"rtt_avg_ms": 8.0}, "worst_hop": None}
        warm = {"cycle": 0, "updated_at": "2026-10-16T17:05:00+00:00",
                "targets": [
                    {"id": "a", "host": "a.test", "protocol": "icmp",
                     "port": None, "state": "unknown", "hops": [],
                     "previous": older},
                    {"id": "b", "host": "b.test", "protocol": "tcp",
                     "port": 443, "state": "unknown", "hops": [],
                     "previous": None}]}
        with _Env() as env:
            env.write_config(TARGETS)
            env.write_state(warm)
            d = pw.Daemon(env.out_dir)
            d.publish_warmup()
            snap = env.read_state()
        by_id = {t["id"]: t for t in snap["targets"]}
        self.assertEqual(by_id["a"]["previous"], older)
        self.assertIsNone(by_id["b"]["previous"])

    def test_path_finished_in_partial_first_cycle_counts(self):
        with _Env() as env:
            env.write_config(TARGETS)
            env.write_state(dict(PREV, cycle=0))
            d = pw.Daemon(env.out_dir)
            d.publish_warmup()
            snap = env.read_state()
        a = [t for t in snap["targets"] if t["id"] == "a"][0]
        self.assertEqual(a["previous"]["state"], "crit")


class TestConfigStatus(unittest.TestCase):
    def test_warmup_reports_broken_config(self):
        with _Env() as env:
            env.write_config(None, raw="{not json")
            d = pw.Daemon(env.out_dir)
            d.publish_warmup()
            snap = env.read_state()
        self.assertFalse(snap["daemon"]["config_ok"])
        self.assertEqual(snap["daemon"]["config_error"],
                         "config.json invalid; using defaults")

    def test_error_names_kept_config(self):
        with _Env() as env:
            env.write_config(TARGETS)
            d = pw.Daemon(env.out_dir)
            d.load_cfg()
            env.write_config(None, raw="{not json")
            d.publish_warmup()
            snap = env.read_state()
        self.assertEqual(snap["daemon"]["config_error"],
                         "config.json invalid; keeping last valid config")


class TestFirstCycleProgress(unittest.TestCase):
    def test_partial_publish_keeps_unfinished_warmup_entries(self):
        with _Env() as env:
            env.write_config(TARGETS)
            d = pw.Daemon(env.out_dir)
            d.publish_warmup()
            done_a = ({"id": "a", "state": "ok"}, [])
            d._publish_progress(
                [{"id": "a"}, {"id": "b"}], {"a": done_a})
            snap = env.read_state()
        self.assertEqual(snap["cycle"], 0)
        self.assertEqual(snap["progress"], {"done": 1, "total": 2})
        self.assertEqual([t["state"] for t in snap["targets"]],
                         ["ok", "unknown"])


class TestCarryThroughConfirmation(unittest.TestCase):
    def test_confirmed_reading_survives_confirming_cycles(self):
        with _Env() as env:
            env.write_config(TARGETS)
            env.write_state(PREV)
            d = pw.Daemon(env.out_dir)
            d.publish_warmup()
            confirming = d._with_previous({"id": "a", "state": "unknown"})
            self.assertEqual(confirming["previous"]["state"], "crit")
            # A restart now still finds the confirmed reading.
            env.write_state({"cycle": 1, "updated_at": "2026-10-16T17:10:00+00:00",
                             "targets": [dict(confirming, host="a.test",
                                              protocol="icmp", port=None,
                                              hops=[{"ttl": 1}])]})
            d2 = pw.Daemon(env.out_dir)
            d2.publish_warmup()
            a = [t for t in env.read_state()["targets"] if t["id"] == "a"][0]
            self.assertEqual(a["previous"]["state"], "crit")
            # A confirmed state retires the carried reading.
            done = d._with_previous({"id": "a", "state": "ok"})
            self.assertNotIn("previous", done)
            again = d._with_previous({"id": "a", "state": "unknown"})
            self.assertNotIn("previous", again)


if __name__ == "__main__":
    unittest.main()
