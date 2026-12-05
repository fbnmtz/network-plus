"""apply_config pairs each target with its own raw entry when keeping
unknown fields, and retained routes publish their address sets.
"""

import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

import pathwatchd as pw

from test_config_contract import make_cfg, make_endpoint, make_tcfg


class TestApplyConfigCorrespondence(unittest.TestCase):
    """Restores pair each entry with its OWN raw source."""

    def _apply(self, file_cfg, patch):
        tmp = Path(tempfile.mkdtemp())
        cfg_file = tmp / "config.json"
        cfg_file.write_text(json.dumps(file_cfg))
        orig = pw.config_path
        pw.config_path = lambda: str(cfg_file)
        try:
            rc = pw.apply_config(json.dumps(patch))
        finally:
            pw.config_path = orig
        self.assertEqual(rc, 0)
        return json.loads(cfg_file.read_text())

    def test_duplicate_ids_do_not_transfer_settings(self):
        out = self._apply(
            {"targets": [
                {"id": "dup", "name": "First", "host": "203.0.113.1"},
                {"id": "dup", "name": "Second", "host": "203.0.113.2",
                 "protocol": "tcp", "port": 443,
                 "thresholds": {"warn_ms": 500, "crit_ms": 1000}},
            ]},
            {"cycle_seconds": 65},
        )
        first, second = out["targets"]
        self.assertEqual(first["id"], "dup")
        self.assertNotIn("protocol", first)
        self.assertNotIn("port", first)
        self.assertNotIn("thresholds", first)
        self.assertEqual(second["id"], "dup-2")
        self.assertEqual(second["protocol"], "tcp")
        self.assertEqual(second["port"], 443)
        self.assertEqual(second["thresholds"],
                         {"warn_ms": 500.0, "crit_ms": 1000.0})

    def test_unknown_keys_follow_their_own_entry(self):
        out = self._apply(
            {"targets": [
                {"id": "dup", "name": "First", "host": "203.0.113.1",
                 "note_a": "first"},
                {"id": "dup", "name": "Second", "host": "203.0.113.2",
                 "note_b": "second"},
            ]},
            {"cycle_seconds": 65},
        )
        first, second = out["targets"]
        self.assertEqual(first.get("note_a"), "first")
        self.assertNotIn("note_b", first)
        self.assertEqual(second.get("note_b"), "second")
        self.assertNotIn("note_a", second)

    def test_invalid_known_values_are_not_resurrected(self):
        out = self._apply(
            {"targets": [
                {"name": "Bad", "host": "203.0.113.9",
                 "protocol": "tcp", "port": 99999, "x_custom": 7},
            ]},
            {"cycle_seconds": 65},
        )
        (entry,) = out["targets"]
        self.assertNotIn("protocol", entry)
        self.assertNotIn("port", entry)
        self.assertEqual(entry.get("x_custom"), 7)


class TestRetainedRouteHosts(unittest.TestCase):
    """Cached ECMP membership publishes as topology."""

    def _snap(self, route):
        tracker = pw.TargetTracker(120)
        tracker.route = route
        tracker.route_stale = True
        tracker.t1_fresh = False
        return pw.build_target_snapshot(
            make_tcfg(host="9.9.9.9"), tracker, make_endpoint(),
            make_cfg(), False,
        )

    def test_retained_tier1_route_keeps_hosts(self):
        snap = self._snap([
            {"ttl": 1, "host": "192.168.10.1", "rtt_ms": 1.0},
            {"ttl": 2, "host": "1.1.1.1",
             "hosts": ["1.1.1.1", "9.9.9.9"], "rtt_ms": 6.0},
        ])
        self.assertEqual(snap["hops"][1]["hosts"],
                         ["1.1.1.1", "9.9.9.9"])

    def test_tier0_route_gains_no_hosts(self):
        snap = self._snap([
            {"ttl": 1, "host": "192.168.10.1", "rtt_ms": 1.0},
            {"ttl": 2, "host": "9.9.9.9", "rtt_ms": 6.0},
        ])
        self.assertNotIn("hosts", snap["hops"][0])
        self.assertNotIn("hosts", snap["hops"][1])


if __name__ == "__main__":
    unittest.main()
