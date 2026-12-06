"""A tracker replaced mid-cycle is still stamped for suspend expiry,
and the panel replaces array-valued config sections with objects.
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

A = "203.0.113.1"
B = "198.51.100.9"
TCFG = {"id": "h", "name": "h", "host": "host.test", "enabled": True}
T0 = "2026-10-16T08:00:00+00:00"
T1 = "2026-10-17T08:00:00+00:00"  # 24 h later
PLUGIN = Path(__file__).resolve().parents[2]
NODE_AVAILABLE = shutil.which("node") is not None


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
    def __init__(self, answers):
        self.answers = iter(answers)
        self.trace_calls = []

    def __enter__(self):
        self._saved = (pw.resolve_ip, pw.probe_tracepath, pw.probe_ping,
                       pw.TargetTracker.ensure_names)
        pw.resolve_ip = lambda host: next(self.answers)
        pw.probe_tracepath = self._trace
        pw.probe_ping = _ping_ok
        pw.TargetTracker.ensure_names = lambda self_, ips: None
        return self

    def _trace(self, dest, max_ttl):
        self.trace_calls.append(dest)
        return ([{"ttl": 1, "host": "192.168.10.1", "rtt_ms": 1.0},
                 {"ttl": 2, "host": dest, "rtt_ms": 6.0}], True)

    def __exit__(self, *exc):
        (pw.resolve_ip, pw.probe_tracepath, pw.probe_ping,
         pw.TargetTracker.ensure_names) = self._saved
        return False


class TestRepointThenSleep(unittest.TestCase):
    """Expiry must fire on the replacement tracker."""

    def test_repointed_tracker_still_expires_after_gap(self):
        d = _daemon_t0()
        cfg = pw.normalize_config({})
        cfg["tracepath_every_cycles"] = 5
        cfg["cycle_seconds"] = 60
        with _Probes([A, B, B]) as probes:
            d.cycle = 1
            d.probe_target(TCFG, cfg, T0)          # establishes A
            d.cycle = 2
            snap, _ = d.probe_target(TCFG, cfg, T0)  # repoints to B
            self.assertEqual(snap["endpoint_ip"], B)
            traces_before = len(probes.trace_calls)
            # The machine sleeps 24 h; B is unchanged and healthy.
            d.cycle = 3
            snap, events = d.probe_target(TCFG, cfg, T1)
            kinds = [k for k, _detail, _tid in events]
            self.assertIn("evidence_expired", kinds)
            self.assertGreater(len(probes.trace_calls), traces_before)
            self.assertNotEqual(snap["state"], "ok")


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
  ["slugifyId", "daemonTargetIds", "defaultTargets",
   "defaultConfig", "normalizeConfig"]);
const results = {};
eval(Object.values(P).join("\n"));
const cfg = normalizeConfig({ thresholds: [], listMetrics: [],
  bar: [], targets: [] });
results.thrIsArray = Array.isArray(cfg.thresholds);
results.thrSegWarn = cfg.thresholds.segment_warn_ms;
cfg.thresholds.segment_warn_ms = 30;
const round = JSON.parse(JSON.stringify(cfg));
results.roundTripSegWarn = round.thresholds.segment_warn_ms;
results.metricsIsArray = Array.isArray(cfg.listMetrics);
results.barIsArray = Array.isArray(cfg.bar);
// Control: a real object section keeps user values.
const cfg2 = normalizeConfig({ thresholds: { segment_warn_ms: 42 },
  targets: [] });
results.controlSegWarn = cfg2.thresholds.segment_warn_ms;
console.log(JSON.stringify(results));
"""


@unittest.skipUnless(NODE_AVAILABLE, "node not available")
class TestArraySections(unittest.TestCase):
    """Array sections become plain objects; edits survive."""

    @classmethod
    def setUpClass(cls):
        script = Path(tempfile.mkdtemp()) / "panel_r15.js"
        script.write_text(PANEL_JS)
        out = subprocess.run(
            ["node", str(script), str(PLUGIN)],
            capture_output=True, text=True, timeout=30)
        if out.returncode != 0:
            raise AssertionError("node harness failed: " + out.stderr)
        cls.r = json.loads(out.stdout)

    def test_array_sections_replaced_with_objects(self):
        self.assertFalse(self.r["thrIsArray"])
        self.assertFalse(self.r["metricsIsArray"])
        self.assertFalse(self.r["barIsArray"])
        self.assertEqual(self.r["thrSegWarn"], 25)

    def test_edit_survives_json_round_trip(self):
        self.assertEqual(self.r["roundTripSegWarn"], 30)

    def test_object_section_control(self):
        self.assertEqual(self.r["controlSegWarn"], 42)


if __name__ == "__main__":
    unittest.main()
