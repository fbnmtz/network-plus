"""The Settings draft keeps only entries the daemon keeps, so Edit and
Remove always act on the intended row. The Panel tests extract the
real functions from the shipped QML and run them under Node.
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
  // The id derivation over RAW positions is unchanged.
  results.skipIds = daemonTargetIds(
    [null, { name: "Good", host: "1.1.1.1" }]);
  // The null row leaves the working set entirely.
  const nz1 = normalizeConfig(
    { targets: [null, { name: "Good", host: "1.1.1.1" }] });
  results.keptNull = nz1.targets.map(t => [t.id, t.name]);
  // The skipped "dup" cannot shadow the monitored one.
  const nz2 = normalizeConfig({ targets: [
    { id: "dup", name: "Skipped" },
    { id: "dup", name: "Monitored", host: "1.1.1.1" }] });
  results.keptDup = nz2.targets.map(t => [t.id, t.name]);
  // The daemon's 10-entry cap applies to the draft too.
  const many = [];
  for (let i = 0; i < 11; i++)
    many.push({ name: "T" + i, host: "h" + i + ".test" });
  results.keptCap = normalizeConfig({ targets: many }).targets.length;
}
console.log(JSON.stringify(results));
"""


@unittest.skipUnless(NODE_AVAILABLE, "node not available")
class TestPanelKeptSet(unittest.TestCase):
    """The draft's working set IS the daemon's kept set."""

    @classmethod
    def setUpClass(cls):
        script = Path(tempfile.mkdtemp()) / "panel_r10.js"
        script.write_text(PANEL_JS)
        out = subprocess.run(
            ["node", str(script), str(PLUGIN)],
            capture_output=True, text=True, timeout=30)
        if out.returncode != 0:
            raise AssertionError("node harness failed: " + out.stderr)
        cls.r = json.loads(out.stdout)

    def test_raw_derivation_unchanged(self):
        self.assertEqual(self.r["skipIds"], ["", "good"])

    def test_null_row_leaves_working_set(self):
        self.assertEqual(self.r["keptNull"], [["good", "Good"]])
        daemon = pw.normalize_config(
            {"targets": [{"name": "Good", "host": "1.1.1.1"}]})
        self.assertEqual([t["id"] for t in daemon["targets"]],
                         ["good"])

    def test_skipped_duplicate_cannot_shadow(self):
        self.assertEqual(self.r["keptDup"], [["dup", "Monitored"]])
        daemon = pw.normalize_config({"targets": [
            {"id": "dup", "name": "Skipped"},
            {"id": "dup", "name": "Monitored", "host": "1.1.1.1"}]})
        self.assertEqual(
            [(t["id"], t["name"]) for t in daemon["targets"]],
            [("dup", "Monitored")])

    def test_cap_applies_to_draft(self):
        self.assertEqual(self.r["keptCap"], 10)


if __name__ == "__main__":
    unittest.main()
