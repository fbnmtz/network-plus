import QtQuick
import Quickshell
import Quickshell.Io

// Supervises the vendored Nexthop daemon for Network Plus quality monitoring.
// Privacy-first: the daemon is started only when qualityMonitoringEnabled is true.
// Also syncs daemon config from plugin config so it does not depend on opening the view.
// Also hosts the vendored Traceroute service.
Item {
  id: root

  readonly property string pluginDir:
    decodeURIComponent(Qt.resolvedUrl("..").toString())
      .replace(/^file:\/\//, "").replace(/\/$/, "")
  function scriptPath(name) { return pluginDir + "/scripts/" + name }

  readonly property string configPath:
    (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state"))
    + "/omarchy/network-plus/config.json"

  property bool monitoringEnabled: false
  property bool tracerouteMonitoringEnabled: false
  property string lastDaemonConfigJson: ""
  property int failures: 0

  // Expose Traceroute service for the embedded traceroute view.
  property alias tracerouteService: tracerouteServiceLoader.item

  Loader {
    id: tracerouteServiceLoader
    active: true
    source: Qt.resolvedUrl("../vendor/traceroute/Service.qml")
    onLoaded: {
      if (item) item.monitoringEnabled = Qt.binding(function() { return root.tracerouteMonitoringEnabled })
    }
  }

  function asBool(v, fallback) { return typeof v === "boolean" ? v : fallback }
  function asInt(v, fallback, minV, maxV) {
    var n = Number(v)
    if (!isFinite(n)) n = fallback
    n = Math.round(n)
    if (n < minV) n = minV
    if (n > maxV) n = maxV
    return n
  }
  function asString(v, fallback) { return (typeof v === "string" && v.length > 0) ? v : fallback }

  function daemonConfigFromPlugin(cfg) {
    return {
      internetAnchor: asString(cfg.internetAnchor, "1.1.1.1"),
      probeIntervalMs: asInt(cfg.probeIntervalMs, 500, 250, 5000),
      contentSpeed: asBool(cfg.contentSpeed, false),
      contentSpeedIntervalMin: asInt(cfg.contentSpeedIntervalMin, 60, 15, 1440),
      peakEngine: asString(cfg.peakEngine, "Auto"),
      planDownMbps: asInt(cfg.planDownMbps, 0, 0, 100000),
      planUpMbps: asInt(cfg.planUpMbps, 0, 0, 100000),
      notifyOutage: asBool(cfg.notifyOutage, true),
      updateCheck: asBool(cfg.updateCheck, false),
      meteredCare: asBool(cfg.meteredCare, true),
      historyDays: asInt(cfg.historyDays, 7, 1, 90),
      throughputWindowS: asInt(cfg.throughputWindowS, 3, 1, 60)
    }
  }

  function syncDaemonConfig(cfg) {
    var payload = JSON.stringify(daemonConfigFromPlugin(cfg || {}))
    if (payload === lastDaemonConfigJson) return
    lastDaemonConfigJson = payload
    configWriter.payload = payload
    configWriter.stdinEnabled = true
    configWriter.command = ["bash", root.scriptPath("nexthop-write-config.sh")]
    configWriter.running = true
  }

  FileView {
    id: configReader
    path: root.configPath
    printErrors: false
    preload: true
    blockAllReads: true
    onLoaded: root.applyConfig(text())
    onLoadFailed: {
      root.monitoringEnabled = false
      root.tracerouteMonitoringEnabled = false
    }
  }

  FileView {
    id: configWatcher
    path: root.configPath
    watchChanges: true
    printErrors: false
    preload: false
    onFileChanged: configReader.reload()
  }

  function applyConfig(raw) {
    var cfg = {}
    try { cfg = JSON.parse(String(raw || "")) } catch (e) { cfg = {} }
    root.monitoringEnabled = cfg.qualityMonitoringEnabled === true
    root.tracerouteMonitoringEnabled = cfg.tracerouteMonitoringEnabled === true
    if (root.monitoringEnabled) syncDaemonConfig(cfg)
  }

  onMonitoringEnabledChanged: {
    if (monitoringEnabled) {
      failures = 0
      if (!daemon.running) daemon.running = true
      configReader.reload()
    } else {
      daemon.running = false
      restartTimer.stop()
      lastDaemonConfigJson = ""
    }
  }

  Process {
    id: configWriter
    property string payload: ""
    stdinEnabled: true
    onStarted: {
      if (payload !== "") write(payload)
      payload = ""
      stdinEnabled = false
    }
  }

  Process {
    id: daemon
    command: ["bash", root.scriptPath("nexthop-daemon.sh")]
    running: false

    onExited: function(code, status) {
      if (!root.monitoringEnabled) return
      // Exit 3 means lock already held by another instance.
      if (code === 3) return
      root.failures += 1
      restartTimer.interval = Math.min(60000, 2000 * Math.pow(2, Math.max(0, root.failures - 1)))
      restartTimer.restart()
    }
  }

  Timer {
    id: restartTimer
    repeat: false
    onTriggered: if (root.monitoringEnabled) daemon.running = true
  }

  Component.onDestruction: {
    daemon.running = false
  }
}
