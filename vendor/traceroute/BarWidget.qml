import QtQuick
import qs.Commons
import qs.Ui
import "PwStates.js" as PwStates

// Bar button: the worst monitored path's state as one glyph (shape and
// color), plus how many paths have a measured problem. Grey hollow
// circle until the first daemon snapshot lands.
BarWidget {
  id: root
  moduleName: "cokeandrice.pathwatch"

  readonly property var pathService: bar && bar.shell
    ? bar.shell.serviceFor(moduleName)
    : null

  // Panel lifecycle forwarding, required by the bar's popout switching.
  readonly property bool opened: panelLoader.item
    ? panelLoader.item.opened === true
    : false
  readonly property bool popoutSwitchClosing: panelLoader.item
    ? panelLoader.item.popoutSwitchClosing === true
    : false
  readonly property real openPanelIndicatorWidth: content.implicitWidth
  readonly property real openPanelIndicatorHeight: content.implicitHeight

  readonly property bool serviceReady: !!pathService
    && pathService.initialized === true

  // Coverage follows the SAVED config: the panel already
  // reconciles the daemon's snapshot with config.json (removed paths
  // gone, added ones pending), so the bar reads the same list rather
  // than a snapshot that can lag a save by a cycle.
  readonly property var panelView: panelLoader.item
    && panelLoader.item.ready === true ? panelLoader.item : null
  readonly property var coverage: panelView ? panelView.targets
    : (serviceReady ? (pathService.targets || []) : [])

  // Worst state wins and an empty list is unknown — the daemon's own
  // aggregation, applied to the reconciled list.
  readonly property string barState: {
    if (!serviceReady || pathService.stale) return "unknown"
    var ts = coverage
    if (!ts.length) return "unknown"
    var worst = "ok"
    for (var i = 0; i < ts.length; i++)
      if (PwStates.rank(ts[i].state) > PwStates.rank(worst)) worst = ts[i].state
    return worst
  }

  // Paths with a measured problem (warn/crit/down) — the number beside
  // the glyph. Unmeasured paths stay out of the count; the tooltip
  // reports them separately.
  readonly property var counts: {
    var c = { incidents: 0, healthy: 0, unavailable: 0, total: 0,
              bySev: { down: 0, crit: 0, warn: 0 }, lines: [] }
    if (!serviceReady || pathService.stale) return c
    var ts = coverage
    c.total = ts.length
    // Worst first, so the tooltip leads with what matters.
    var inc = []
    for (var i = 0; i < ts.length; i++) {
      var st = ts[i].state
      if (PwStates.isIncident(st)) {
        c.incidents++
        c.bySev[st]++
        inc.push(ts[i])
      } else if (st === "ok") {
        c.healthy++
      } else {
        c.unavailable++
      }
    }
    inc.sort(function(a, b) { return PwStates.rank(b.state) - PwStates.rank(a.state) })
    for (var j = 0; j < inc.length; j++) {
      var wh = inc[j].worst_hop
      var why = wh && wh.reason ? String(wh.reason) : ""
      // The panel's words: per-hop loss is probe loss.
      why = why.replace(/^forward loss/, "probe loss")
        .replace(/\brtt\b/g, "RTT").replace(/\btcp\//g, "TCP/")
      c.lines.push(inc[j].name + " \u2014 " + PwStates.word(inc[j].state)
        + (wh && wh.ttl !== null && wh.ttl !== undefined ? " \u00b7 hop " + wh.ttl : "")
        + (why ? " \u00b7 " + why : ""))
    }
    return c
  }

  // Configured paths, for telling "none configured" from "none
  // enabled": an empty list must never read as healthy.
  readonly property var configured: {
    var cfg = serviceReady && pathService.configLoaded ? pathService.config : null
    var list = cfg && Array.isArray(cfg.targets) ? cfg.targets : null
    if (!list) return null
    var on = 0
    for (var i = 0; i < list.length; i++) if (list[i] && list[i].enabled !== false) on++
    return { total: list.length, enabled: on }
  }

  // Paths saved but not yet measured (added since the last cycle).
  readonly property int pendingCount: {
    var n = 0
    for (var i = 0; i < coverage.length; i++) if (coverage[i].notYetMonitored) n++
    return n
  }

  readonly property bool noCoverage: serviceReady && !pathService.stale
    && counts.total === 0

  // Tooltip: coverage first ("1 critical · 5 healthy"), then
  // one line per incident, worst first.
  readonly property string tooltip: {
    if (!serviceReady) return "Pathwatch \u00b7 starting\u2026"
    if (pathService.stale) return "Pathwatch \u00b7 " + pathService.worstText
    if (noCoverage)
      return "Pathwatch \u00b7 " + (configured && configured.total > 0
        ? "no paths enabled" : "no paths configured")
    var snap = pathService.snapshot
    if (pendingCount > 0 && pendingCount === counts.total)
      return "Pathwatch \u00b7 " + pendingCount
        + (pendingCount === 1 ? " path starts" : " paths start") + " on the next cycle"
    if (snap && snap.cycle === 0) {
      var p = snap.progress
      return "Pathwatch \u00b7 starting measurements"
        + (p ? " (" + p.done + " of " + p.total + ")" : "")
    }
    var sum = []
    if (counts.bySev.down) sum.push(counts.bySev.down + " down")
    if (counts.bySev.crit) sum.push(counts.bySev.crit + " critical")
    if (counts.bySev.warn) sum.push(counts.bySev.warn + " degraded")
    if (counts.healthy) sum.push(counts.healthy + " healthy")
    if (counts.unavailable) sum.push(counts.unavailable + " unconfirmed")
    var head = counts.incidents === 0 && counts.unavailable === 0
      ? (counts.healthy === 1 ? "1 path healthy" : "All " + counts.healthy + " paths healthy")
      : sum.join(" \u00b7 ")
    var cfg = pathService.config || {}
    if (counts.incidents === 0 && cfg.bar && cfg.bar.showWorstMs === true
        && pathService.snapshotWorstMs >= 0)
      head += " \u00b7 worst " + Math.round(pathService.snapshotWorstMs) + " ms"
    if (pathService.sourceTag === "demo") head += " \u00b7 demo data"
    return "Pathwatch \u00b7 " + head
      + (counts.lines.length ? "\n" + counts.lines.join("\n") : "")
  }

  function injectPanel() {
    var target = panelLoader.item
    if (!target) return
    if ("bar" in target) target.bar = root.bar
    if ("settings" in target) target.settings = root.settings
    if ("anchorItem" in target) target.anchorItem = button
    if ("hostWidget" in target) target.hostWidget = root
    if ("pathService" in target) target.pathService = root.pathService
  }

  function open() { if (panelLoader.item) panelLoader.item.open() }
  function close() { if (panelLoader.item) panelLoader.item.close() }
  function toggle() { if (panelLoader.item) panelLoader.item.toggle() }
  function closeForPopoutSwitch() {
    if (panelLoader.item) panelLoader.item.closeForPopoutSwitch()
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onBarChanged: Qt.callLater(injectPanel)
  onSettingsChanged: Qt.callLater(injectPanel)
  onPathServiceChanged: Qt.callLater(injectPanel)
  Component.onCompleted: Qt.callLater(injectPanel)

  Loader {
    id: panelLoader
    active: true
    source: Qt.resolvedUrl("Panel.qml")
    visible: false
    onLoaded: root.injectPanel()
  }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    labelVisible: false
    hasVisualContent: true
    dimmed: !root.serviceReady
    tooltipText: root.tooltip
    // Spoken name for the whole button.
    Accessible.name: root.tooltip.split("\n")[0] + ". Open paths."
    Accessible.role: Accessible.Button
    fixedWidth: root.vertical ? -1 : Math.round(content.implicitWidth + scaledHorizontalMargin * 2)
    fixedHeight: root.vertical ? Math.round(content.implicitHeight + scaledVerticalPadding * 2) : -1

    onPressed: function(buttonCode) {
      if (buttonCode === Qt.LeftButton) root.toggle()
    }

    Row {
      id: content
      anchors.centerIn: parent
      height: 14
      spacing: 5

      // One glyph for the worst path (shape + color), and the count of
      // paths with a measured problem when there is one.
      PwStateGlyph {
        anchors.verticalCenter: parent.verticalCenter
        status: root.serviceReady ? root.barState : "unknown"
        size: 10
      }
      Text {
        visible: root.counts.incidents > 0
        anchors.verticalCenter: parent.verticalCenter
        text: String(root.counts.incidents)
        // The count is text: darker on a light bar.
        color: (0.2126 * Color.bar.text.r + 0.7152 * Color.bar.text.g
                + 0.0722 * Color.bar.text.b) < 0.5
          ? PwStates.textOnLight(root.barState) : PwStates.color(root.barState)
        font.pixelSize: 12
        font.weight: Font.DemiBold
      }
    }
  }
}
