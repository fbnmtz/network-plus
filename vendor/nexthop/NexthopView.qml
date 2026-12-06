pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Layouts
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "barstate.js" as BarState

// Embedded Nexthop view for Network Plus.
// Provides the panel interface expected by Nexthop tabs, without opening
// its own window/IPC. Data comes from `nexthop stream` via scripts.
Column {
  id: root

  // Host provides these.
  property var bar: null
  property var strings: null
  property string pluginDir: ""
  property var qualityConfig: ({})
  signal qualitySettingRequested(string key, var value)
  signal closeRequested()

  function tr(key, fallback) {
    return (strings && typeof strings.t === "function") ? strings.t(key) : fallback
  }

  spacing: Style.space(12)

  function scriptPath(name) { return pluginDir + "/scripts/" + name }

  // ---- palette -------------------------------------------------------------
  readonly property color fg: bar ? bar.foreground : Commons.Color.popups.text
  readonly property color dim: Commons.Color.muted
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color okTone: "#9ece6a"
  readonly property color warnTone: "#e0af68"

  readonly property string pressureSuffix: {
    var p = live && live.pressure ? live.pressure : null
    if (!p || !p.state || p.state === "clear") return ""
    return " \u00b7 " + p.state.toUpperCase()
  }

  property bool instrumentsExpanded: false
  property bool wanDetailOpen: false
  property bool underLoadExpanded: false

  readonly property bool updateAvailable:
    !!(live && live.update && live.update.available)

  function updateTip() {
    return "A newer version of Nexthop is published.\n\n"
      + "omarchy plugin update io.github.x3me.nexthop\n\n"
      + "That shows you what changed before applying it. "
      + "These checks can be turned off in Settings."
  }

  function bandColor(idx) {
    if (idx === null || idx === undefined) return dim
    if (idx >= 80) return okTone
    if (idx >= 50) return warnTone
    return Commons.Color.urgent
  }

  // ---- settings bridge -----------------------------------------------------
  function qualitySetting(key, fallback) {
    var cfg = qualityConfig || {}
    return (cfg[key] !== undefined) ? cfg[key] : fallback
  }
  // Alias expected by tabs.
  function setting(key, fallback) { return qualitySetting(key, fallback) }

  function setQualitySetting(key, value) {
    root.qualitySettingRequested(key, value)
  }

  readonly property bool monitoringEnabled: qualitySetting("qualityMonitoringEnabled", false)

  // ---- stream state --------------------------------------------------------
  property var live: null
  property var recent: null
  property var appsData: null
  property real nowS: Date.now() / 1000
  readonly property int staleAfterS: 5
  readonly property bool stale: live !== null && typeof live.t === "number"
    && (nowS - live.t) > staleAfterS
  readonly property int staleForS: stale ? Math.round(nowS - live.t) : 0

  Timer {
    interval: 1000
    running: true
    repeat: true
    onTriggered: root.nowS = Date.now() / 1000
  }

  readonly property var recentPoints: {
    if (!recent || !recent.points) return []
    var pts = recent.points
    var first = -1
    for (var i = 0; i < pts.length; i++) {
      if (pts[i].total !== null) { first = i; break }
    }
    return first < 0 ? [] : pts.slice(first)
  }

  function applyStream(line) {
    var sp = line ? line.indexOf(" ") : -1
    if (sp <= 0) return
    var key = line.slice(0, sp)
    if (line.length - sp - 1 > (key === "live" ? 262144 : 1048576)) return
    var v
    try { v = JSON.parse(line.slice(sp + 1)) } catch (e) { return }
    if (v === null || v === undefined) return
    if (key === "live") root.live = v
    else if (key === "apps") root.appsData = v
    else if (key === "recent") root.recent = v
  }

  Process {
    id: stateStream
    running: root.monitoringEnabled
    command: ["bash", root.scriptPath("nexthop-stream.sh"), "live", "apps", "recent"]
    stdout: SplitParser {
      splitMarker: "\n"
      onRead: function(line) { root.applyStream(line) }
    }
    onExited: function() {
      if (root.monitoringEnabled) streamRestart.start()
    }
  }

  Timer {
    id: streamRestart
    interval: 2000
    onTriggered: if (root.monitoringEnabled) stateStream.running = true
  }

  onMonitoringEnabledChanged: {
    if (!monitoringEnabled) {
      stateStream.running = false
      live = null
      recent = null
      appsData = null
      history = null
      testsData = null
      eventsData = null
    } else {
      writeDaemonConfig()
      stateStream.running = true
    }
  }

  // ---- daemon config -------------------------------------------------------
  function writeDaemonConfig() {
    if (!monitoringEnabled) return
    var cfg = {
      internetAnchor: qualitySetting("internetAnchor", "1.1.1.1"),
      probeIntervalMs: qualitySetting("probeIntervalMs", 500),
      contentSpeed: qualitySetting("contentSpeed", false),
      contentSpeedIntervalMin: qualitySetting("contentSpeedIntervalMin", 60),
      peakEngine: qualitySetting("peakEngine", "Auto"),
      planDownMbps: qualitySetting("planDownMbps", 0),
      planUpMbps: qualitySetting("planUpMbps", 0),
      notifyOutage: qualitySetting("notifyOutage", true),
      updateCheck: qualitySetting("updateCheck", false),
      meteredCare: qualitySetting("meteredCare", true),
      historyDays: qualitySetting("historyDays", 7),
      throughputWindowS: qualitySetting("throughputWindowS", 3)
    }
    configWriter.payload = JSON.stringify(cfg)
    configWriter.stdinEnabled = true
    configWriter.command = ["bash", root.scriptPath("nexthop-write-config.sh")]
    configWriter.running = true
  }

  onQualityConfigChanged: writeDaemonConfig()
  Component.onCompleted: writeDaemonConfig()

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

  // ---- history queries -----------------------------------------------------
  property var history: null
  property string historyWindow: ""
  property bool historyLoading: false

  function requestHistory(window) {
    historyWindow = window
    historyLoading = true
    historyProc.command = ["bash", root.scriptPath("nexthop-query.sh"), String(window || "24h")]
    historyProc.running = true
  }

  Process {
    id: historyProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.historyLoading = false
        try { root.history = JSON.parse(text) } catch (e) { root.history = null }
      }
    }
  }

  property var testsData: null
  function requestTests() {
    testsProc.command = ["bash", root.scriptPath("nexthop-tests.sh")]
    testsProc.running = true
  }
  Process {
    id: testsProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: { try { root.testsData = JSON.parse(text) } catch (e) { root.testsData = null } }
    }
  }

  property var eventsData: null
  function requestEvents(window) {
    eventsProc.command = ["bash", root.scriptPath("nexthop-events.sh"), String(window || "7d")]
    eventsProc.running = true
  }
  Process {
    id: eventsProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: { try { root.eventsData = JSON.parse(text) } catch (e) { root.eventsData = null } }
    }
  }

  readonly property var metered: live && live.metered ? live.metered : null
  readonly property bool meteredCare: !!(metered && metered.care)
  property bool peakArmed: false
  property string notice: ""

  Timer {
    id: noticeTimer
    interval: 5000
    onTriggered: root.notice = ""
  }
  function showNotice(msg) {
    notice = msg
    noticeTimer.restart()
  }

  Timer {
    id: peakDisarm
    interval: 8000
    onTriggered: root.peakArmed = false
  }

  function runPeakTest() {
    if (!monitoringEnabled) {
      showNotice(tr("network.qualityPeakDisabled", "Enable monitoring to run the peak test."))
      return
    }
    if (!live) {
      showNotice(tr("network.qualityDaemonNotReady", "Nexthop daemon is not ready yet. Wait a few seconds."))
      return
    }
    if (meteredCare && !peakArmed) {
      peakArmed = true
      peakDisarm.restart()
      showNotice(tr("network.qualityMeteredConfirm", "Metered connection: click again to confirm the peak test."))
      return
    }
    peakArmed = false
    peakDisarm.stop()
    peakProc.command = ["bash", root.scriptPath("nexthop-peak.sh")]
    peakProc.running = true
    showNotice(tr("network.qualityPeakRequested", "Peak test requested from the daemon."))
  }
  Process { id: peakProc }

  function copyReport(window) {
    reportProc.command = ["bash", root.scriptPath("nexthop-copy-report.sh"), String(window || "24h")]
    reportProc.running = true
    showNotice(tr("network.qualityReportCopying", "Copying report..."))
  }
  Process { id: reportProc }

  // ---- tabs UI -------------------------------------------------------------
  property string activeTab: "overview"
  readonly property var tabs: [
    { id: "overview", label: "Overview",  icon: "󰋼" },
    { id: "latency",  label: "Latency",   icon: "󱎫" },
    { id: "speed",    label: "Speed",     icon: "󰓅" },
    { id: "wifi",     label: "Wi-Fi",     icon: "󰤨" },
    { id: "apps",     label: "Apps",      icon: "󰣆" },
    { id: "events",   label: "Events",    icon: "󰋽" },
    { id: "settings", label: "Settings",  icon: "󰒓" },
  ]


    RowLayout {
      width: parent.width
      spacing: Style.space(8)

      Button {
        text: root.tr("network.qualityBack", "Back")
        iconText: "󰁍"
        bordered: true
        foreground: root.fg
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        horizontalPadding: Style.space(10)
        verticalPadding: Style.space(4)
        onClicked: root.closeRequested()
      }

      Text {
        Layout.fillWidth: true
        textFormat: Text.PlainText
        text: root.tr("network.qualityTitle", "Connection quality")
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.title
        font.bold: true
        elide: Text.ElideRight
      }
    }

    Rectangle {
      visible: root.notice !== ""
      width: parent.width
      radius: Style.cornerRadius
      color: Qt.rgba(root.warnTone.r, root.warnTone.g, root.warnTone.b, 0.12)
      border.width: 1
      border.color: Qt.rgba(root.warnTone.r, root.warnTone.g, root.warnTone.b, 0.25)
      implicitHeight: noticeText.implicitHeight + Style.space(16)

      Text {
        id: noticeText
        anchors.fill: parent
        anchors.margins: Style.space(8)
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        text: root.notice
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    Rectangle {
      visible: !root.monitoringEnabled
      width: parent.width
      radius: Style.cornerRadius
      color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.05)
      border.width: 1
      border.color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.08)
      implicitHeight: disabledCol.implicitHeight + Style.space(24)

      Column {
        id: disabledCol
        anchors.fill: parent
        anchors.margins: Style.space(12)
        spacing: Style.space(8)

        Text {
          textFormat: Text.PlainText
          width: parent.width
          wrapMode: Text.WordWrap
          text: root.tr("network.qualityOffTitle", "Quality monitoring is off")
          color: root.fg
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.bold: true
        }
        Text {
          textFormat: Text.PlainText
          width: parent.width
          wrapMode: Text.WordWrap
          text: root.tr("network.qualityOffBody", "Enable it in the Settings tab to run the local Nexthop daemon. Monitoring and external speed/update checks stay off by default.")
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }

        Button {
          text: root.tr("network.qualityEnable", "Enable monitoring")
          bordered: true
          active: true
          foreground: root.fg
          fontFamily: root.fontFamily
          fontSize: Style.font.caption
          horizontalPadding: Style.space(10)
          verticalPadding: Style.space(4)
          onClicked: root.setQualitySetting("qualityMonitoringEnabled", true)
        }
      }
    }

    // Tab strip
    Flickable {
      width: parent.width
      height: tabRow.implicitHeight
      contentWidth: tabRow.implicitWidth
      contentHeight: height
      clip: true
      boundsBehavior: Flickable.StopAtBounds

      Row {
        id: tabRow
        spacing: Style.space(4)

        Repeater {
          model: root.tabs
          delegate: Button {
            required property var modelData
            readonly property bool selected: root.activeTab === modelData.id
            text: modelData.label
            iconText: modelData.icon
            bordered: true
            active: selected
            foreground: root.fg
            fontFamily: root.fontFamily
            fontSize: Style.font.caption
            horizontalPadding: Style.space(10)
            verticalPadding: Style.space(4)
            onClicked: root.activeTab = modelData.id
          }
        }
      }
    }

    Loader {
      width: parent.width
      active: root.activeTab === "overview"
      visible: active
      sourceComponent: OverviewTab { panel: root }
    }
    Loader {
      width: parent.width
      active: root.activeTab === "latency"
      visible: active
      sourceComponent: LatencyTab { panel: root }
    }
    Loader {
      width: parent.width
      active: root.activeTab === "speed"
      visible: active
      sourceComponent: SpeedTab { panel: root }
    }
    Loader {
      width: parent.width
      active: root.activeTab === "wifi"
      visible: active
      sourceComponent: WifiTab { panel: root }
    }
    Loader {
      width: parent.width
      active: root.activeTab === "apps"
      visible: active
      sourceComponent: AppsTab { panel: root }
    }
    Loader {
      width: parent.width
      active: root.activeTab === "events"
      visible: active
      sourceComponent: EventsTab { panel: root }
    }
    Loader {
      width: parent.width
      active: root.activeTab === "settings"
      visible: active
      sourceComponent: SettingsTab { panel: root }
    }
  }
