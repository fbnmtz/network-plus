"""The panel's normalizeConfig tested as itself under Node, unresolved
TCP capping the verdict at unknown, ping errors not hiding measured
TCP evidence, all-silent discovery counting as no discovery, and
endpoint incidents publishing the metric that determined them.
"""
import json
import os
import shutil
import subprocess
import sys
import unittest

sys.path.insert(
    0, os.path.join(os.path.dirname(__file__), "..")
)

import pathwatchd as pw

from test_config_contract import make_cfg, make_endpoint, make_tcfg


def _tracker_with_route():
    tracker = pw.TargetTracker(120)
    tracker.route = [{"ttl": 1, "host": "203.0.113.1", "rtt_ms": 5.0}]
    tracker.route_stale = False
    return tracker


def _snap_n(tracker, endpoint, tcp, n=3):
    snap = None
    for _ in range(n):
        snap = pw.build_target_snapshot(
            make_tcfg(protocol="tcp", port=443),
            tracker, endpoint, make_cfg(), False, tcp=tcp,
        )
    return snap


TCP_UNRESOLVED = {
    "port": 443, "status": "unresolved", "connect_ms": None,
    "ok_count": 0, "attempts": 3,
}
TCP_REFUSED = {
    "port": 443, "status": "refused", "connect_ms": None,
    "ok_count": 0, "attempts": 3,
}


class TestUnresolvedTcpCapsVerdict(unittest.TestCase):
    """A configured check that could not run is an
    unknown channel — the path must not publish healthy on the
    remaining channels alone."""

    def test_unresolved_tcp_publishes_unknown_not_ok(self):
        snap = _snap_n(_tracker_with_route(), make_endpoint(),
                       TCP_UNRESOLVED)
        self.assertEqual(snap["state"], "unknown")
        self.assertEqual(
            snap["worst_hop"]["reason"], "tcp/443 unresolved")

    def test_no_tcp_configured_still_ok(self):
        tracker = _tracker_with_route()
        snap = None
        for _ in range(3):
            snap = pw.build_target_snapshot(
                make_tcfg(), tracker, make_endpoint(), make_cfg(),
                False, tcp=None,
            )
        self.assertEqual(snap["state"], "ok")


class TestPingErrorDoesNotSuppressTcp(unittest.TestCase):
    """Ping and TCP are independent channels; a ping
    probe failure contributes unknown for ping only."""

    def _endpoint_error(self):
        ep = make_endpoint(rtt_avg_ms=None, loss_pct=None)
        ep["reachable"] = False
        ep["error"] = "probe failed to run"
        return ep

    def test_refused_survives_ping_error(self):
        snap = _snap_n(_tracker_with_route(), self._endpoint_error(),
                       TCP_REFUSED)
        self.assertEqual(snap["state"], "crit")
        self.assertEqual(
            snap["worst_hop"]["reason"], "tcp/443 refused")
        self.assertEqual(snap["worst_hop"]["metric"], "tcp")

    def test_unresolved_plus_ping_error_is_unknown(self):
        snap = _snap_n(_tracker_with_route(), self._endpoint_error(),
                       TCP_UNRESOLVED)
        self.assertEqual(snap["state"], "unknown")
        self.assertEqual(
            snap["worst_hop"]["reason"], "probe failed to run")

    def test_ping_error_without_tcp_is_unknown(self):
        tracker = _tracker_with_route()
        snap = None
        for _ in range(3):
            snap = pw.build_target_snapshot(
                make_tcfg(), tracker, self._endpoint_error(),
                make_cfg(), False, tcp=None,
            )
        self.assertEqual(snap["state"], "unknown")
        self.assertEqual(
            snap["worst_hop"]["reason"], "probe failed to run")


class TestEndpointMetric(unittest.TestCase):
    """Endpoint incidents publish the
    metric that determined them."""

    def test_loss_incident_metric_is_loss(self):
        snap = _snap_n(_tracker_with_route(),
                       make_endpoint(loss_pct=15.0), None)
        self.assertEqual(snap["state"], "crit")
        self.assertEqual(snap["worst_hop"]["kind"], "endpoint")
        self.assertEqual(snap["worst_hop"]["metric"], "loss")
        self.assertEqual(snap["worst_hop"]["reason"], "loss 15%")

    def test_rtt_incident_metric_is_rtt(self):
        snap = _snap_n(_tracker_with_route(),
                       make_endpoint(rtt_avg_ms=300.0), None)
        self.assertEqual(snap["worst_hop"]["metric"], "rtt")
        self.assertEqual(snap["worst_hop"]["reason"], "rtt 300 ms")


class TestAllSilentDiscovery(unittest.TestCase):
    """A trace whose every hop is silent contains no
    route measurement — discovery has not succeeded, however
    healthy the endpoint ping is."""

    SILENT = "1:  no reply\n2:  no reply\n3:  no reply\n"
    MIXED = "1:  203.0.113.1   5.000ms\n2:  no reply\n3:  no reply\n"

    def _probe_twice(self, trace_out):
        import tempfile
        from unittest import mock
        hops, reached = pw.parse_tracepath(trace_out), False
        tcfg = {
            "id": "t1", "name": "Test", "host": "203.0.113.10",
            "enabled": True, "thresholds": None,
        }
        cfg = pw.normalize_config({})
        snap = None
        with tempfile.TemporaryDirectory() as td:
            daemon = pw.Daemon(td)
            with mock.patch.object(
                    pw, "probe_tracepath",
                    return_value=(hops, reached)), \
                 mock.patch.object(
                    pw, "probe_ping", return_value=make_endpoint()), \
                 mock.patch.object(
                    pw.Daemon, "trippy_ready",
                    lambda self, proto: False):
                for _ in range(2):
                    snap, _events = daemon.probe_target(
                        tcfg, cfg, pw.now_iso())
        return snap

    def test_parse_keeps_silent_hops(self):
        hops = pw.parse_tracepath(self.SILENT)
        self.assertEqual(len(hops), 3)
        self.assertTrue(all(h["host"] is None for h in hops))

    def test_all_silent_trace_is_not_discovery(self):
        snap = self._probe_twice(self.SILENT)
        self.assertEqual(snap["state"], "unknown")
        self.assertTrue(snap["route"]["stale"])
        self.assertIsNone(snap["route"]["discovered_at"])

    def test_mixed_trace_with_one_reply_is_discovery(self):
        snap = self._probe_twice(self.MIXED)
        self.assertEqual(snap["state"], "ok")
        self.assertFalse(snap["route"]["stale"])
        self.assertIsNotNone(snap["route"]["discovered_at"])


PANEL_QML = os.path.join(
    os.path.dirname(__file__), "..", "..", "TracerouteView.qml")


@unittest.skipUnless(shutil.which("node"),
                     "node not available for Panel.qml extraction")
class TestPanelNormalizeConfig(unittest.TestCase):
    """Test the panel's real normalizeConfig, not a re-implementation:
    extract defaultConfig/defaultTargets/normalizeConfig from Panel.qml
    and run the contract cases in Node."""

    def _run_cases(self):
        with open(PANEL_QML) as fh:
            src = fh.read()
        chunks = []
        for name in ("defaultConfig", "defaultTargets",
                     "slugifyId", "daemonTargetIds", "normalizeConfig"):
            start = src.index("function %s(" % name)
            # Functions end at the first closing brace at column 2.
            end = src.index("\n  }", start) + len("\n  }")
            chunks.append(src[start:end])
        script = "\n".join(chunks) + """
var cases = {
  absent: {cycle_seconds: 60},
  explicitEmpty: {targets: []},
  explicitNull: {targets: null},
  explicitList: {targets: [{id: "x", name: "X", host: "192.0.2.1", enabled: true}]},
  wholeAbsent: null
};
var out = {};
for (var k in cases) {
  var c = normalizeConfig(cases[k]);
  out[k] = c.targets.map(function(t) { return t.id });
}
console.log(JSON.stringify(out));
"""
        proc = subprocess.run(
            ["node", "-e", script], capture_output=True, text=True,
            timeout=30)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def test_panel_targets_contract(self):
        out = self._run_cases()
        defaults = ["gateway", "cloudflare", "google", "quad9"]
        self.assertEqual(out["absent"], defaults)
        self.assertEqual(out["explicitEmpty"], [])
        self.assertEqual(out["explicitNull"], defaults)
        self.assertEqual(out["explicitList"], ["x"])
        self.assertEqual(out["wholeAbsent"], defaults)


if __name__ == "__main__":
    unittest.main()
