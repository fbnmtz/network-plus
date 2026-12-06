"""No Tier 0 probing until a hostname has resolved, and panel/daemon
id parity for entries the daemon skips (non-objects, hostless
entries, entries past the first ten).
"""

import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))

import pathwatchd as pw

PLUGIN = Path(__file__).resolve().parents[2]
A = "203.0.113.10"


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


TCFG = {"id": "h", "name": "h", "host": "host.test", "enabled": True}


class TestUnboundWindow(unittest.TestCase):
    """No numeric destination -> no Tier 0 probing, honest
    unknown, and clean adoption when resolution first succeeds."""

    def _cfg(self):
        cfg = pw.normalize_config({})
        cfg["tracepath_every_cycles"] = 5
        return cfg

    def test_unresolved_cycles_probe_nothing(self):
        d = _daemon_t0()
        cfg = self._cfg()
        with _ProbePatch([None, None, A, A]) as probes:
            snaps = []
            for cyc in (1, 2, 3, 4):
                d.cycle = cyc
                snap, _events = d.probe_target(TCFG, cfg, None)
                snaps.append(snap)
            # Cycles 1-2: nothing probed, nothing claimed.
            self.assertEqual(snaps[0]["state"], "unknown")
            self.assertEqual(snaps[1]["state"], "unknown")
            self.assertIsNone(snaps[0]["endpoint_ip"])
            # Cycle 3 establishes the address and measures IT —
            # the only trace of the sequence (cycle 4 reuses the
            # cached route inside the discovery cadence).
            self.assertEqual(probes.trace_calls, [A])
            self.assertEqual(probes.ping_calls, [A, A])
            self.assertEqual(snaps[2]["endpoint_ip"], A)
            self.assertEqual(snaps[2]["hops"][-1]["host"], A)
            # Leaving unknown for ok takes two confirmations
            # (the damper's standing rule), so ok publishes on
            # the second measured cycle.
            self.assertEqual(snaps[3]["state"], "ok")


def _hop(ttl, host, recv, rtt=None):
    return {"ttl": ttl, "host": host, "hosts": [host], "sent": 10,
            "recv": recv, "loss_pct": 0.0 if recv else 100.0,
            "rtt_last_ms": rtt, "rtt_avg_ms": rtt, "rtt_best_ms": rtt,
            "rtt_worst_ms": rtt, "jitter_ms": None}


class _Patch:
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


class TestTrippyEstablishes(unittest.TestCase):
    """With resolution failing, a validated
    report establishes the destination quietly — a first
    establishment, not a classified move."""

    def test_report_adopts_when_unresolved(self):
        d = pw.Daemon.__new__(pw.Daemon)
        d.dir = tempfile.mkdtemp()
        d.cycle = 1
        d.trackers = {}
        d.trippy = {"present": True, "path": "/trip",
                    "status": "ready", "caps_ok": True,
                    "version": "0.13.0", "error": None,
                    "protocols": {"default": True, "tcp": True}}
        d._trippy_dirty = False
        d._trippy_identity = None
        d._trippy_smoke_due = 0
        d.trippy_ready = lambda proto: True
        report = {"target_ip": A,
                  "hops": [_hop(1, "10.0.0.1", 10, 1.0),
                           _hop(2, A, 10, 6.0)]}
        pings = []

        def ping(dest, count, timeout):
            pings.append(dest)
            return _ping_ok(dest, count, timeout)

        saved_names = pw.TargetTracker.ensure_names
        pw.TargetTracker.ensure_names = lambda self_, ips: None
        try:
            with _Patch(probe_trippy=lambda *a, **k: (report, None),
                        resolve_ip=lambda host: None,
                        probe_ping=ping,
                        probe_tracepath=lambda *a, **k: ([], False)):
                snap, events = d.probe_target(
                    TCFG, pw.normalize_config({}),
                    "2026-10-16T00:00:00+00:00")
        finally:
            pw.TargetTracker.ensure_names = saved_names
        self.assertEqual(snap["endpoint_ip"], A)
        self.assertEqual(snap["engine"], "tier1")
        self.assertEqual(pings, [A])
        self.assertNotIn("endpoint_change",
                         [k for (k, _det, _t) in events])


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
  ["slugifyId", "daemonTargetIds", "defaultConfig",
   "defaultTargets", "normalizeConfig", "clone"]);
const root = { config: { sentinel: true }, configLoaded: false };
const sandbox = { root };
const results = {};
with (sandbox) {
  eval(Object.values(P).join("\n"));
  results.skipIds = daemonTargetIds(
    [null, { name: "Good", host: "1.1.1.1" }]);
  results.dupIds = daemonTargetIds(
    [{ name: "Dup" }, { name: "Dup", host: "1.1.1.1" }]);
  const many = [];
  for (let i = 0; i < 11; i++)
    many.push({ name: "T" + i, host: "h" + i + ".test" });
  results.capIds = daemonTargetIds(many);
  const nz = normalizeConfig(
    { targets: [null, { name: "Good", host: "1.1.1.1" }] });
  // The draft holds kept entries only, so
  // the Good target is targets[0].
  results.normKeptLength = nz.targets.length;
  results.normKeptId = nz.targets[0].id;
}
console.log(JSON.stringify(results));
"""


@unittest.skipUnless(NODE_AVAILABLE, "node not available")
class TestPanelSkippedEntries(unittest.TestCase):
    """The panel mirrors the daemon's skip-then-derive."""

    @classmethod
    def setUpClass(cls):
        script = Path(tempfile.mkdtemp()) / "panel_r9.js"
        script.write_text(PANEL_JS)
        out = subprocess.run(
            ["node", str(script), str(PLUGIN)],
            capture_output=True, text=True, timeout=30)
        if out.returncode != 0:
            raise AssertionError("node harness failed: " + out.stderr)
        cls.r = json.loads(out.stdout)

    def test_null_entry_is_skipped_not_fatal(self):
        self.assertEqual(self.r["skipIds"], ["", "good"])
        daemon = pw.normalize_config(
            {"targets": [{"name": "Good", "host": "1.1.1.1"}]})
        self.assertEqual([t["id"] for t in daemon["targets"]],
                         ["good"])

    def test_hostless_entry_consumes_no_slug(self):
        self.assertEqual(self.r["dupIds"], ["", "dup"])
        daemon = pw.normalize_config(
            {"targets": [{"name": "Dup", "host": "1.1.1.1"}]})
        self.assertEqual(daemon["targets"][0]["id"], "dup")

    def test_cap_matches_daemon(self):
        ids = self.r["capIds"]
        self.assertEqual(len(ids), 11)
        self.assertEqual(ids[10], "")
        self.assertTrue(all(ids[i] for i in range(10)))

    def test_normalize_keeps_only_daemon_targets(self):
        # The draft's working set
        # is the daemon's kept set — the null row is gone and
        # the kept target carries its daemon id.
        self.assertEqual(self.r["normKeptLength"], 1)
        self.assertEqual(self.r["normKeptId"], "good")


if __name__ == "__main__":
    unittest.main()
