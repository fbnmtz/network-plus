import QtQuick
import Quickshell
import Quickshell.Io

// Supervises the vendored Nexthop daemon for Network Plus quality monitoring.
// Privacy-first: the daemon is started only when qualityMonitoringEnabled is true.
Item {
  id: root

  readonly property string pluginDir:
    decodeURIComponent(Qt.resolvedUrl(".").toString())
      .replace(/^file:\/\//, "").replace(/\/$/, "")
  function scriptPath(name) { return pluginDir + "/scripts/" + name }

  readonly property string configPath:
    (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state"))
    + "/omarchy/network-plus/config.json"

  property bool monitoringEnabled: false
  property int failures: 0

  FileView {
    id: configReader
    path: root.configPath
    printErrors: false
    preload: true
    blockAllReads: true
    onLoaded: root.applyConfig(text())
    onLoadFailed: root.monitoringEnabled = false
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
  }

  onMonitoringEnabledChanged: {
    if (monitoringEnabled) {
      failures = 0
      if (!daemon.running) daemon.running = true
    } else {
      daemon.running = false
      restartTimer.stop()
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
