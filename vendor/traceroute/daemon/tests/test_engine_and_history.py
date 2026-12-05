"""Offline tracepath error lines are never hops, snapshots publish
endpoint and route status, a long sampling gap publishes a bounded
recheck marker, Trippy fallbacks carry a short detail, and history
records the TCP handshake and survives restarts.
"""

import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

import pathwatchd as pw
from test_damping_and_suspend import DEST, TCFG, T0, T1, _daemon_t0, _ping_ok

OFFLINE = """ 1?: [LOCALHOST]                      pmtu 1500
 1:  send: Network is unreachable
     Resume: pmtu 1500
"""

MIXED = """ 1?: [LOCALHOST]                      pmtu 1500
 1:  192.168.10.1                                          2.186ms
 2:  send failed
 3:  no reply
 4:  2001:db8::1                                           9.100ms
"""


class TestParserRejectsErrorLines(unittest.TestCase):
    def test_offline_output_has_no_hops(self):
        self.assertEqual(pw.parse_tracepath(OFFLINE), [])

    def test_error_line_mixed_with_responders(self):
        hops = pw.parse_tracepath(MIXED)
        self.assertEqual([h["ttl"] for h in hops], [1, 3, 4])
        self.assertEqual(hops[0]["host"], "192.168.10.1")
        self.assertIsNone(hops[1]["host"])          # silent kept
        self.assertEqual(hops[2]["host"], "2001:db8::1")


class _Scripted:
    def __init__(self, trace):
        self.trace = trace

    def __enter__(self):
        self._saved = (pw.resolve_ip, pw.probe_tracepath, pw.probe_ping,
                       pw.TargetTracker.ensure_names)
        pw.resolve_ip = lambda host: DEST
        pw.probe_tracepath = lambda dest, ttl: self.trace(dest)
        pw.probe_ping = _ping_ok
        pw.TargetTracker.ensure_names = lambda self_, ips: None
        return self

    def __exit__(self, *exc):
        (pw.resolve_ip, pw.probe_tracepath, pw.probe_ping,
         pw.TargetTracker.ensure_names) = self._saved
        return False


def _good(dest):
    return ([{"ttl": 1, "host": "192.168.10.1", "rtt_ms": 1.0},
             {"ttl": 2, "host": dest, "rtt_ms": 6.0}], True)


class TestOfflineDiscoveryKeepsRoute(unittest.TestCase):
    def test_failed_discovery_keeps_previous_route_stale(self):
        d = _daemon_t0()
        cfg = pw.normalize_config({})
        state = {"online": True}

        def trace(dest):
            if state["online"]:
                return _good(dest)
            return (pw.parse_tracepath(OFFLINE), False)

        with _Scripted(trace):
            d.cycle = 1
            snap, _ = d.probe_target(TCFG, cfg, T0)
            self.assertEqual(snap["route_status"], "fresh")
            state["online"] = False
            d.cycle = 2
            snap, _ = d.probe_target(TCFG, cfg, T1)   # gap forces rediscovery
            hosts = [h["host"] for h in snap["hops"]]
            self.assertNotIn("send", hosts)
            self.assertEqual(hosts, ["192.168.10.1", DEST])
            self.assertEqual(snap["route_status"], "stale")
            self.assertTrue(snap["route"]["stale"])
            # The endpoint half is published on its own.
            self.assertIn("endpoint_state", snap)


class TestRecheckWindow(unittest.TestCase):
    def test_recheck_published_then_bounded(self):
        d = _daemon_t0()
        cfg = pw.normalize_config({})
        with _Scripted(lambda dest: ([], False)):    # discovery keeps failing
            d.cycle = 1
            d.probe_target(TCFG, cfg, T0)
            d.cycle = 2
            snap, _ = d.probe_target(TCFG, cfg, T1)
            self.assertEqual(snap["recheck"]["since"], T1)
            seen = []
            for i in range(3, 8):
                d.cycle = i
                snap, _ = d.probe_target(TCFG, cfg, T1)
                seen.append("recheck" in snap)
            # At most 3 cycles of "rechecking", then the evidence stands.
            self.assertEqual(seen[-1], False)
            self.assertLessEqual(sum(1 for s in seen if s), 2)

    def test_recheck_clears_on_recovery(self):
        d = _daemon_t0()
        cfg = pw.normalize_config({})
        with _Scripted(_good):
            d.cycle = 1
            d.probe_target(TCFG, cfg, T0)
            snap = None
            for i in range(2, 6):
                d.cycle = i
                snap, _ = d.probe_target(TCFG, cfg, T1)
                if snap["state"] == "ok":
                    break
            self.assertEqual(snap["state"], "ok")
            self.assertNotIn("recheck", snap)


class TestEngineSummary(unittest.TestCase):
    def test_dns(self):
        self.assertEqual(pw.engine_error_summary(
            "exit_1",
            "Error: failed to resolve target: example.test (DNS lookup failed)"),
            "DNS lookup failed")

    def test_connect(self):
        self.assertEqual(pw.engine_error_summary(
            "exit_1", "Error: error: IO error: Connect error for 1.1.1.1"),
            "network unreachable")

    def test_fallback_strips_prefixes(self):
        self.assertEqual(pw.engine_error_summary(
            "exit_2", "Error: error: something odd\nmore"), "something odd")

    def test_codes(self):
        self.assertEqual(pw.engine_error_summary("timeout", ""),
                         "report timed out")
        self.assertIsNone(pw.engine_error_summary("exit_3", ""))


class TestTcpHistory(unittest.TestCase):
    def test_history_records_handshake(self):
        d = _daemon_t0()
        cfg = pw.normalize_config({})
        tcfg = dict(TCFG, protocol="tcp", port=443)
        saved = pw.probe_tcp
        pw.probe_tcp = lambda host, port, timeout_s, attempts=3: {
            "port": port, "status": "open", "connect_ms": 42.0,
            "ok_count": 3, "attempts": 3}
        try:
            with _Scripted(_good):
                d.cycle = 1
                snap, _ = d.probe_target(tcfg, cfg, T0)
        finally:
            pw.probe_tcp = saved
        self.assertEqual(snap["history"][-1]["tcp_ms"], 42.0)
        self.assertEqual((snap["protocol"], snap["port"]), ("tcp", 443))


class TestHistorySeed(unittest.TestCase):
    def test_restart_shows_persisted_history(self):
        import json, tempfile
        d = _daemon_t0()
        with tempfile.NamedTemporaryFile("w", suffix=".jsonl", delete=False) as fh:
            for i in range(5):
                fh.write(json.dumps({"t": "2026-10-16T07:5%d:00+00:00" % i,
                    "targets": {"h": {"state": "ok", "rtt_avg_ms": 6.0 + i,
                                      "loss_pct": 0.0,
                                      "k": "%s||" % TCFG["host"]}}}) + "\n")
            # Another destination under the same id, and a legacy row
            # without a fingerprint: neither may be restored.
            fh.write(json.dumps({"t": "2026-10-16T07:56:00+00:00",
                "targets": {"h": {"state": "crit", "rtt_avg_ms": 999.0,
                                  "k": "other.test||"}}}) + "\n")
            fh.write(json.dumps({"t": "2026-10-16T07:57:00+00:00",
                "targets": {"h": {"state": "crit", "rtt_avg_ms": 998.0}}}) + "\n")
            fh.write("not json\n")
            d.history_path = fh.name
        cfg = pw.normalize_config({})
        with _Scripted(_good):
            d.cycle = 1
            snap, _ = d.probe_target(TCFG, cfg, T0)
        os.unlink(d.history_path)
        self.assertEqual(len(snap["history"]), 6)
        self.assertEqual(snap["history"][0]["rtt_avg_ms"], 6.0)
        self.assertEqual(snap["history"][-1]["t"], T0)
        self.assertNotIn(999.0, [e["rtt_avg_ms"] for e in snap["history"]])
        self.assertNotIn(998.0, [e["rtt_avg_ms"] for e in snap["history"]])
        self.assertEqual(snap["protocol"], "icmp")
        self.assertIsNone(snap["port"])

    def test_restart_after_rotation_reads_both_generations(self):
        # A restart just after history.jsonl rotated to .1
        # came back with an empty chart.
        import json, tempfile
        d = _daemon_t0()
        tmp = tempfile.mkdtemp()
        path = os.path.join(tmp, "history.jsonl")
        def row(minute, ms):
            return json.dumps({"t": "2026-10-16T07:%02d:00+00:00" % minute,
                "targets": {"h": {"state": "ok", "rtt_avg_ms": ms,
                                  "loss_pct": 0.0,
                                  "k": "%s||" % TCFG["host"]}}}) + "\n"
        with open(path + ".1", "w") as fh:
            for i in range(4):
                fh.write(row(40 + i, 10.0 + i))
        with open(path, "w") as fh:
            fh.write(row(50, 20.0))
        d.history_path = path
        cfg = pw.normalize_config({})
        with _Scripted(_good):
            d.cycle = 1
            snap, _ = d.probe_target(TCFG, cfg, T0)
        ms = [e["rtt_avg_ms"] for e in snap["history"][:-1]]
        self.assertEqual(ms, [10.0, 11.0, 12.0, 13.0, 20.0])


if __name__ == "__main__":
    unittest.main()
