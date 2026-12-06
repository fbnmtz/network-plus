import QtQuick
import Quickshell
import Quickshell.Io

// Traceroute's brain (formerly Pathwatch). Loaded once at shell startup,
// independent of the bar widget, so probing continues with the panel closed.
// Supervises pathwatchd (daemon/pathwatchd.py) and republishes its state.json
// snapshot as QML properties; the embedded view is a thin reader of this service.
Item {
  id: root

  property var shell: null
  property var manifest: null
  // Privacy-first: monitoring stays OFF by default until explicitly enabled.
  property bool monitoringEnabled: false

  // Dev-only: force the panel card width to review compact layouts.
  //   omarchy-shell fbnmtz.network-plus.traceroute.dev width 380
  // 0 restores the normal width. One shared value, so every bar's
  // panel instance follows it.
  property real devWidth: 0
  // ...and the usable body height, to review short screens:
  //   omarchy-shell fbnmtz.network-plus.traceroute.dev height 360
  property real devHeight: 0
  IpcHandler {
    target: "fbnmtz.network-plus.traceroute.dev"
    function width(arg: string): string {
      root.devWidth = Math.max(0, Number(arg) || 0)
      return "card " + (root.devWidth || "auto")
    }
    function height(arg: string): string {
      root.devHeight = Math.max(0, Number(arg) || 0)
      return "body " + (root.devHeight || "auto")
    }
  }

  readonly property string stateHome: Quickshell.env("XDG_STATE_HOME")
    || ((Quickshell.env("HOME") || "") + "/.local/state")
  readonly property string stateDir: stateHome + "/omarchy/network-plus/traceroute"
  readonly property string statePath: stateDir + "/state.json"
  readonly property string configHome: Quickshell.env("XDG_CONFIG_HOME")
    || ((Quickshell.env("HOME") || "") + "/.config")
  readonly property string configDir: configHome + "/omarchy/network-plus/traceroute"
  readonly property string configPath: configDir + "/config.json"
  // Wherever the plugin is installed, whatever its folder is called.
  readonly property string pluginDir: decodeURIComponent(
    Qt.resolvedUrl(".").toString().replace(/^file:\/\//, "")).replace(/\/$/, "")
  readonly property string daemonPath: pluginDir + "/daemon/pathwatchd.py"
  // 1 MiB: a maximum-size snapshot — 10 targets × 30 hops
  // × 120 history entries with PTR names — legitimately exceeds
  // 256 KiB, and a truncated read fails parsing silently, freezing
  // the panel on stale data.
  readonly property int maxStateBytes: 1048576
  readonly property int maxConfigBytes: 32768

  property bool configReloadPending: false

  property bool initialized: false
  property var snapshot: ({})
  property string barState: "unknown"
  property string sourceTag: ""
  property string updatedAt: ""
  property var targets: []
  property string worstText: "no data yet"
  property var config: ({})
  property bool configLoaded: false
  property var daemonInfo: ({})

  // Staleness: state older than max(3 cycles, 90s) reads as unknown
  // with its age shown, so a hung daemon or an unparsable state file
  // can never leave the bar green.
  property bool stale: false
  property int stateAgeSec: -1
  property string snapshotBarState: "unknown"
  property string snapshotWorstText: "no data yet"
  property real snapshotWorstMs: -1
  property string lastStateText: ""
  property string lastConfigText: ""

  signal configSaveFinished(bool ok)
  signal exportFinished(bool ok, string path)

  function severity(state) {
    // The daemon's ordering (STATE_RANK): unknown outranks ok —
    // an unmeasured path is worse news than a measured-healthy
    // one, so the bar tooltip never describes an unknown bar with a
    // healthy target.
    switch (state) {
    case "down": return 4
    case "crit": return 3
    case "warn": return 2
    case "unknown": return 1
    default: return 0
    }
  }

  function stateWord(state) {
    switch (state) {
    case "ok": return "healthy"
    case "warn": return "degraded"
    case "crit": return "critical"
    case "down": return "down"
    default: return "no data"
    }
  }

  // The endpoint's headline time: the TCP handshake for TCP paths (the
  // service, not the ping its host may ignore), ping RTT otherwise.
  // -1 when unmeasured. A configured TCP path with no handshake result
  // is unmeasured, never its ping RTT; endpoint.tcp alone
  // still marks TCP for snapshots that predate t.protocol.
  function endpointMs(t) {
    var ep = t && t.endpoint ? t.endpoint : {}
    var tcp = (t && t.protocol === "tcp") || !!ep.tcp
    var v = tcp ? (ep.tcp ? ep.tcp.connect_ms : null) : ep.rtt_avg_ms
    return v !== null && v !== undefined ? v : -1
  }

  // Seconds since the daemon's warm-up began while its first cycle
  // runs; -1 once real measurements are published.
  property int startupAgeSec: -1

  function refreshEffective() {
    // Recompute the presented bar state from the snapshot + staleness.
    var cycleSec = root.daemonInfo && root.daemonInfo.cycle_seconds
      ? root.daemonInfo.cycle_seconds : 60
    var st = root.snapshot && root.snapshot.cycle === 0
      ? Date.parse(root.snapshot.started_at || root.updatedAt) : NaN
    root.startupAgeSec = isNaN(st) ? -1
      : Math.max(0, Math.round((Date.now() - st) / 1000))
    var parsed = root.updatedAt ? Date.parse(root.updatedAt) : NaN
    if (isNaN(parsed)) {
      root.stateAgeSec = -1
      root.stale = false
    } else {
      root.stateAgeSec = Math.max(0, Math.round((Date.now() - parsed) / 1000))
      root.stale = root.stateAgeSec > Math.max(3 * cycleSec, 90)
    }
    if (root.stale) {
      root.barState = "unknown"
      var mins = Math.floor(root.stateAgeSec / 60)
      root.worstText = "path data stale · "
        + (mins >= 1 ? mins + "m old" : root.stateAgeSec + "s old")
    } else {
      root.barState = root.snapshotBarState
      root.worstText = root.snapshotWorstText
    }
  }

  function applySnapshot(text) {
    var snap
    try { snap = JSON.parse(text) } catch (e) { return }
    if (!snap || typeof snap !== "object") return
    // Shape validation: a malformed snapshot must not reach
    // the panel's bindings half-parsed.
    if (!Array.isArray(snap.targets)) return
    var cleanTargets = []
    for (var i = 0; i < snap.targets.length; i++) {
      var t = snap.targets[i]
      if (t && typeof t === "object") cleanTargets.push(t)
    }
    root.snapshot = snap
    root.snapshotBarState = snap.bar_state || "unknown"
    root.sourceTag = snap.source || ""
    root.updatedAt = snap.updated_at || ""
    root.targets = cleanTargets
    root.daemonInfo = snap.daemon || {}

    // Worst target drives the tooltip line. Severity first; ties go
    // to the larger RTT, so "worst … ms" names the slowest target at
    // the worst state rather than whichever comes first.
    var worst = null
    var worstRtt = -1
    for (var j = 0; j < root.targets.length; j++) {
      var tj = root.targets[j]
      var tr = endpointMs(tj)
      if (!worst || severity(tj.state) > severity(worst.state)
          || (severity(tj.state) === severity(worst.state)
              && tr > worstRtt)) {
        worst = tj
        worstRtt = tr
      }
    }
    root.snapshotWorstMs = -1
    if (!worst) {
      root.snapshotWorstText = "no targets"
    } else if (root.snapshotBarState === "ok") {
      root.snapshotWorstText = "all paths healthy"
      root.snapshotWorstMs = endpointMs(worst)
    } else {
      var line = worst.name + " " + stateWord(worst.state)
      var ms = endpointMs(worst)
      if (ms >= 0) {
        line += " · " + Math.round(ms) + " ms"
        root.snapshotWorstMs = ms
      }
      var wh = worst.worst_hop
      if (wh && wh.reason) line += " · " + wh.reason
      root.snapshotWorstText = line
    }
    root.initialized = true
    root.refreshEffective()
  }

  function applyConfig(text) {
    var cfg
    try { cfg = JSON.parse(text) } catch (e) { return }
    // An array root is not a config (typeof [] is "object", hence
    // the isArray check): keep the last valid configuration, as the
    // daemon does, rather than drafting against [].
    if (!cfg || typeof cfg !== "object" || Array.isArray(cfg)) return
    root.config = cfg
    root.configLoaded = true
  }

  // The panel's config write path: the daemon's --apply-config mode
  // merges, validates, and atomically writes config.json.
  // Completion (and failure) is reported via configSaveFinished, so a
  // failed write never looks like a saved one.
  function saveConfig(obj) {
    if (saveProc.running) return false
    // The patch goes over stdin, never argv: argv is
    // readable by every local user through /proc.
    saveProc.pending = JSON.stringify(obj)
    saveProc.command = ["env", "PATHWATCH_STATE_DIR=" + root.stateDir, "PATHWATCH_CONFIG_DIR=" + root.configDir, "python3", root.daemonPath, "--apply-config", "-"]
    saveProc.running = true
    return true
  }

  readonly property bool exporting: exportProc.running

  function exportIncident() {
    if (exportProc.running) return false
    exportProc.running = true
    return true
  }

  onMonitoringEnabledChanged: {
    if (monitoringEnabled) {
      if (!daemonProc.running) daemonProc.running = true
      if (!pollProc.running) pollProc.running = true
      if (!configProc.running) configProc.running = true
    } else {
      restartTimer.stop()
      daemonProc.running = false
      pollProc.running = false
      initialized = false
      snapshot = ({})
      barState = "unknown"
      sourceTag = ""
      updatedAt = ""
      targets = []
      worstText = "monitoring off"
      daemonInfo = ({})
      stale = false
      stateAgeSec = -1
      snapshotBarState = "unknown"
      snapshotWorstText = "monitoring off"
      snapshotWorstMs = -1
      lastStateText = ""
    }
  }

  Component.onCompleted: {
    if (!configProc.running) configProc.running = true
  }

  Component.onDestruction: {
    restartTimer.stop()
    daemonProc.running = false
  }

  // The daemon itself. It single-instances via a lockfile, so if this exits
  // instantly another daemon (e.g. an orphan from a shell restart) is already
  // writing state; the slow restart below is a harmless retry, not a spin.
  Process {
    id: daemonProc
    command: ["env", "PATHWATCH_STATE_DIR=" + root.stateDir, "PATHWATCH_CONFIG_DIR=" + root.configDir, "python3", root.daemonPath]
    running: false
    onExited: function(exitCode) {
      if (root.monitoringEnabled) restartTimer.restart()
    }
  }

  Timer {
    id: restartTimer
    interval: 10000
    onTriggered: if (root.monitoringEnabled) daemonProc.running = true
  }

  // Snapshot + config polling, active only while monitoring is enabled.
  // Unchanged content is not re-parsed or re-published, which would
  // invalidate every binding in the panel twice a second.
  Timer {
    interval: 2000
    running: root.monitoringEnabled
    repeat: true
    triggeredOnStart: true
    onTriggered: {
      if (!pollProc.running) pollProc.running = true
      if (!configProc.running) configProc.running = true
      root.refreshEffective()
    }
  }

  Process {
    id: pollProc
    command: ["head", "-c", String(root.maxStateBytes), root.statePath]
    stdout: StdioCollector { id: stateOut }
    onExited: function(exitCode) {
      if (exitCode !== 0) return
      if (stateOut.text === root.lastStateText) return
      root.lastStateText = stateOut.text
      root.applySnapshot(stateOut.text)
    }
  }

  Process {
    id: configProc
    command: ["head", "-c", String(root.maxConfigBytes), root.configPath]
    stdout: StdioCollector { id: configOut }
    onExited: function(exitCode) {
      if (exitCode === 0) {
        var text = configOut.text
        if (text !== root.lastConfigText || !root.configLoaded) {
          root.lastConfigText = text
          root.applyConfig(text)
          if (!root.configLoaded) {
            // Empty or invalid config: bootstrap defaults so settings can add paths.
            root.lastConfigText = "{}"
            root.applyConfig("{}")
          }
        }
      } else if (!root.configLoaded) {
        // Config file missing/unreadable: bootstrap defaults so settings can add paths.
        root.lastConfigText = "{}"
        root.applyConfig("{}")
      }
      if (root.configReloadPending) {
        root.configReloadPending = false
        root.lastConfigText = ""
        configProc.running = true
      }
    }
  }

  Process {
    id: saveProc
    property string pending: ""
    stdinEnabled: true
    command: ["env", "PATHWATCH_STATE_DIR=" + root.stateDir, "PATHWATCH_CONFIG_DIR=" + root.configDir, "python3", root.daemonPath, "--apply-config", "-"]
    onStarted: {
      write(pending + "\n")
      pending = ""
    }
    onExited: function(exitCode) {
      root.configSaveFinished(exitCode === 0)
      // Force the re-read past the text-equality guard: a
      // poll during the save's dirty window may already have cached
      // the daemon-normalized config text, and without a fresh
      // configChanged the panel's draft would never reconcile with
      // disk and new paths would keep empty draft ids.
      root.lastConfigText = ""
      if (!configProc.running) configProc.running = true
      else root.configReloadPending = true
    }
  }

  Process {
    id: exportProc
    command: ["env", "PATHWATCH_STATE_DIR=" + root.stateDir, "PATHWATCH_CONFIG_DIR=" + root.configDir, "python3", root.daemonPath, "--export-incident"]
    stdout: StdioCollector { id: exportOut }
    onExited: function(exitCode) {
      root.exportFinished(exitCode === 0, exportOut.text.trim())
    }
  }
}
