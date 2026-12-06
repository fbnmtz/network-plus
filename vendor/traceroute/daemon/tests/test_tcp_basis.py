"""A slow handshake with partial replies is judged on latency, the
reason names both, and the panel shows the RTT ruler exactly when
the structured tcp_basis says latency decided it.
"""

import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))

import pathwatchd as pw

from test_config_contract import make_cfg, make_endpoint, make_tcfg

PLUGIN = Path(__file__).resolve().parents[2]
NODE_AVAILABLE = shutil.which("node") is not None


def _tracker_with_route():
    tracker = pw.TargetTracker(120)
    tracker.route = [{"ttl": 1, "host": "203.0.113.1", "rtt_ms": 5.0}]
    tracker.route_stale = False
    return tracker


def _snap(tcp, n=3):
    tracker = _tracker_with_route()
    snap = None
    for _ in range(n):
        snap = pw.build_target_snapshot(
            make_tcfg(protocol="tcp", port=443),
            tracker, make_endpoint(), make_cfg(), False, tcp=tcp,
        )
    return snap


def _tcp(status="open", connect_ms=20.0, ok=3, attempts=3):
    return {"port": 443, "status": status,
            "connect_ms": connect_ms,
            "ok_count": ok, "attempts": attempts}


class TestTcpBasis(unittest.TestCase):
    """The basis names what determined severity."""

    def test_slow_and_partial_is_latency_plus_replies(self):
        snap = _snap(_tcp(connect_ms=300.0, ok=2))
        self.assertEqual(snap["state"], "crit")
        wh = snap["worst_hop"]
        self.assertEqual(wh["metric"], "tcp")
        self.assertEqual(wh["tcp_basis"], "latency+replies")
        self.assertEqual(wh["reason"],
                         "tcp/443 slow 300 ms · 2/3 replies")

    def test_fast_partial_is_replies(self):
        snap = _snap(_tcp(connect_ms=20.0, ok=2))
        self.assertEqual(snap["state"], "warn")
        wh = snap["worst_hop"]
        self.assertEqual(wh["tcp_basis"], "replies")
        self.assertEqual(wh["reason"], "tcp/443 open · 2/3 replies")

    def test_slow_full_replies_is_latency(self):
        snap = _snap(_tcp(connect_ms=300.0, ok=3))
        self.assertEqual(snap["state"], "crit")
        wh = snap["worst_hop"]
        self.assertEqual(wh["tcp_basis"], "latency")
        self.assertEqual(wh["reason"], "tcp/443 slow 300 ms")

    def test_refused_is_availability(self):
        snap = _snap(_tcp(status="refused", connect_ms=None, ok=0))
        wh = snap["worst_hop"]
        self.assertEqual(wh["metric"], "tcp")
        self.assertEqual(wh["tcp_basis"], "availability")
        self.assertEqual(wh["reason"], "tcp/443 refused")


PANEL_JS = r"""
const fs = require("fs");
function extract(path, names) {
  const src = fs.readFileSync(path, "utf8");
  const out = {};
  for (const name of names) {
    const re = new RegExp("function " + name + "\\s*\\(");
    const m = re.exec(src);
    if (!m) throw new Error("not found: " + name + " in " + path);
    let i = src.indexOf("{", m.index), depth = 0, j = i;
    for (; j < src.length; j++) {
      if (src[j] === "{") depth++;
      else if (src[j] === "}") { depth--; if (!depth) break; }
    }
    out[name] = src.slice(m.index, j + 1);
  }
  return out;
}
const plugin = process.argv[2];
const P = extract(plugin + "/TracerouteView.qml",
  ["slugifyId", "daemonTargetIds", "effectiveThresholds",
   "incidentCaption"]);
const root = {};
const sandbox = { root, pathService: null };
const results = {};
with (sandbox) {
  eval(Object.values(P).join("\n"));
  root.effectiveThresholds = effectiveThresholds;
  const TH = { segment_warn_ms: 25, segment_crit_ms: 100,
               loss_warn_pct: 5, loss_crit_pct: 10,
               endpoint_warn_ms: 100, endpoint_crit_ms: 250 };
  const cap = (wh) => incidentCaption({
    state: "crit", thresholds_used: TH, worst_hop: wh,
    endpoint: { error: null } });
  const base = { kind: "endpoint", ttl: null, host: "svc.test" };
  // Reason and basis disagree: basis wins.
  results.combined = cap({ ...base, metric: "tcp",
    tcp_basis: "latency+replies",
    reason: "tcp/443 open · 2/3 replies" });
  results.replies = cap({ ...base, metric: "tcp",
    tcp_basis: "replies", reason: "tcp/443 open · 2/3 replies" });
  results.availability = cap({ ...base, metric: "tcp",
    tcp_basis: "availability", reason: "tcp/443 refused" });
  // Legacy snapshots (no basis): the reason-form fallback.
  results.legacySlow = cap({ ...base, metric: "tcp",
    reason: "tcp/443 slow 300 ms" });
  results.legacyRefused = cap({ ...base, metric: "tcp",
    reason: "tcp/443 refused" });
}
console.log(JSON.stringify(results));
"""

RTT_RULER = "Endpoint thresholds — warn ≥ 100 ms · crit ≥ 250 ms"


@unittest.skipUnless(NODE_AVAILABLE, "node not available")
class TestCaptionBasis(unittest.TestCase):
    """The basis, not the reason text, decides."""

    @classmethod
    def setUpClass(cls):
        script = Path(tempfile.mkdtemp()) / "panel_r12.js"
        script.write_text(PANEL_JS)
        out = subprocess.run(
            ["node", str(script), str(PLUGIN)],
            capture_output=True, text=True, timeout=30)
        if out.returncode != 0:
            raise AssertionError("node harness failed: " + out.stderr)
        cls.r = json.loads(out.stdout)

    def test_combined_keeps_ruler_via_basis(self):
        self.assertEqual(self.r["combined"], RTT_RULER)

    def test_replies_and_availability_have_no_ruler(self):
        self.assertEqual(self.r["replies"], "")
        self.assertEqual(self.r["availability"], "")

    def test_legacy_reason_fallback(self):
        self.assertEqual(self.r["legacySlow"], RTT_RULER)
        self.assertEqual(self.r["legacyRefused"], "")


if __name__ == "__main__":
    unittest.main()
