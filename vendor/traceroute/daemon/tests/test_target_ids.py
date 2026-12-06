"""Panel target ids match the daemon's, unparseable or non-object
config roots never overwrite the last valid config, verdicts use
the thresholds the daemon classified with, and a DNS change
updates the destination address.
"""
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import pathwatchd as pw

PANEL_QML = os.path.join(
    os.path.dirname(__file__), "..", "..", "TracerouteView.qml")

DEFAULT_IDS = ["gateway", "cloudflare", "google", "quad9"]
CUSTOM = {"targets": [{"id": "mine", "name": "Mine", "host": "192.0.2.55"}]}


def _write(text):
    fh = tempfile.NamedTemporaryFile(
        "w", suffix=".json", delete=False)
    fh.write(text)
    fh.close()
    return fh.name


class TestConfigRootValidation(unittest.TestCase):
    def test_non_dict_roots_are_broken_config(self):
        for payload in ("null", "[]", '"oops"', "42", "true"):
            path = _write(payload)
            try:
                cfg, ok = pw.load_config(path)
            finally:
                os.unlink(path)
            self.assertFalse(ok, payload)
            self.assertEqual([t["id"] for t in cfg["targets"]],
                             DEFAULT_IDS, payload)

    def test_dict_roots_still_load(self):
        for payload, ids in (
                (json.dumps(CUSTOM), ["mine"]),
                ("{}", DEFAULT_IDS),
                (json.dumps({"targets": []}), [])):
            path = _write(payload)
            try:
                cfg, ok = pw.load_config(path)
            finally:
                os.unlink(path)
            self.assertTrue(ok, payload)
            self.assertEqual([t["id"] for t in cfg["targets"]], ids,
                             payload)

    def test_load_cfg_keeps_last_valid_on_invalid_root(self):
        daemon = pw.Daemon.__new__(pw.Daemon)
        daemon._last_cfg = pw.normalize_config(CUSTOM)
        daemon.config_path = _write("null")
        try:
            cfg, ok = daemon.load_cfg()
        finally:
            os.unlink(daemon.config_path)
        self.assertFalse(ok)
        self.assertEqual([t["id"] for t in cfg["targets"]], ["mine"])
        self.assertEqual(
            [t["id"] for t in daemon._last_cfg["targets"]], ["mine"])


A, B = "203.0.113.10", "203.0.113.20"
GW = "192.168.1.1"


def _hops_to(ip):
    return ([{"ttl": 1, "host": GW, "rtt_ms": 1.0},
             {"ttl": 2, "host": ip, "rtt_ms": 5.0}], True)


def _endpoint():
    return {"reachable": True, "rtt_avg_ms": 5.0, "rtt_min_ms": 4.0,
            "rtt_max_ms": 6.0, "loss_pct": 0.0, "jitter_ms": 0.5,
            "error": None, "sent": 10, "received": 10}


class TestEndpointReResolution(unittest.TestCase):
    def _daemon(self):
        td = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, td, True)
        return pw.Daemon(td)

    def _cfg(self, **over):
        raw = {"tracepath_every_cycles": 1,
               "targets": [{"id": "ex", "name": "Ex",
                            "host": "example.test", "enabled": True}]}
        raw.update(over)
        return pw.normalize_config(raw)

    def test_dns_change_is_followed(self):
        daemon = self._daemon()
        cfg = self._cfg()
        calls = []

        def fake_resolve(host):
            calls.append(host)
            return A if len(calls) == 1 else B

        with mock.patch.object(pw, "resolve_ip",
                               side_effect=fake_resolve), \
             mock.patch.object(
                 pw, "probe_tracepath",
                 side_effect=[_hops_to(A), _hops_to(B)]), \
             mock.patch.object(pw, "probe_ping",
                               return_value=_endpoint()), \
             mock.patch.object(pw.Daemon, "trippy_ready",
                               lambda self, proto: False):
            daemon.probe_target(cfg["targets"][0], cfg, pw.now_iso())
            daemon.probe_target(cfg["targets"][0], cfg, pw.now_iso())
            snap, _ = daemon.probe_target(
                cfg["targets"][0], cfg, pw.now_iso())
        self.assertGreaterEqual(len(calls), 3)
        last = [h["host"] for h in snap["hops"] if h["host"]][-1]
        self.assertEqual(last, B)
        self.assertEqual(snap["endpoint_ip"], B)

    def test_failed_reresolution_keeps_last_known(self):
        daemon = self._daemon()
        cfg = self._cfg()
        answers = iter([A, None, None])
        with mock.patch.object(
                pw, "resolve_ip",
                side_effect=lambda host: next(answers)), \
             mock.patch.object(
                 pw, "probe_tracepath",
                 side_effect=[_hops_to(A), _hops_to(B)]), \
             mock.patch.object(pw, "probe_ping",
                               return_value=_endpoint()), \
             mock.patch.object(pw.Daemon, "trippy_ready",
                               lambda self, proto: False):
            for _ in range(3):
                snap, _ = daemon.probe_target(
                    cfg["targets"][0], cfg, pw.now_iso())
        self.assertEqual(snap["endpoint_ip"], A)


class TestThresholdsUsed(unittest.TestCase):
    def _snap(self, tcfg_raw):
        td = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, td, True)
        daemon = pw.Daemon(td)
        cfg = pw.normalize_config({"targets": [tcfg_raw]})
        with mock.patch.object(
                pw, "probe_tracepath", return_value=_hops_to(B)), \
             mock.patch.object(pw, "probe_ping",
                               return_value=_endpoint()), \
             mock.patch.object(pw.Daemon, "trippy_ready",
                               lambda self, proto: False):
            snap, _ = daemon.probe_target(
                cfg["targets"][0], cfg, pw.now_iso())
        return snap

    def test_stamp_carries_global_thresholds(self):
        snap = self._snap({"id": "ex", "name": "Ex", "host": "192.0.2.1"})
        self.assertEqual(snap["thresholds_used"], {
            "segment_warn_ms": 25.0, "segment_crit_ms": 100.0,
            "loss_warn_pct": 5.0, "loss_crit_pct": 10.0,
            "endpoint_warn_ms": 100.0, "endpoint_crit_ms": 250.0})

    def test_stamp_carries_effective_endpoint_override(self):
        snap = self._snap({
            "id": "ex", "name": "Ex", "host": "192.0.2.1",
            "thresholds": {"warn_ms": 300, "crit_ms": 600}})
        tu = snap["thresholds_used"]
        self.assertEqual(tu["endpoint_warn_ms"], 300.0)
        self.assertEqual(tu["endpoint_crit_ms"], 600.0)
        self.assertEqual(tu["segment_warn_ms"], 25.0)


def _extract(src, name):
    start = src.index("function %s(" % name)
    end = src.index("\n  }", start) + len("\n  }")
    return src[start:end]


@unittest.skipUnless(shutil.which("node"),
                     "node not available for Panel.qml extraction")
class TestPanelTargetIds(unittest.TestCase):
    """The ids the panel derives for its draft must equal the ids
    the daemon generates for the same raw targets — that parity is
    what this checks."""

    CASES = {
        "idless": [{"name": "First", "host": "one.test"},
                   {"name": "Second", "host": "two.test"}],
        "emptyIds": [{"id": "", "name": "Web", "host": "web.test"},
                     {"id": "", "name": "Mail", "host": "mail.test"}],
        "nameCollision": [{"name": "Dup", "host": "a.test"},
                          {"name": "Dup", "host": "b.test"}],
        "explicit": [{"id": "x", "name": "X", "host": "h.test"}],
        "explicitDup": [{"id": "x", "name": "A", "host": "a.test"},
                        {"id": "x", "name": "B", "host": "b.test"}],
        "hostFallback": [{"host": "only-host.test"}],
    }

    def _panel_ids(self):
        with open(PANEL_QML) as fh:
            src = fh.read()
        chunks = [_extract(src, n) for n in (
            "defaultConfig", "defaultTargets", "slugifyId",
            "daemonTargetIds", "normalizeConfig")]
        script = "\n".join(chunks) + """
var cases = %s;
var out = {};
for (var k in cases) {
  var cfg = normalizeConfig(JSON.parse(JSON.stringify(
    {targets: cases[k]})));
  out[k] = cfg.targets.map(function(t) { return t.id });
}
console.log(JSON.stringify(out));
""" % json.dumps(self.CASES)
        proc = subprocess.run(
            ["node", "-e", script], capture_output=True, text=True,
            timeout=30)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        return json.loads(proc.stdout)

    def test_panel_ids_match_daemon_ids(self):
        panel = self._panel_ids()
        for name, targets in self.CASES.items():
            daemon_cfg = pw.normalize_config({"targets": targets})
            daemon_ids = [t["id"] for t in daemon_cfg["targets"]]
            self.assertEqual(panel[name], daemon_ids, name)

    def test_edit_opens_the_clicked_target(self):
        repo_root = os.path.abspath(os.path.join(
            os.path.dirname(__file__), "..", "..", "..", ".."))
        cfg_js = os.path.join(repo_root, "model", "TracerouteConfig.js")
        tab_qml = os.path.join(repo_root, "qml", "TracerouteSettingsTab.qml")
        with open(cfg_js) as fh:
            cfg_src = fh.read().replace(".pragma library", "")
        with open(tab_qml) as fh:
            tab_src = fh.read()
        chunks = [cfg_src, _extract(tab_src, "openTargetEdit")]
        script = """
var TrCfg = {};
var root = {
  draftConfig: null, confirmingRemoveId: "",
  selectedTargetId: "", editingNew: null, editTarget: null,
  editAdvanced: false, editingPath: false, hostError: "",
  ensureDraft: function() {}, scrollToTopRequested: function() {}
};
with (root) {
  eval(%s);
  TrCfg.clone = clone;
  draftConfig = normalizeConfig({targets: [
    {name: "First", host: "one.test", enabled: true},
    {name: "Second", host: "two.test", enabled: true}]});
  openTargetEdit(draftConfig.targets[0].id);
  console.log(JSON.stringify({
    name: root.editTarget.name, editingNew: root.editingNew,
    editingPath: root.editingPath}));
}
""" % json.dumps("\n".join(chunks))
        proc = subprocess.run(
            ["node", "-e", script], capture_output=True, text=True,
            timeout=30)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        out = json.loads(proc.stdout)
        self.assertEqual(out["name"], "First")
        self.assertFalse(out["editingNew"])
        self.assertTrue(out["editingPath"])


@unittest.skipUnless(shutil.which("node"),
                     "node not available for Panel.qml extraction")
class TestPanelThresholdsUsed(unittest.TestCase):
    def test_snapshot_stamp_wins_over_live_config(self):
        with open(PANEL_QML) as fh:
            src = fh.read()
        chunks = [_extract(src, n) for n in (
            "slugifyId", "daemonTargetIds", "effectiveThresholds")]
        script = """
var root = { pathService: {
  configLoaded: true,
  config: {
    thresholds: { segment_warn_ms: 25, segment_crit_ms: 100,
                  loss_warn_pct: 5, loss_crit_pct: 10,
                  endpoint_warn_ms: 500, endpoint_crit_ms: 1000 },
    targets: [{ id: "cloudflare", host: "1.1.1.1" }]
  } } };
with (root) {
  eval(%s);
  var stamped = effectiveThresholds({ id: "cloudflare",
    thresholds_used: { endpoint_warn_ms: 100,
                       endpoint_crit_ms: 250 } });
  var fallback = effectiveThresholds({ id: "cloudflare" });
  console.log(JSON.stringify({stamped: stamped, fallback: fallback}));
}
""" % json.dumps("\n".join(chunks))
        proc = subprocess.run(
            ["node", "-e", script], capture_output=True, text=True,
            timeout=30)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        out = json.loads(proc.stdout)
        self.assertEqual(out["stamped"], {"warn": 100, "crit": 250})
        self.assertEqual(out["fallback"], {"warn": 500, "crit": 1000})


if __name__ == "__main__":
    unittest.main()
