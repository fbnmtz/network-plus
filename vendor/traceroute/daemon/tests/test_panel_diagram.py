"""The path diagram matches the destination by address-set membership,
and the verdict caption shows a threshold ruler only when that ruler
judged the incident. The Panel tests run the shipped QML functions
under Node.
"""

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import pathwatchd as pw  # noqa: F401  (suite import consistency)

PLUGIN = Path(__file__).resolve().parents[2]

NODE_AVAILABLE = shutil.which("node") is not None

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
   "incidentCaption", "stairNodes"]);
const root = {};
const detailPage = { t: null };
// stairNodes labels hops through PwLabels.js; load the real
// library with its QML pragma stripped.
const PwLabels = new Function(
  fs.readFileSync(plugin + "/PwLabels.js", "utf8")
    .replace(/^\.pragma library\s*$/m, "") + "\nreturn { router };")();
const sandbox = { root, detailPage, pathService: null, PwLabels };
const results = {};
with (sandbox) {
  eval(Object.values(P).join("\n"));
  root.effectiveThresholds = effectiveThresholds;
  root.incidentCaption = incidentCaption;

  // The endpoint is the SECOND address of the final hop.
  detailPage.t = {
    host: "quad9.test", endpoint_ip: "9.9.9.9", state: "ok",
    route: { reached: true },
    endpoint: { name: null, rtt_avg_ms: 6.0 },
    hops: [
      { ttl: 1, host: "192.168.10.1", hosts: ["192.168.10.1"],
        responded: true, name: null, rtt_avg_ms: 1.0, state: "ok" },
      { ttl: 2, host: "1.1.1.1", hosts: ["9.9.9.9", "1.1.1.1"],
        responded: true, name: null, rtt_avg_ms: 6.0, state: "ok" }] };
  const ecmp = stairNodes();
  results.ecmpKinds = ecmp.map(n => n.kind);
  results.ecmpDstIp = ecmp[ecmp.length - 1].ip;

  // Never reached — the appended, separately
  // measured destination node is correct and stays.
  detailPage.t = {
    host: "quad9.test", endpoint_ip: "9.9.9.9", state: "crit",
    route: { reached: false },
    endpoint: { name: null, rtt_avg_ms: null },
    hops: [
      { ttl: 1, host: "192.168.10.1", hosts: ["192.168.10.1"],
        responded: true, name: null, rtt_avg_ms: 1.0, state: "ok" },
      { ttl: 2, host: "1.1.1.1", hosts: ["1.1.1.1"],
        responded: true, name: null, rtt_avg_ms: 6.0, state: "ok" }] };
  const unreached = stairNodes();
  results.unreachedKinds = unreached.map(n => n.kind);
  results.unreachedDstIp = unreached[unreached.length - 1].ip;

  // Caption cases.
  const TH = { segment_warn_ms: 25, segment_crit_ms: 100,
               loss_warn_pct: 5, loss_crit_pct: 10,
               endpoint_warn_ms: 100, endpoint_crit_ms: 250 };
  const cap = (metric, reason, kind) => incidentCaption({
    state: "crit", thresholds_used: TH,
    worst_hop: { kind: kind || "endpoint", metric, reason,
                 ttl: null, host: "svc.test" },
    endpoint: { error: null } });
  results.capTcpRefused = cap("tcp", "tcp/443 refused");
  results.capTcpPartial = cap("tcp", "tcp/443 open · 2/3 replies");
  results.capTcpSlow = cap("tcp", "tcp/443 slow 300 ms");
  results.capNone = cap("none", "unreachable");
  results.capLoss = cap("loss", "loss 12%");
  results.capRtt = cap("rtt", "rtt 300 ms");
}
console.log(JSON.stringify(results));
"""

RTT_RULER = "Endpoint thresholds — warn ≥ 100 ms · crit ≥ 250 ms"
LOSS_RULER = "Loss thresholds — warn ≥ 5% · crit ≥ 10%"


@unittest.skipUnless(NODE_AVAILABLE, "node not available")
class TestPanelDiagramMatch(unittest.TestCase):
    """The shipped QML functions under Node."""

    @classmethod
    def setUpClass(cls):
        script = Path(tempfile.mkdtemp()) / "panel_r11.js"
        script.write_text(PANEL_JS)
        out = subprocess.run(
            ["node", str(script), str(PLUGIN)],
            capture_output=True, text=True, timeout=30)
        if out.returncode != 0:
            raise AssertionError("node harness failed: " + out.stderr)
        cls.r = json.loads(out.stdout)

    def test_ecmp_destination_not_duplicated(self):
        # src + hop + dst — no invented fourth node, and the
        # destination node carries the destination's own IP.
        self.assertEqual(self.r["ecmpKinds"], ["src", "hop", "dst"])
        self.assertEqual(self.r["ecmpDstIp"], "9.9.9.9")

    def test_unreached_destination_still_appended(self):
        self.assertEqual(self.r["unreachedKinds"],
                         ["src", "hop", "hop", "dst"])
        self.assertIn("measured separately",
                      self.r["unreachedDstIp"])

    def test_tcp_availability_has_no_latency_ruler(self):
        self.assertEqual(self.r["capTcpRefused"], "")
        self.assertEqual(self.r["capTcpPartial"], "")

    def test_tcp_slow_keeps_latency_ruler(self):
        self.assertEqual(self.r["capTcpSlow"], RTT_RULER)

    def test_none_loss_rtt_captions(self):
        self.assertEqual(self.r["capNone"], "")
        self.assertEqual(self.r["capLoss"], LOSS_RULER)
        self.assertEqual(self.r["capRtt"], RTT_RULER)


if __name__ == "__main__":
    unittest.main()
