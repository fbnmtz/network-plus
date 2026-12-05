"""Config contract (absent vs. empty target lists), never-discovered
routes reading unknown, symmetric forward-loss confirmation,
unresolved TCP not counting as evidence, resumed targets starting
clean, and the tracepath wall-clock deadline.
"""
import io
import json
import os
import sys
import tempfile
import time
import unittest
from unittest import mock

sys.path.insert(
    0, os.path.join(os.path.dirname(__file__), "..")
)

import pathwatchd as pw

import test_trippy


def make_cfg():
    return {
        "thresholds": dict(pw.DEFAULT_CONFIG["thresholds"]),
        "targets": [],
    }


def make_endpoint(rtt_avg_ms=15.0, loss_pct=0.0):
    return {
        "rtt_avg_ms": rtt_avg_ms,
        "rtt_min_ms": rtt_avg_ms,
        "rtt_max_ms": rtt_avg_ms,
        "jitter_ms": 0.0,
        "loss_pct": loss_pct,
        "reachable": True,
        "error": None,
    }


def make_tcfg(**over):
    tcfg = {
        "id": "t1",
        "name": "Test",
        "host": "203.0.113.1",
        "thresholds": None,
    }
    tcfg.update(over)
    return tcfg


class TestTargetsContract(unittest.TestCase):
    """The contract the panel's normalizeConfig mirrors:
    absent targets = daemon defaults; an explicit list is intent."""

    def test_absent_targets_means_defaults(self):
        cfg = pw.normalize_config({"cycle_seconds": 60})
        self.assertEqual(len(cfg["targets"]), 4)

    def test_explicit_empty_list_is_intent(self):
        cfg = pw.normalize_config({"targets": []})
        self.assertEqual(cfg["targets"], [])

    def test_non_list_targets_means_defaults(self):
        cfg = pw.normalize_config({"targets": "bogus"})
        self.assertEqual(len(cfg["targets"]), 4)


class TestNeverDiscoveredRoute(unittest.TestCase):
    def test_never_discovered_stays_unknown(self):
        tracker = pw.TargetTracker(120)
        tracker.route_stale = True  # discovery failed; no cached route
        snap = None
        for _ in range(2):
            snap = pw.build_target_snapshot(
                make_tcfg(), tracker, make_endpoint(), make_cfg(), False
            )
        self.assertEqual(snap["state"], "unknown")
        self.assertEqual(snap["hops"], [])


class TestSymmetricForwardLoss(unittest.TestCase):
    def test_downstream_loss_not_blamed_on_earlier_hop(self):
        # Destination loses 30%; hop 5 loses only 10% — the loss is
        # downstream of hop 5, so it must NOT confirm there (the one-
        # sided check charged hop 5 with the full 30%).
        report = json.loads(json.dumps(test_trippy.CLOUDFLARE))
        report["hops"][8].update({"loss_pct": 30.00, "recv": 7})
        report["hops"][4].update({"loss_pct": 10.00, "recv": 9})
        _snap, hops = test_trippy._snapshot_for(report)
        self.assertEqual(hops[5]["loss_status"], "unconfirmed")
        self.assertIsNone(hops[5]["forward_loss_pct"])

    def test_matching_loss_still_confirms(self):
        report = json.loads(json.dumps(test_trippy.CLOUDFLARE))
        report["hops"][8].update({"loss_pct": 30.00, "recv": 7})
        report["hops"][4].update({"loss_pct": 28.00, "recv": 7})
        _snap, hops = test_trippy._snapshot_for(report)
        self.assertEqual(hops[5]["loss_status"], "confirmed")
        self.assertEqual(hops[5]["forward_loss_pct"], 30.00)


class TestUnresolvedTcp(unittest.TestCase):
    def _snap_twice(self, tcp):
        tracker = pw.TargetTracker(120)
        tracker.route = [
            {"ttl": 1, "host": "203.0.113.1", "rtt_ms": 5.0}
        ]
        tracker.route_stale = False
        snap = None
        for _ in range(2):
            snap = pw.build_target_snapshot(
                make_tcfg(protocol="tcp", port=443),
                tracker, make_endpoint(), make_cfg(), False, tcp=tcp,
            )
        return snap

    def test_unresolved_is_not_evidence(self):
        # Contract: unresolved is not a measured crit.
        # The other half: it is
        # not a free pass either — a configured check that could not
        # run caps the verdict at unknown instead of publishing ok.
        # The full expectations live in test_tcp_evidence.py; this test
        # guards against a fake crit.
        snap = self._snap_twice({
            "port": 443, "status": "unresolved", "connect_ms": None,
            "ok_count": 0, "attempts": 3,
        })
        self.assertNotEqual(snap["state"], "crit")
        self.assertNotEqual(snap["state"], "down")

    def test_refused_is_measured_crit(self):
        snap = self._snap_twice({
            "port": 443, "status": "refused", "connect_ms": None,
            "ok_count": 0, "attempts": 3,
        })
        self.assertEqual(snap["state"], "crit")
        self.assertEqual(snap["worst_hop"]["reason"], "tcp/443 refused")


class TestResumedTargetReset(unittest.TestCase):
    def test_resume_drops_frozen_tracker(self):
        with tempfile.TemporaryDirectory() as td:
            daemon = pw.Daemon(td)
            ta = pw.TargetTracker(120)
            tb = pw.TargetTracker(120)
            daemon.trackers = {"a": ta, "b": tb}
            daemon._prev_enabled_ids = {"b"}
            daemon._reset_resumed_trackers({"a", "b"})
            self.assertNotIn("a", daemon.trackers)  # resumed: dropped
            self.assertIs(daemon.trackers["b"], tb)  # continuous: kept
            # Still enabled next cycle: no second drop.
            ta2 = pw.TargetTracker(120)
            daemon.trackers["a"] = ta2
            daemon._reset_resumed_trackers({"a", "b"})
            self.assertIs(daemon.trackers["a"], ta2)
            # Disable b for a cycle, then re-enable: dropped again.
            daemon._reset_resumed_trackers({"a"})
            daemon._reset_resumed_trackers({"a", "b"})
            self.assertNotIn("b", daemon.trackers)


class TestSilentTracepathDeadline(unittest.TestCase):
    def test_silent_child_is_killed_at_deadline(self):
        r_fd, w_fd = os.pipe()
        proc = mock.Mock()
        proc.stdout = io.TextIOWrapper(os.fdopen(r_fd, "rb"))
        proc.kill = lambda: None
        proc.wait = lambda timeout=None: 0
        try:
            with mock.patch.object(pw, "TRACEPATH_DEADLINE_S", 0.3), \
                    mock.patch.object(pw.subprocess, "Popen",
                                      lambda *a, **k: proc):
                start = time.monotonic()
                hops, reached = pw.probe_tracepath("203.0.113.1", 30)
                elapsed = time.monotonic() - start
        finally:
            os.close(w_fd)
        self.assertEqual(hops, [])
        self.assertFalse(reached)
        self.assertLess(elapsed, 3.0)


if __name__ == "__main__":
    unittest.main()
