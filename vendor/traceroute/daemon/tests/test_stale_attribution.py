"""A Trippy report in which every hop received nothing is not
discovery; while a route is stale its cached hops nominate no
worst hop; and Service.qml ranks severities like the daemon
(down > crit > warn > unknown > ok).
"""
import json
import os
import shutil
import subprocess
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import pathwatchd as pw

SERVICE_QML = os.path.normpath(
    os.path.join(os.path.dirname(__file__), "..", "..", "Service.qml")
)
CFG = pw.normalize_config(None)


def _ping(rtt=2.0, loss=0.0):
    def probe(host, count, timeout):
        return {"sent": count, "received": count, "loss_pct": loss,
                "rtt_min_ms": rtt - 1.0, "rtt_avg_ms": rtt,
                "rtt_max_ms": rtt + 1.0, "reachable": True,
                "jitter_ms": 0.5, "error": None}
    return probe


def _hop(ttl, host, recv, rtt=None):
    return {"ttl": ttl, "host": host, "hosts": [host], "sent": 10,
            "recv": recv, "loss_pct": 0.0 if recv else 100.0,
            "rtt_last_ms": rtt, "rtt_avg_ms": rtt, "rtt_best_ms": rtt,
            "rtt_worst_ms": rtt, "jitter_ms": None}


def _daemon():
    d = pw.Daemon.__new__(pw.Daemon)
    d.cycle = 0
    d.trackers = {}
    d.trippy = {"present": True, "path": "/trip", "status": "ready",
                "caps_ok": True, "error": None,
                "protocols": {"default": True, "tcp": True}}
    d._trippy_identity = None
    d._trippy_smoke_due = 0
    d.trippy_ready = lambda proto: True
    return d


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


TCFG = {"id": "t", "name": "T", "host": "1.1.1.1", "enabled": True}


class SilentTrippyReport(unittest.TestCase):
    def test_all_silent_report_falls_back(self):
        report = {"target_ip": "1.1.1.1",
                  "hops": [_hop(1, "10.0.0.1", 0), _hop(2, "10.0.0.2", 0),
                           _hop(3, "1.1.1.1", 0)]}
        calls = {"tracepath": 0}

        def tp(host, ttl):
            calls["tracepath"] += 1
            return ([{"ttl": 1, "host": "10.0.0.1", "rtt_ms": 1.0}], True)

        d = _daemon()
        with Patch(probe_trippy=lambda *a, **k: (report, None),
                   probe_tracepath=tp, probe_ping=_ping()):
            d.cycle = 1
            snap, _ = d.probe_target(TCFG, dict(CFG), "2026-10-15T00:00:00+00:00")
        tr = d.trackers["t"]
        self.assertEqual(snap["engine"], "tier0")
        self.assertEqual(tr.fallback_reason, "silent_report")
        self.assertGreaterEqual(calls["tracepath"], 1)

    def test_destination_only_response_is_accepted(self):
        report = {"target_ip": "1.1.1.1",
                  "hops": [_hop(1, "10.0.0.1", 0), _hop(2, "10.0.0.2", 0),
                           _hop(3, "1.1.1.1", 10, rtt=12.0)]}
        d = _daemon()
        with Patch(probe_trippy=lambda *a, **k: (report, None),
                   probe_tracepath=lambda *a, **k: ([], False),
                   probe_ping=_ping()):
            d.cycle = 1
            snap, _ = d.probe_target(TCFG, dict(CFG), "2026-10-15T00:00:00+00:00")
        self.assertEqual(snap["engine"], "tier1")
        self.assertFalse(snap["route"]["stale"])


class StaleAttribution(unittest.TestCase):
    def _warm_crit_segment(self):
        d = _daemon()
        d.trippy = {"present": False, "path": None, "status": "missing",
                    "caps_ok": False, "error": None,
                    "protocols": {"default": False, "tcp": False}}
        d.trippy_ready = lambda proto: False
        good = ([{"ttl": 1, "host": "10.0.0.1", "rtt_ms": 2.0},
                 {"ttl": 2, "host": "10.0.0.2", "rtt_ms": 152.0}], True)
        cfg = dict(CFG)
        cfg["tracepath_every_cycles"] = 1
        with Patch(probe_tracepath=lambda *a, **k: good,
                   probe_ping=_ping()):
            for i in range(2):
                d.cycle = i + 1
                snap, _ = d.probe_target(
                    TCFG, cfg, "2026-10-15T00:00:0%d+00:00" % i)
        self.assertEqual(snap["worst_hop"]["kind"], "segment")
        return d, cfg

    def test_stale_segment_loses_attribution_to_live_endpoint(self):
        d, cfg = self._warm_crit_segment()
        with Patch(probe_tracepath=lambda *a, **k: ([], False),
                   probe_ping=_ping(rtt=150.0)):
            for i in range(3):
                d.cycle = 10 + i
                snap, _ = d.probe_target(
                    TCFG, cfg, "2026-10-15T00:01:0%d+00:00" % i)
        self.assertTrue(snap["route"]["stale"])
        self.assertEqual(snap["state"], "warn")
        self.assertIsNotNone(snap["worst_hop"])
        self.assertEqual(snap["worst_hop"]["kind"], "endpoint")

    def test_stale_route_healthy_endpoint_no_candidate(self):
        d, cfg = self._warm_crit_segment()
        with Patch(probe_tracepath=lambda *a, **k: ([], False),
                   probe_ping=_ping()):
            for i in range(3):
                d.cycle = 10 + i
                snap, _ = d.probe_target(
                    TCFG, cfg, "2026-10-15T00:01:0%d+00:00" % i)
        self.assertTrue(snap["route"]["stale"])
        self.assertIsNone(snap["worst_hop"])


def _extract_function(src, name):
    start = src.index("function %s(" % name)
    brace = src.index("{", start)
    depth = 0
    for i in range(brace, len(src)):
        if src[i] == "{":
            depth += 1
        elif src[i] == "}":
            depth -= 1
            if depth == 0:
                return src[start:i + 1]
    raise ValueError("unbalanced braces in %s" % name)


@unittest.skipUnless(shutil.which("node"), "node not available")
@unittest.skipUnless(os.path.exists(SERVICE_QML), "Service.qml not found")
class ServiceSeverityOrdering(unittest.TestCase):
    def test_severity_matches_daemon_rank(self):
        with open(SERVICE_QML) as fh:
            src = fh.read()
        js = _extract_function(src, "severity") + """
const order = ["down", "crit", "warn", "unknown", "ok"];
const vals = {};
for (const s of order) vals[s] = severity(s);
console.log(JSON.stringify(vals));
"""
        out = subprocess.run(
            ["node", "-e", js], capture_output=True, text=True, timeout=30)
        self.assertEqual(out.returncode, 0, out.stderr)
        vals = json.loads(out.stdout.strip())
        self.assertGreater(vals["down"], vals["crit"])
        self.assertGreater(vals["crit"], vals["warn"])
        self.assertGreater(vals["warn"], vals["unknown"])
        self.assertGreater(vals["unknown"], vals["ok"])


if __name__ == "__main__":
    unittest.main()
