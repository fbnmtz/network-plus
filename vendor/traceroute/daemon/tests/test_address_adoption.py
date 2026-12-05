"""An address reported by Trippy is adopted before the endpoint
probes run; evidence carries across pool moves on public address
space only; and IPv6 range keys are computed with ipaddress.
"""

import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import pathwatchd as pw

CFG = pw.normalize_config(None)

# Public addresses (documentation ranges are not local space):
# A and NEAR share a /16; B is a different network entirely.
A = "203.0.113.10"
NEAR = "203.0.113.20"
B = "198.51.100.20"
# Local pair in one /16 — a migration, not a pool.
L1 = "192.168.1.10"
L2 = "192.168.1.20"


class Patch:
    def __init__(self, **kw):
        self.kw = kw
        self.orig = {}

    def __enter__(self):
        for k, v in self.kw.items():
            self.orig[k] = getattr(pw, k)
            setattr(pw, k, v)
        return self

    def __exit__(self, *exc):
        for k, v in self.orig.items():
            setattr(pw, k, v)


def _ping_ok(host, count, timeout):
    return {"reachable": True, "rtt_min_ms": 5.0, "rtt_avg_ms": 6.0,
            "rtt_max_ms": 7.0, "loss_pct": 0.0, "jitter_ms": 1.0,
            "error": None, "sent": count, "received": count}


class _ProbePatch:
    """Tier 0 probe recorders with scripted resolutions (the
    test_destination_changes pattern)."""

    def __init__(self, answers):
        self.answers = iter(answers)
        self.trace_calls = []
        self.ping_calls = []

    def __enter__(self):
        self._saved = (pw.resolve_ip, pw.probe_tracepath, pw.probe_ping,
                       pw.probe_tcp, pw.TargetTracker.ensure_names)
        pw.resolve_ip = lambda host: next(self.answers)
        pw.probe_tracepath = self._tracepath
        pw.probe_ping = self._ping
        pw.probe_tcp = lambda dest, port, timeout, attempts=3: {
            "port": port, "status": "open", "connect_ms": 6.0,
            "ok_count": attempts, "attempts": attempts}
        pw.TargetTracker.ensure_names = lambda self_, ips: None
        return self

    def _tracepath(self, dest, max_ttl):
        self.trace_calls.append(dest)
        return ([{"ttl": 1, "host": "192.168.10.1", "rtt_ms": 1.0},
                 {"ttl": 2, "host": dest, "rtt_ms": 6.0}], True)

    def _ping(self, dest, count, timeout):
        self.ping_calls.append(dest)
        return _ping_ok(dest, count, timeout)

    def __exit__(self, *exc):
        (pw.resolve_ip, pw.probe_tracepath, pw.probe_ping, pw.probe_tcp,
         pw.TargetTracker.ensure_names) = self._saved
        return False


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


TCFG = {"id": "h", "name": "h", "host": "host.test", "enabled": True}


class TestNetKey(unittest.TestCase):
    """Network keys are real network identities."""

    def test_ipv6_compressed_forms_share_a_48_key(self):
        self.assertEqual(pw._net_key("2001:db8::1"),
                         pw._net_key("2001:db8:0:1::1"))

    def test_ipv6_different_48_differs(self):
        self.assertNotEqual(pw._net_key("2001:db8::1"),
                            pw._net_key("2001:db8:1::1"))

    def test_ipv4_16_key(self):
        self.assertEqual(pw._net_key("203.0.113.10"),
                         pw._net_key("203.0.113.20"))
        self.assertNotEqual(pw._net_key("203.0.113.10"),
                            pw._net_key("198.51.100.10"))

    def test_unparseable_passes_through(self):
        self.assertEqual(pw._net_key("not-an-ip"), "not-an-ip")


class TestLocalRepoint(unittest.TestCase):
    """On local space a new address is a different machine."""

    def _cfg(self):
        cfg = pw.normalize_config({})
        cfg["tracepath_every_cycles"] = 5
        return cfg

    def test_private_same_subnet_move_resets(self):
        d = _daemon_t0()
        cfg = self._cfg()
        with _ProbePatch([L1, L2]) as probes:
            d.cycle = 1
            d.probe_target(TCFG, cfg, None)
            first = d.trackers["h"]
            d.cycle = 2
            snap, events = d.probe_target(TCFG, cfg, None)
            # Same /16, but local: full evidence reset.
            self.assertIsNot(d.trackers["h"], first)
            self.assertEqual(snap["endpoint_ip"], L2)
            self.assertEqual(probes.trace_calls, [L1, L2])
            details = [det for (k, det, _t) in events
                       if k == "endpoint_change"]
            self.assertEqual(len(details), 1)
            self.assertIn("destination evidence reset", details[0])

    def test_private_returning_address_keeps_evidence(self):
        d = _daemon_t0()
        cfg = self._cfg()
        with _ProbePatch([L1, L2, L1]):
            trackers = []
            for cyc in (1, 2, 3):
                d.cycle = cyc
                d.probe_target(TCFG, cfg, None)
                trackers.append(d.trackers["h"])
            self.assertIsNot(trackers[1], trackers[0])   # L2: reset
            self.assertIs(trackers[2], trackers[1])      # L1: known

    def test_public_range_rule_unchanged(self):
        # The public-address behavior stands (also covered in
        # test_destination_changes): an unseen public address in a used range is
        # a pool member.
        d = _daemon_t0()
        cfg = self._cfg()
        with _ProbePatch([A, NEAR]):
            d.cycle = 1
            d.probe_target(TCFG, cfg, None)
            first = d.trackers["h"]
            d.cycle = 2
            snap, events = d.probe_target(TCFG, cfg, None)
            self.assertIs(d.trackers["h"], first)
            self.assertEqual(snap["endpoint_ip"], NEAR)


def _hop(ttl, host, recv, rtt=None):
    return {"ttl": ttl, "host": host, "hosts": [host], "sent": 10,
            "recv": recv, "loss_pct": 0.0 if recv else 100.0,
            "rtt_last_ms": rtt, "rtt_avg_ms": rtt, "rtt_best_ms": rtt,
            "rtt_worst_ms": rtt, "jitter_ms": None}


def _daemon_t1():
    d = pw.Daemon.__new__(pw.Daemon)
    d.dir = tempfile.mkdtemp()
    d.cycle = 0
    d.trackers = {}
    d.trippy = {"present": True, "path": "/trip", "status": "ready",
                "caps_ok": True, "version": "0.13.0", "error": None,
                "protocols": {"default": True, "tcp": True}}
    d._trippy_dirty = False
    d._trippy_identity = None
    d._trippy_smoke_due = 0
    d.trippy_ready = lambda proto: True
    return d


TCFG_TCP = {"id": "t", "name": "T", "host": "host.test",
            "enabled": True, "protocol": "tcp", "port": 443}
WHEN = "2026-10-16T00:00:00+00:00"


class TestTrippyAdoption(unittest.TestCase):
    """A validated Trippy report's target_ip is adopted —
    classified and rebound — before ping/TCP run."""

    def _run(self, report_ip):
        d = _daemon_t1()
        report = {"target_ip": report_ip,
                  "hops": [_hop(1, "10.0.0.1", 10, 1.0),
                           _hop(2, report_ip, 10, 6.0)]}
        calls = {"ping": [], "tcp": []}

        def ping(dest, count, timeout):
            calls["ping"].append(dest)
            return _ping_ok(dest, count, timeout)

        def tcp(dest, port, timeout, attempts=3):
            calls["tcp"].append(dest)
            return {"port": port, "status": "open", "connect_ms": 6.0,
                    "ok_count": attempts, "attempts": attempts}

        saved_names = pw.TargetTracker.ensure_names
        pw.TargetTracker.ensure_names = lambda self_, ips: None
        try:
            with Patch(probe_trippy=lambda *a, **k: (report, None),
                       resolve_ip=lambda host: A,
                       probe_ping=ping, probe_tcp=tcp,
                       probe_tracepath=lambda *a, **k: ([], False)):
                d.cycle = 1
                snap, events = d.probe_target(TCFG_TCP, dict(CFG), WHEN)
        finally:
            pw.TargetTracker.ensure_names = saved_names
        return d, snap, events, calls

    def test_repoint_report_rebinds_endpoint_probes(self):
        d, snap, events, calls = self._run(B)
        # Every endpoint measurement this cycle belongs to B —
        # the address the snapshot names.
        self.assertEqual(calls["ping"], [B])
        self.assertEqual(calls["tcp"], [B])
        self.assertEqual(snap["endpoint_ip"], B)
        self.assertEqual(snap["engine"], "tier1")
        kinds = [k for (k, _det, _t) in events]
        self.assertIn("endpoint_change", kinds)

    def test_pool_report_rebinds_without_reset(self):
        d, snap, events, calls = self._run(NEAR)
        self.assertEqual(calls["ping"], [NEAR])
        self.assertEqual(calls["tcp"], [NEAR])
        self.assertEqual(snap["endpoint_ip"], NEAR)
        details = [det for (k, det, _t) in events
                   if k == "endpoint_change"]
        self.assertEqual(len(details), 1)
        self.assertIn("known address range", details[0])

    def test_matching_report_is_quiet(self):
        d, snap, events, calls = self._run(A)
        self.assertEqual(calls["ping"], [A])
        self.assertEqual(snap["endpoint_ip"], A)
        self.assertNotIn("endpoint_change",
                         [k for (k, _det, _t) in events])


if __name__ == "__main__":
    unittest.main()
