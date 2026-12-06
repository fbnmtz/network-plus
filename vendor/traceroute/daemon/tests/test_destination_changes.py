"""A DNS change moves the destination's evidence with its identity,
new paths get a real id at once, array-root configs are rejected,
and the panel's id registry has no prototype keys.

The Panel/Service tests extract the real functions from the
shipped QML and run them under Node.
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
# The repoint pair lives in different networks (different /16s);
# two addresses in one range are a pool, not a repoint.
A = "203.0.113.10"
B = "198.51.100.20"


def _daemon():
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
    """Context manager: swap the module probes for recorders."""

    def __init__(self, answers):
        self.answers = iter(answers)
        self.trace_calls = []
        self.ping_calls = []
        self.tcp_calls = []

    def __enter__(self):
        self._saved = (pw.resolve_ip, pw.probe_tracepath, pw.probe_ping,
                       pw.probe_tcp, pw.TargetTracker.ensure_names)
        pw.resolve_ip = lambda host: next(self.answers)
        pw.probe_tracepath = self._tracepath
        pw.probe_ping = self._ping
        pw.probe_tcp = self._tcp
        pw.TargetTracker.ensure_names = lambda self_, ips: None
        return self

    def _tracepath(self, dest, max_ttl):
        self.trace_calls.append(dest)
        return ([{"ttl": 1, "host": "192.168.10.1", "rtt_ms": 1.0},
                 {"ttl": 2, "host": dest, "rtt_ms": 6.0}], True)

    def _ping(self, dest, count, timeout):
        self.ping_calls.append(dest)
        return _ping_ok(dest, count, timeout)

    def _tcp(self, dest, port, timeout, attempts=3):
        self.tcp_calls.append(dest)
        return {"port": port, "status": "open", "connect_ms": 6.0,
                "ok_count": attempts, "attempts": attempts}

    def __exit__(self, *exc):
        (pw.resolve_ip, pw.probe_tracepath, pw.probe_ping, pw.probe_tcp,
         pw.TargetTracker.ensure_names) = self._saved
        return False


TCFG = {"id": "h", "name": "h", "host": "host.test", "enabled": True}


class TestDestinationChange(unittest.TestCase):
    """A DNS change expires the old destination's evidence and
    Tier 0 probes bind to the selected numeric destination."""

    def _cfg(self):
        cfg = pw.normalize_config({})
        cfg["tracepath_every_cycles"] = 5  # the default cadence
        return cfg

    def test_dns_change_expires_evidence_and_rediscovers(self):
        d = _daemon()
        cfg = self._cfg()
        with _ProbePatch([A, A, B]) as probes:
            snaps, all_events = [], []
            trackers = []
            for cyc in (1, 2, 3):
                d.cycle = cyc
                snap, events = d.probe_target(TCFG, cfg, None)
                snaps.append(snap)
                all_events.append(events)
                trackers.append(d.trackers["h"])
            s3 = snaps[-1]
            self.assertEqual(s3["endpoint_ip"], B)
            # An unseen address is a repoint: the tracker itself
            # was replaced (all destination evidence expired).
            self.assertIs(trackers[1], trackers[0])
            self.assertIsNot(trackers[2], trackers[0])
            # The route belongs to the CURRENT destination: the
            # flip forced a rediscovery in the same cycle.
            self.assertEqual(probes.trace_calls, [A, B])
            self.assertEqual(s3["hops"][-1]["host"], B)
            self.assertFalse(s3["route"]["stale"])
            # And the change was logged as an event.
            kinds = [k for ev in all_events for (k, _d, _t) in ev]
            self.assertIn("endpoint_change", kinds)
            kinds_c1 = [k for (k, _d, _t) in all_events[0]]
            self.assertNotIn("endpoint_change", kinds_c1)

    def test_tier0_probes_bound_to_numeric_destination(self):
        d = _daemon()
        cfg = self._cfg()
        tcfg = dict(TCFG, protocol="tcp", port=443)
        with _ProbePatch([A]) as probes:
            d.cycle = 1
            d.probe_target(tcfg, cfg, None)
            self.assertEqual(probes.trace_calls, [A])
            self.assertEqual(probes.ping_calls, [A])
            self.assertEqual(probes.tcp_calls, [A])

    def test_stable_dns_no_reset_no_extra_discovery(self):
        d = _daemon()
        cfg = self._cfg()
        with _ProbePatch([A, A, A]) as probes:
            tracker_first = None
            for cyc in (1, 2, 3):
                d.cycle = cyc
                _snap, events = d.probe_target(TCFG, cfg, None)
                if tracker_first is None:
                    tracker_first = d.trackers["h"]
                self.assertIs(d.trackers["h"], tracker_first)
                self.assertNotIn("endpoint_change",
                                 [k for (k, _d, _t) in events])
            # Exactly one discovery (cycle 1); the no-reset claim
            # is about the count, not the probe argument (binding
            # has its own test).
            self.assertEqual(len(probes.trace_calls), 1)

    def test_failed_reresolution_keeps_tracker_and_route(self):
        d = _daemon()
        cfg = self._cfg()
        with _ProbePatch([A, None]) as probes:
            d.cycle = 1
            d.probe_target(TCFG, cfg, None)
            tracker_first = d.trackers["h"]
            d.cycle = 2
            snap, events = d.probe_target(TCFG, cfg, None)
            self.assertIs(d.trackers["h"], tracker_first)
            self.assertEqual(snap["endpoint_ip"], A)
            self.assertNotIn("endpoint_change",
                             [k for (k, _d, _t) in events])

    def test_rotation_to_known_address_keeps_evidence(self):
        # Pool awareness: A -> B (unseen: full reset) -> A
        # (returning pool member: evidence stands, route rebinds).
        d = _daemon()
        cfg = self._cfg()
        with _ProbePatch([A, B, A]) as probes:
            trackers = []
            snap = None
            for cyc in (1, 2, 3):
                d.cycle = cyc
                snap, _events = d.probe_target(TCFG, cfg, None)
                trackers.append(d.trackers["h"])
            self.assertIsNot(trackers[1], trackers[0])   # B: reset
            self.assertIs(trackers[2], trackers[1])      # A: kept
            self.assertEqual(probes.trace_calls, [A, B, A])
            self.assertEqual(snap["endpoint_ip"], A)
            self.assertEqual(snap["hops"][-1]["host"], A)

    def test_same_network_unseen_address_is_pool(self):
        # An unseen address in a range the name has used is a
        # pool member: no tracker replacement, route rebinds.
        d = _daemon()
        cfg = self._cfg()
        near = "203.0.113.20"  # same /16 as A, never resolved before
        with _ProbePatch([A, near]) as probes:
            d.cycle = 1
            d.probe_target(TCFG, cfg, None)
            tracker_first = d.trackers["h"]
            d.cycle = 2
            snap, events = d.probe_target(TCFG, cfg, None)
            self.assertIs(d.trackers["h"], tracker_first)
            self.assertEqual(probes.trace_calls, [A, near])
            self.assertEqual(snap["endpoint_ip"], near)
            details = [det for (k, det, _t) in events
                       if k == "endpoint_change"]
            self.assertEqual(len(details), 1)
            self.assertIn("known address range", details[0])

    def test_large_pool_stops_resetting(self):
        # After _SEEN_IP_LIMIT distinct addresses the name is a
        # demonstrated pool: new members don't reset. The
        # march uses a fresh /16 each time so the range rule
        # cannot classify them as pool early.
        d = _daemon()
        cfg = self._cfg()
        answers = ["203.%d.113.10" % i for i in range(1, 18)]
        with _ProbePatch(answers) as probes:
            trackers = []
            for cyc in range(1, 18):
                d.cycle = cyc
                d.probe_target(TCFG, cfg, None)
                trackers.append(d.trackers["h"])
            self.assertIsNot(trackers[1], trackers[0])   # still resetting
            self.assertIs(trackers[16], trackers[15])    # pool: stopped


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
const S = extract(plugin + "/Service.qml", ["applyConfig"]);
const root = { config: { sentinel: true }, configLoaded: false };
const sandbox = { root };
const results = {};
with (sandbox) {
  eval(Object.values(P).join("\n") + "\n" + Object.values(S).join("\n"));
  // Prototype-name parity cases for the daemon side to compare.
  results.protoIds = daemonTargetIds([
    { id: "", name: "constructor", host: "h1" },
    { id: "", name: "constructor", host: "h2" },
    { id: "", name: "toString", host: "h3" },
    { id: "", name: "hasOwnProperty", host: "h4" }]);
  // The Save-path composition — existing targets carry ids
  // (normalizeConfig's assign-back), a new entry is pushed with a
  // blank id, then the handler recomputes ids and assigns back.
  const draft = [
    { id: "", name: "One", host: "one.test" },
    { id: "", name: "Two", host: "two.test" }];
  let ids0 = daemonTargetIds(draft);
  for (let i = 0; i < draft.length; i++) draft[i].id = ids0[i];
  draft.push({ id: "", name: "Three", host: "three.test" });
  let ids1 = daemonTargetIds(draft);
  for (let i = 0; i < draft.length; i++) draft[i].id = ids1[i];
  results.addedIds = draft.map(t => t.id);
  // The service guard and panel normalization vs an array root.
  applyConfig("[]");
  results.arrayLoaded = root.configLoaded;
  results.arrayConfigUntouched = root.config.sentinel === true;
  applyConfig("{\"targets\": []}");
  results.objectLoaded = root.configLoaded;
  const nz = normalizeConfig([]);
  results.normIsArray = Array.isArray(nz);
  results.normTargets = Array.isArray(nz.targets) ? nz.targets.length : -1;
  results.normRoundTrips = (JSON.parse(JSON.stringify(nz)).targets || []).length;
}
console.log(JSON.stringify(results));
"""


@unittest.skipUnless(NODE_AVAILABLE, "node not available")
class TestPanelIdParity(unittest.TestCase):
    """The shipped QML functions under Node."""

    @classmethod
    def setUpClass(cls):
        script = Path(tempfile.mkdtemp()) / "panel_r7.js"
        script.write_text(PANEL_JS)
        out = subprocess.run(
            ["node", str(script), str(PLUGIN)],
            capture_output=True, text=True, timeout=30)
        if out.returncode != 0:
            raise AssertionError("node harness failed: " + out.stderr)
        cls.r = json.loads(out.stdout)

    def test_prototype_names_match_daemon(self):
        panel_ids = self.r["protoIds"]
        daemon = pw.normalize_config({"targets": [
            {"name": "constructor", "host": "h1"},
            {"name": "constructor", "host": "h2"},
            {"name": "toString", "host": "h3"},
            {"name": "hasOwnProperty", "host": "h4"}]})
        daemon_ids = [t["id"] for t in daemon["targets"]]
        self.assertEqual(panel_ids, daemon_ids)
        self.assertEqual(panel_ids[0], "constructor")
        self.assertEqual(panel_ids[1], "constructor-2")

    def test_added_path_gets_real_id_at_insertion(self):
        ids = self.r["addedIds"]
        self.assertEqual(ids, ["one", "two", "three"])
        self.assertNotIn("", ids)
        # The remove rule (keep id !== clicked) now removes one.
        kept = [i for i in ids if i != "three"]
        self.assertEqual(kept, ["one", "two"])

    def test_array_root_rejected_by_service(self):
        self.assertFalse(self.r["arrayLoaded"])
        self.assertTrue(self.r["arrayConfigUntouched"])
        self.assertTrue(self.r["objectLoaded"])  # control: object ok

    def test_array_root_normalizes_to_object(self):
        self.assertFalse(self.r["normIsArray"])
        self.assertEqual(self.r["normTargets"], 4)
        self.assertEqual(self.r["normRoundTrips"], 4)

    def test_no_blank_id_insertion_remains(self):
        src = (PLUGIN / "TracerouteView.qml").read_text()
        self.assertNotIn('entry.id = ""', src)


if __name__ == "__main__":
    unittest.main()
