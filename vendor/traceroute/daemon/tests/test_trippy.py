#!/usr/bin/env python3
"""Fixture tests for the Tier 1 (Trippy) parser, route policy, and
forward-loss confirmation.

The embedded reports are synthetic, shaped like Trippy 0.13 JSON: a
default-protocol run (a hop-5 10% loss mirage with a 0% destination)
and a TCP/53 run (silent hops 3–4, a 30% mid-path mirage, and ECMP —
2 hosts at ttl 7, 6 at ttl 8).

Run:  python3 -m unittest daemon.tests.test_trippy -v
Or, against your own saved reports:
      PW_FIXTURES=/path/to/reports python3 daemon/tests/test_trippy.py
"""

import json
import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import pathwatchd as pw


def _hop(ttl, ips, sent, recv, loss, last, avg, best, worst, jitter=0.0):
    # Trippy 0.13 serializes decimals as STRINGS in its JSON reports
    # ("0.00") — mirror the real encoder exactly.
    def d(v):
        return "%.2f" % v
    return {
        "ttl": ttl,
        "hosts": [{"ip": ip, "hostname": ip} for ip in ips],
        "loss_pct": d(loss),
        "sent": sent,
        "recv": recv,
        "last": d(last),
        "avg": d(avg),
        "best": d(best),
        "worst": d(worst),
        "jitter": d(jitter),
        "javg": "0.00",
        "jinta": "0.00",
        "jmax": "0.00",
        "stddev": "0.00",
        "tos": 0,
        "nat": False,
        "extensions": [],
    }


# Synthetic Trippy 0.13 reports (values invented; the SHAPE mirrors
# real reports): a default-protocol run with a hop-5 10% loss mirage
# behind a 0% destination.
CLOUDFLARE = {
    "info": {
        "target": {"ip": "1.1.1.1", "hostname": "1.1.1.1"},
        "start_timestamp": "2026-01-01T00:00:00Z",
        "end_timestamp": "2026-01-01T00:00:10Z",
    },
    "hops": [
        _hop(1, ["192.168.10.1"], 10, 10, 0.00, 2.00, 2.50, 2.03, 4.00, 0.30),
        _hop(2, ["192.168.20.254"], 10, 10, 0.00, 3.00, 3.50, 3.00, 4.00, 0.30),
        _hop(3, ["198.18.106.1"], 10, 10, 0.00, 5.00, 5.00, 4.00, 7.00, 2.00),
        _hop(4, ["198.18.240.46"], 10, 10, 0.00, 6.00, 6.00, 5.00, 7.00, 0.50),
        _hop(5, ["198.18.18.88"], 10, 9, 10.00, 12.00, 13.22, 12.00, 15.00, 2.00),
        _hop(6, ["198.18.16.255"], 10, 10, 0.00, 13.00, 14.00, 13.00, 16.00, 0.80),
        _hop(7, ["198.51.100.78"], 10, 10, 0.00, 12.00, 14.00, 12.00, 17.00, 0.90),
        _hop(8, ["198.51.100.119"], 10, 10, 0.00, 16.00, 15.00, 13.00, 20.00, 1.80),
        _hop(9, ["1.1.1.1"], 10, 10, 0.00, 16.00, 15.00, 14.00, 16.00, 1.90),
    ],
}

# Synthetic TCP/53 report — silent hops, a 30% mirage, ECMP (2 hosts
# at ttl 7, 6 at ttl 8).
CLOUDFLARE_TCP = {
    "info": {"target": {"ip": "1.1.1.1", "hostname": "1.1.1.1"}},
    "hops": [
        _hop(1, ["192.168.10.1"], 10, 10, 0.00, 2.00, 2.50, 2.00, 3.00, 0.10),
        _hop(2, ["192.168.20.254"], 10, 10, 0.00, 4.00, 4.00, 4.00, 5.00, 0.10),
        _hop(3, [], 10, 0, 100.00, 0.00, 0.00, 0.00, 0.00),
        _hop(4, [], 10, 0, 100.00, 0.00, 0.00, 0.00, 0.00),
        _hop(5, ["198.18.18.88"], 10, 7, 30.00, 13.00, 14.00, 13.00, 16.00, 1.80),
        _hop(6, ["198.18.16.255"], 10, 10, 0.00, 14.00, 14.00, 13.00, 16.00, 0.70),
        _hop(7, ["198.51.100.79", "198.51.100.78"], 10, 10, 0.00, 15.00, 15.00, 13.00, 17.00, 1.80),
        _hop(8, ["198.51.100.147", "198.51.100.139", "198.51.100.113",
                "198.51.100.133", "198.51.100.15", "198.51.100.141"],
             10, 10, 0.00, 15.00, 17.00, 15.00, 29.00, 1.10),
        _hop(9, ["1.1.1.1"], 10, 10, 0.00, 24.00, 21.00, 16.00, 25.00, 7.60),
    ],
}


def _endpoint_ok():
    return {
        "reachable": True,
        "rtt_avg_ms": 15.0,
        "rtt_min_ms": 13.0,
        "rtt_max_ms": 17.0,
        "loss_pct": 0.0,
        "jitter_ms": 0.5,
        "error": None,
        "sent": 10,
        "received": 10,
    }


def _snapshot_for(report):
    """Feed a report through parse -> route -> tracker -> snapshot,
    the same path probe_target takes on a Tier 1 success."""
    parsed = pw.parse_trippy_report(json.dumps(report))
    route, obs, reached = pw.trippy_route(parsed)
    cfg = pw.normalize_config(None)
    tcfg = next(t for t in cfg["targets"] if t["id"] == "cloudflare")
    tracker = pw.TargetTracker(cfg["history_cycles"])
    tracker.endpoint_ip = parsed["target_ip"]
    tracker.note_discovery(route, pw.now_iso(), reached)
    tracker.t1_obs = obs
    tracker.t1_fresh = True
    tracker.cycle_engine = "tier1"
    snap = pw.build_target_snapshot(
        tcfg, tracker, _endpoint_ok(), cfg, False, fresh_route=True
    )
    return snap, {h["ttl"]: h for h in snap["hops"]}


class ParseTests(unittest.TestCase):
    def test_cloudflare_shape(self):
        parsed = pw.parse_trippy_report(json.dumps(CLOUDFLARE))
        self.assertEqual(parsed["target_ip"], "1.1.1.1")
        self.assertEqual(len(parsed["hops"]), 9)
        hop5 = parsed["hops"][4]
        self.assertEqual(hop5["loss_pct"], 10.00)
        self.assertEqual(hop5["sent"], 10)
        self.assertEqual(hop5["recv"], 9)
        self.assertEqual(hop5["rtt_avg_ms"], 13.22)

    def test_silent_hop_rtts_become_none(self):
        parsed = pw.parse_trippy_report(json.dumps(CLOUDFLARE_TCP))
        hop3 = parsed["hops"][2]
        self.assertEqual(hop3["hosts"], [])
        self.assertIsNone(hop3["host"])
        self.assertEqual(hop3["loss_pct"], 100.00)
        # recv == 0: the printed 0.00 RTTs are NOT measurements.
        self.assertIsNone(hop3["rtt_avg_ms"])
        self.assertIsNone(hop3["rtt_best_ms"])
        self.assertIsNone(hop3["jitter_ms"])

    def test_ecmp_representative_is_deterministic(self):
        parsed = pw.parse_trippy_report(json.dumps(CLOUDFLARE_TCP))
        hop8 = parsed["hops"][7]
        self.assertEqual(len(hop8["hosts"]), 6)
        self.assertEqual(hop8["host"], "198.51.100.113")  # sorted-first
        hop7 = parsed["hops"][6]
        self.assertEqual(hop7["host"], "198.51.100.78")

    def test_extra_keys_tolerated(self):
        report = json.loads(json.dumps(CLOUDFLARE))
        report["future_field"] = {"x": 1}
        report["hops"][0]["another_future_key"] = [1, 2, 3]
        parsed = pw.parse_trippy_report(json.dumps(report))
        self.assertEqual(len(parsed["hops"]), 9)

    def test_rejects(self):
        bad = [
            "not json at all",
            json.dumps({"hops": "nope"}),
            json.dumps({"hops": []}),
            json.dumps({"hops": [{"ttl": True, "hosts": [], "sent": 1,
                                  "recv": 0, "loss_pct": 100.0}]}),
            json.dumps({"hops": [{"ttl": 1, "hosts": [], "sent": 5,
                                  "recv": 9, "loss_pct": 0.0}]}),
            json.dumps({"hops": [{"ttl": 1, "hosts": [], "sent": 5,
                                  "recv": 5, "loss_pct": 140.0}]}),
            json.dumps({"hops": [{"ttl": 1, "hosts": [{"noip": 1}],
                                  "sent": 5, "recv": 5, "loss_pct": 0.0}]}),
            json.dumps({"hops": [{"ttl": 1, "hosts": [], "sent": 5,
                                  "recv": 5, "loss_pct": float("nan")}]}),
            json.dumps({"hops": [{"ttl": 1, "hosts": [], "sent": 5,
                                  "recv": 5, "loss_pct": "lots"}]}),
            json.dumps({"hops": [{"ttl": 1, "hosts": [], "sent": 5,
                                  "recv": 5, "loss_pct": "1e2"}]}),
        ]
        for text in bad:
            with self.assertRaises(ValueError, msg=text[:60]):
                pw.parse_trippy_report(text)


class RouteTests(unittest.TestCase):
    def test_reached_and_no_trim_when_destination_last(self):
        parsed = pw.parse_trippy_report(json.dumps(CLOUDFLARE_TCP))
        route, obs, reached = pw.trippy_route(parsed)
        self.assertTrue(reached)
        self.assertEqual(len(route), 9)
        self.assertEqual(set(obs), {h["ttl"] for h in route})

    def test_silent_tail_trimmed(self):
        hops = [
            _hop(1, ["10.0.0.1"], 10, 10, 0.0, 1.0, 1.0, 1.0, 1.0),
            _hop(2, ["10.0.0.2"], 10, 10, 0.0, 2.0, 2.0, 2.0, 2.0),
        ] + [
            _hop(ttl, [], 10, 0, 100.0, 0.0, 0.0, 0.0, 0.0)
            for ttl in range(3, 13)
        ]
        report = {"info": {"target": {"ip": "10.9.9.9", "hostname": "x"}},
                  "hops": hops}
        parsed = pw.parse_trippy_report(json.dumps(report))
        route, obs, reached = pw.trippy_route(parsed)
        self.assertFalse(reached)
        self.assertEqual(len(route), 2 + 3)  # last live + 3 silent


class ConfirmationTests(unittest.TestCase):
    def test_rate_limit_mirage_is_unconfirmed(self):
        # The classic case: hop 5 loses 10%, destination loses 0%.
        _snap, hops = _snapshot_for(CLOUDFLARE)
        self.assertEqual(hops[5]["loss_pct"], 10.00)
        self.assertEqual(hops[5]["loss_status"], "unconfirmed")
        self.assertIsNone(hops[5]["forward_loss_pct"])
        self.assertNotEqual(hops[5]["state"], "crit")

    def test_tcp_mirage_and_silent_hops(self):
        _snap, hops = _snapshot_for(CLOUDFLARE_TCP)
        self.assertEqual(hops[5]["loss_status"], "unconfirmed")
        # Silent hops: measured 100% loss displays, stays unconfirmed
        # (destination at 0%), and never paints the hop crit.
        self.assertEqual(hops[3]["loss_pct"], 100.00)
        self.assertEqual(hops[3]["loss_status"], "unconfirmed")
        self.assertNotEqual(hops[3]["state"], "crit")
        # ECMP addresses ride along for the panel.
        self.assertEqual(len(hops[8]["hosts"]), 6)

    def test_real_forward_loss_confirms(self):
        report = json.loads(json.dumps(CLOUDFLARE))
        # Destination genuinely loses 30%; hop 5 loses 32% (within 5).
        report["hops"][8].update({"loss_pct": 30.00, "recv": 7})
        report["hops"][4].update({"loss_pct": 32.00, "recv": 7})
        _snap, hops = _snapshot_for(report)
        self.assertEqual(hops[5]["loss_status"], "confirmed")
        self.assertEqual(hops[5]["forward_loss_pct"], 30.00)
        self.assertEqual(hops[5]["state"], "crit")  # 30 >= loss_crit 10
        self.assertIsNotNone(_snap["worst_hop"])
        self.assertEqual(_snap["worst_hop"]["reason"], "forward loss 30%")

    def test_unknown_when_destination_absent(self):
        report = json.loads(json.dumps(CLOUDFLARE))
        report["hops"] = report["hops"][:6]  # destination never appears
        report["hops"][4].update({"loss_pct": 40.00, "recv": 6})
        _snap, hops = _snapshot_for(report)
        self.assertEqual(hops[5]["loss_status"], "unknown")
        self.assertIsNone(hops[5]["forward_loss_pct"])

    def test_zero_loss_has_no_status(self):
        _snap, hops = _snapshot_for(CLOUDFLARE)
        self.assertIsNone(hops[1]["loss_status"])
        self.assertEqual(hops[1]["loss_pct"], 0.00)
        self.assertEqual(hops[1]["rtt_best_ms"], 2.03)


class TestTier0Contract(unittest.TestCase):
    def test_tier0_hops_still_null_loss(self):
        cfg = pw.normalize_config(None)
        tcfg = next(t for t in cfg["targets"] if t["id"] == "cloudflare")
        tracker = pw.TargetTracker(cfg["history_cycles"])
        tracker.endpoint_ip = "1.1.1.1"
        route = [
            {"ttl": 1, "host": "192.168.10.1", "rtt_ms": 2.5},
            {"ttl": 2, "host": "1.1.1.1", "rtt_ms": 15.0},
        ]
        tracker.note_discovery(route, pw.now_iso(), True)
        snap = pw.build_target_snapshot(
            tcfg, tracker, _endpoint_ok(), cfg, False, fresh_route=True
        )
        for hop in snap["hops"]:
            self.assertIsNone(hop["loss_pct"])
            self.assertIsNone(hop["forward_loss_pct"])
            self.assertNotIn("hosts", hop)
        self.assertEqual(snap["engine"], "tier0")


class RealFixtureTests(unittest.TestCase):
    """Parse the raw captures when they are available."""

    def test_real_fixtures_parse(self):
        fixture_dir = os.environ.get("PW_FIXTURES")
        if not fixture_dir or not os.path.isdir(fixture_dir):
            self.skipTest("PW_FIXTURES not set")
        names = [n for n in os.listdir(fixture_dir) if n.endswith(".json")]
        self.assertTrue(names, "no fixture JSONs found")
        for name in names:
            with open(os.path.join(fixture_dir, name)) as fh:
                parsed = pw.parse_trippy_report(fh.read())
            self.assertTrue(parsed["hops"], name)
            route, obs, reached = pw.trippy_route(parsed)
            self.assertTrue(route, name)


if __name__ == "__main__":
    unittest.main(verbosity=2)
