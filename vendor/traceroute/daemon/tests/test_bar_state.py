"""Bar state aggregation is order-independent, and an endpoint incident
names loss only when loss determined its severity.
"""
import itertools
import os
import sys
import unittest

sys.path.insert(
    0, os.path.join(os.path.dirname(__file__), "..")
)

import pathwatchd as pw


def make_cfg():
    return {
        "thresholds": dict(pw.DEFAULT_CONFIG["thresholds"]),
        "targets": [],
    }


def make_endpoint(rtt_avg_ms, loss_pct):
    return {
        "rtt_avg_ms": rtt_avg_ms,
        "rtt_min_ms": rtt_avg_ms,
        "rtt_max_ms": rtt_avg_ms,
        "jitter_ms": 0.0,
        "loss_pct": loss_pct,
        "reachable": True,
        "error": None,
    }


def make_snapshot(rtt_avg_ms, loss_pct):
    tcfg = {
        "id": "t1",
        "name": "Test",
        "host": "203.0.113.1",
        "protocol": "icmp",
        "port": None,
        "thresholds": None,
    }
    tracker = pw.TargetTracker(120)
    return pw.build_target_snapshot(
        tcfg, tracker, make_endpoint(rtt_avg_ms, loss_pct),
        make_cfg(), False,
    )


class TestAggregateBarState(unittest.TestCase):
    def test_empty_is_unknown(self):
        self.assertEqual(pw.aggregate_bar_state([]), "unknown")

    def test_unknown_is_never_dropped(self):
        for states in itertools.permutations(["unknown", "ok", "ok"]):
            self.assertEqual(
                pw.aggregate_bar_state(list(states)), "unknown", states
            )

    def test_measured_state_outranks_unknown(self):
        for states in itertools.permutations(["unknown", "warn", "ok"]):
            self.assertEqual(
                pw.aggregate_bar_state(list(states)), "warn", states
            )

    def test_all_ok(self):
        self.assertEqual(pw.aggregate_bar_state(["ok", "ok"]), "ok")

    def test_worst_wins(self):
        self.assertEqual(
            pw.aggregate_bar_state(["ok", "crit", "warn"]), "crit"
        )
        self.assertEqual(
            pw.aggregate_bar_state(["down", "crit"]), "down"
        )


class TestEndpointReason(unittest.TestCase):
    def test_latency_crit_not_masked_by_incidental_loss(self):
        snap = make_snapshot(300.0, 0.1)
        self.assertEqual(snap["worst_hop"]["kind"], "endpoint")
        self.assertEqual(snap["worst_hop"]["reason"], "rtt 300 ms")

    def test_loss_driven_crit_reports_loss(self):
        snap = make_snapshot(20.0, 15.0)
        self.assertEqual(snap["worst_hop"]["kind"], "endpoint")
        self.assertEqual(snap["worst_hop"]["reason"], "loss 15%")

    def test_loss_warn_with_ok_rtt_reports_loss(self):
        snap = make_snapshot(20.0, 7.0)
        self.assertEqual(snap["worst_hop"]["reason"], "loss 7%")


if __name__ == "__main__":
    unittest.main()
