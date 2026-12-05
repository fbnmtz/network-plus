"""Damping confirms a worse state from consecutive readings at or above
each severity floor, and a long wall-clock gap (e.g. suspend)
expires route health, clears the loss window and forces rediscovery.
"""

import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

import pathwatchd as pw

DEST = "203.0.113.7"
TCFG = {"id": "h", "name": "h", "host": "host.test", "enabled": True}
T0 = "2026-10-16T08:00:00+00:00"
T1 = "2026-10-17T08:00:00+00:00"  # 24 h later


def _established(state="ok"):
    d = pw._Damp()
    for _ in range(3):
        d.update(state)
    assert d.state == state
    return d


class TestDampFloors(unittest.TestCase):
    """Floors confirm across alternating raw states."""

    def test_alternating_warn_crit_publishes_warn_never_crit(self):
        d = _established()
        published = []
        for i in range(10):
            published.append(d.update("warn" if i % 2 == 0 else "crit"))
        self.assertEqual(published[0], "ok")
        self.assertEqual(published[1], "warn")
        self.assertNotIn("crit", published)
        self.assertEqual(d.state, "warn")

    def test_crit_needs_two_consecutive(self):
        d = _established()
        d.update("warn")
        d.update("crit")
        self.assertEqual(d.state, "warn")
        self.assertEqual(d.update("crit"), "crit")

    def test_single_spike_still_held(self):
        d = _established()
        self.assertEqual(d.update("crit"), "ok")
        self.assertEqual(d.update("ok"), "ok")

    def test_steady_states_confirm_as_before(self):
        d = _established()
        self.assertEqual(d.update("warn"), "ok")
        self.assertEqual(d.update("warn"), "warn")
        d2 = _established()
        self.assertEqual(d2.update("crit"), "ok")
        self.assertEqual(d2.update("crit"), "crit")

    def test_unknown_exit_still_two_confirmations(self):
        d = pw._Damp()
        self.assertEqual(d.update("ok"), "unknown")
        self.assertEqual(d.update("ok"), "ok")

    def test_recovery_still_immediate(self):
        d = _established()
        d.update("crit")
        d.update("crit")
        self.assertEqual(d.state, "crit")
        self.assertEqual(d.update("ok"), "ok")


def _daemon_t0():
    d = pw.Daemon.__new__(pw.Daemon)
    d.dir = tempfile.mkdtemp()
    d.trackers = {}
    d.cycle = 0
    d.trippy = {"present": False, "path": None, "caps_ok": False,
                "status": "missing", "version": None, "error": None,
                "protocols": {"default": False, "tcp": False}}
    d._trippy_dirty = False
    return d


def _ping_ok(host, count, timeout):
    return {"reachable": True, "rtt_min_ms": 5.0, "rtt_avg_ms": 6.0,
            "rtt_max_ms": 7.0, "loss_pct": 0.0, "jitter_ms": 1.0,
            "error": None, "sent": count, "received": count}


class _Probes:
    """Scripted Tier 0 probes: crit route until `healthy`, then
    a healthy route; healthy pings throughout."""

    def __init__(self):
        self.trace_calls = []
        self.healthy = False
        self._saved = None

    def __enter__(self):
        self._saved = (pw.resolve_ip, pw.probe_tracepath, pw.probe_ping,
                       pw.TargetTracker.ensure_names)
        pw.resolve_ip = lambda host: DEST
        pw.probe_tracepath = self._trace
        pw.probe_ping = _ping_ok
        pw.TargetTracker.ensure_names = lambda self_, ips: None
        return self

    def _trace(self, dest, max_ttl):
        self.trace_calls.append(dest)
        last_rtt = 6.0 if self.healthy else 125.0
        return ([{"ttl": 1, "host": "192.168.10.1", "rtt_ms": 1.0},
                 {"ttl": 2, "host": dest, "rtt_ms": last_rtt}], True)

    def __exit__(self, *exc):
        (pw.resolve_ip, pw.probe_tracepath, pw.probe_ping,
         pw.TargetTracker.ensure_names) = self._saved
        return False


class TestSuspendGapExpiresEvidence(unittest.TestCase):
    """Cached crit, 24 h gap, healthy now."""

    def test_gap_cycle_rediscovers_and_drops_old_crit(self):
        d = _daemon_t0()
        cfg = pw.normalize_config({})
        cfg["tracepath_every_cycles"] = 5
        cfg["cycle_seconds"] = 60
        with _Probes() as probes:
            # Pre-gap: two discoveries (cycles 1 and 6) confirm
            # the crit hop evidence; the state publishes crit.
            snap = None
            for cyc in range(1, 9):
                d.cycle = cyc
                snap, _ = d.probe_target(TCFG, cfg, T0)
            self.assertEqual(snap["state"], "crit")
            self.assertEqual(len(probes.trace_calls), 2)
            tracker = d.trackers["h"]
            self.assertGreaterEqual(len(tracker.loss_samples), 3)
            # The machine sleeps 24 h. Probes are healthy now.
            probes.healthy = True
            d.cycle = 9
            snap, events = d.probe_target(TCFG, cfg, T1)
            # Rediscovery was forced on the gap cycle...
            self.assertEqual(len(probes.trace_calls), 3)
            # ...the old crit is gone (honest unknown while the
            # restarted dampers re-confirm)...
            self.assertNotEqual(snap["state"], "crit")
            self.assertEqual(snap["state"], "unknown")
            # ...the loss window restarted...
            self.assertEqual(len(tracker.loss_samples), 1)
            # ...and the expiry was logged.
            self.assertIn("evidence_expired",
                          [k for k, _detail, _tid in events])


if __name__ == "__main__":
    unittest.main()
