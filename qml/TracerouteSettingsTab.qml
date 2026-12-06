pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "../model/TracerouteConfig.js" as TrCfg

// Traceroute settings tab for Network Plus SettingsView.
// Preserves 100% of the vendored Traceroute (Pathwatch) configuration
// functionality — paths CRUD, probing intervals, thresholds, list display,
// incident export, and advanced config path — styled natively to SettingsView.
Column {
  id: root

  property var bar: null
  property var strings: null
  property var host: null
  property var pathService: null

  signal scrollToTopRequested()

  spacing: Style.space(10)

  function tr(key, fallback) {
    return (strings && typeof strings.t === "function") ? strings.t(key) : fallback
  }

  readonly property color fg: bar ? bar.foreground : Commons.Color.popups.text
  readonly property color dim: Commons.Color.muted
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color warnTone: "#e0af68"
  readonly property color okTone: "#9ece6a"
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  // Track active text/number inputs so the host PanelKeyCatcher won't intercept typing.
  property int activeStepperInputs: 0
  readonly property bool inputActive: hostField.activeFocus || nameField.activeFocus || activeStepperInputs > 0

  // ---- Draft & save lifecycle ----------------------------------------------
  property var draftConfig: null
  property bool draftDirty: false
  property bool saveError: false
  property int saveRetries: 0
  property bool justSaved: false
  property int savedVersion: -1
  property var pendingSaveDraft: null
  property string exportNote: ""
  property bool exportFailed: false
  property bool advancedOpen: false

  // Sub-tab navigation to avoid vertical scrolling inside Settings > Traceroute.
  property string subTab: "paths"
  readonly property var subTabs: [
    { id: "paths",      label: root.tr("network.trTabPaths", "Paths"),           icon: "󰇘" },
    { id: "probing",    label: root.tr("network.trTabProbing", "Probing"),       icon: "󱎫" },
    { id: "thresholds", label: root.tr("network.trTabThresholds", "Thresholds"), icon: "󰀦" },
    { id: "display",    label: root.tr("network.trTabDisplay", "Display"),       icon: "󰈈" },
    { id: "export",     label: root.tr("network.trTabExport", "Export"),         icon: "󰈇" }
  ]

  // Path editor state (inline sub-page within the tab).
  property bool editingPath: false
  property bool editingNew: false
  property string selectedTargetId: ""
  property var editTarget: null
  property bool editAdvanced: false
  property string hostError: ""
  property string confirmingRemoveId: ""

  function daemonVersion() {
    var d = pathService ? pathService.daemonInfo : null
    return d && d.config_version !== undefined ? d.config_version : -1
  }

  function ensureDraft() {
    if (draftConfig === null && pathService && pathService.configLoaded) {
      draftConfig = TrCfg.normalizeConfig(TrCfg.clone(pathService.config))
      draftDirty = false
    }
  }

  function setDraft(d) {
    draftConfig = d
    draftDirty = true
    justSaved = false
    saveRetries = 0
    commitTimer.restart()
  }

  function commitConfig() {
    if (!pathService || draftConfig === null || !pathService.configLoaded)
      return
    if (pathService.saveConfig(draftConfig)) pendingSaveDraft = draftConfig
    else commitTimer.restart()
  }

  function retrySave() {
    saveRetries = 0
    saveError = false
    commitConfig()
  }

  function openConfigFile() {
    if (pathService && pathService.configPath)
      Util.execArgv(["xdg-open", pathService.configPath])
  }

  function saveStatusText() {
    if (saveError)
      return saveRetries >= 3
        ? tr("network.trSaveFailed", "Couldn't save")
        : tr("network.trSaveRetrying", "Save failed — retrying…")
    if (draftDirty) return tr("network.trSaving", "Saving…")
    if (justSaved)
      return daemonVersion() > savedVersion
        ? tr("network.trSavedApplied", "✓ Saved · applied")
        : tr("network.trSavedNextCycle", "✓ Saved · applies next cycle")
    return ""
  }

  function openTargetEdit(id) {
    ensureDraft()
    if (draftConfig === null) return
    confirmingRemoveId = ""
    editingNew = (id === "")
    selectedTargetId = id
    hostError = ""
    if (editingNew) {
      editTarget = { "id": "", "name": "", "host": "", "enabled": true }
    } else {
      var found = null
      var list = draftConfig ? (draftConfig.targets || []) : []
      for (var i = 0; i < list.length; i++)
        if (list[i].id === id) { found = list[i]; break }
      editTarget = found ? TrCfg.clone(found)
        : { "id": id, "name": "", "host": "", "enabled": true }
    }
    editAdvanced = !!(editTarget && editTarget.thresholds)
    editingPath = true
    scrollToTopRequested()
  }

  function closeTargetEdit() {
    editingPath = false
    hostError = ""
    scrollToTopRequested()
  }

  function setEditField(key, value) {
    var e = TrCfg.clone(editTarget || {})
    e[key] = value
    editTarget = e
  }

  function saveEditedTarget() {
    var hostVal = String(hostField.text || "").trim()
    if (!TrCfg.validHost(hostVal)) {
      hostError = tr("network.trHostInvalid", "Enter a hostname or IP address, or use the gateway.")
      return
    }
    hostError = ""
    var entry = TrCfg.clone(editTarget || {})
    entry.name = String(nameField.text || "").trim() || hostVal
    entry.host = hostVal
    entry.enabled = entry.enabled !== false
    var d = TrCfg.clone(draftConfig)
    if (!d.targets) d.targets = []
    if (editingNew) {
      if (d.targets.length >= 10) return
      d.targets.push(entry)
      var newIds = TrCfg.daemonTargetIds(d.targets)
      for (var ni = 0; ni < d.targets.length; ni++) {
        var nrow = d.targets[ni]
        if (nrow && typeof nrow === "object" && newIds[ni])
          nrow.id = newIds[ni]
      }
    } else {
      var replaced = false
      for (var i = 0; i < d.targets.length; i++) {
        if (d.targets[i].id === selectedTargetId) {
          entry.id = selectedTargetId
          d.targets[i] = entry
          replaced = true
          break
        }
      }
      if (!replaced) d.targets.push(entry)
    }
    setDraft(d)
    closeTargetEdit()
  }

  function handleBack() {
    if (editingPath) {
      closeTargetEdit()
      return true
    }
    return false
  }

  Component.onCompleted: ensureDraft()
  onPathServiceChanged: ensureDraft()
  Component.onDestruction: {
    if (draftDirty) commitConfig()
  }

  Timer {
    id: commitTimer
    interval: 300
    onTriggered: root.commitConfig()
  }

  Connections {
    target: root.pathService
    function onConfigLoadedChanged() {
      if (root.pathService && root.pathService.configLoaded && root.draftConfig === null)
        root.ensureDraft()
    }
    function onConfigChanged() {
      if (root.draftConfig === null) root.ensureDraft()
      else if (!root.draftDirty && root.pathService && root.pathService.configLoaded) {
        root.draftConfig = TrCfg.normalizeConfig(TrCfg.clone(root.pathService.config))
      }
    }
    function onConfigSaveFinished(ok) {
      if (ok) {
        root.saveError = false
        root.saveRetries = 0
        if (root.draftConfig === root.pendingSaveDraft) {
          root.draftDirty = false
          root.pendingSaveDraft = null
          root.justSaved = true
          root.savedVersion = root.daemonVersion()
        } else if (root.draftDirty) {
          commitTimer.restart()
        }
      } else {
        root.saveError = true
        root.pendingSaveDraft = null
        if (root.saveRetries < 3) {
          root.saveRetries++
          commitTimer.restart()
        }
      }
    }
    function onExportFinished(ok, path) {
      root.exportFailed = !ok
      root.exportNote = ok
        ? root.tr("network.trExportSaved", "Incident report saved: %1").arg(path)
        : root.tr("network.trExportFailed", "Export failed — is the daemon running?")
    }
  }

  // ---- First item: opt-in monitoring toggle (privacy-first default OFF) ----
  TrSectionCard {
    visible: !root.editingPath
    title: root.tr("network.trSectionMonitoring", "TRACEROUTE MONITORING")
    contentSpacing: Style.space(6)

    TrToggleRow {
      iconText: "󰇘"
      label: root.tr("network.trMonitoringEnable", "Enable traceroute monitoring")
      checked: !!(root.host && root.host.trCfgMonitoringEnabled)
      onToggled: if (root.host) root.host.setTracerouteMonitoringEnabled(!root.host.trCfgMonitoringEnabled)
    }

    Text {
      width: parent.width
      textFormat: Text.PlainText
      text: root.tr("network.trMonitoringHint", "Monitoring is disabled by default. When enabled, the local Traceroute daemon runs to probe configured paths.")
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
    }
  }

  // ---- Save status & config error banners ----------------------------------
  RowLayout {
    visible: !root.editingPath && root.saveStatusText() !== ""
    width: parent.width
    spacing: Style.space(6)

    Item { Layout.fillWidth: true }
    Text {
      textFormat: Text.PlainText
      text: root.saveStatusText()
      color: root.saveError ? root.urgent : (root.justSaved ? root.okTone : root.dim)
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: root.saveError || root.justSaved
    }
  }

  TrNoticeCard {
    visible: root.saveError
    width: parent.width
    iconText: "󰀪"
    tone: root.urgent
    text: root.saveRetries >= 3
      ? root.tr("network.trSaveErrorFinal", "Settings didn't save. Check that config.json is writable; your changes are kept here.")
      : root.tr("network.trSaveErrorRetrying", "Settings didn't save — retrying…")
    actionLabel: root.saveRetries >= 3 ? root.tr("network.trRetrySave", "Retry save") : ""
    onActionClicked: root.retrySave()
  }

  TrNoticeCard {
    visible: root.draftConfig === null
    width: parent.width
    iconText: (root.pathService && root.pathService.daemonInfo && root.pathService.daemonInfo.config_error) ? "󰀪" : "󰋽"
    tone: (root.pathService && root.pathService.daemonInfo && root.pathService.daemonInfo.config_error) ? root.warnTone : root.accent
    text: (root.pathService && root.pathService.daemonInfo && root.pathService.daemonInfo.config_error)
      ? root.tr("network.trConfigError", "config.json has an error, so these settings can't be edited here. Fix the file in a text editor; editing unlocks as soon as it's valid.")
      : root.tr("network.trConfigLoading", "Loading configuration… editing unlocks as soon as it loads. If this persists, the config file could not be read.")
    actionLabel: (root.pathService && root.pathService.daemonInfo && root.pathService.daemonInfo.config_error)
      ? root.tr("network.trOpenConfig", "Open config.json") : ""
    onActionClicked: root.openConfigFile()
  }

  // ==================== MAIN TRACEROUTE SETTINGS ============================
  Column {
    visible: !root.editingPath
    width: parent.width
    spacing: Style.space(10)
    enabled: root.draftConfig !== null
    opacity: root.draftConfig !== null ? 1 : 0.45

    // Sub-tab strip
    Flickable {
      width: parent.width
      height: subTabRow.implicitHeight
      contentWidth: subTabRow.implicitWidth
      contentHeight: height
      clip: true
      boundsBehavior: Flickable.StopAtBounds

      Row {
        id: subTabRow
        spacing: Style.space(4)

        Repeater {
          model: root.subTabs
          delegate: Button {
            required property var modelData
            readonly property bool selected: root.subTab === modelData.id
            text: modelData.label
            iconText: modelData.icon
            bordered: true
            active: selected
            foreground: root.fg
            fontFamily: root.fontFamily
            fontSize: Style.font.caption
            horizontalPadding: Style.space(8)
            verticalPadding: Style.space(4)
            onClicked: {
              root.subTab = modelData.id
              root.scrollToTopRequested()
            }
          }
        }
      }
    }

    // ---- Card 1: Paths -----------------------------------------------------
    TrSectionCard {
      visible: root.subTab === "paths"
      title: root.tr("network.trSectionPaths", "PATHS")
      contentSpacing: Style.space(4)

      Repeater {
        model: root.draftConfig ? (root.draftConfig.targets || []) : []
        Column {
          id: pathItem
          required property var modelData
          required property int index
          property var entry: modelData
          readonly property bool confirming: entry.id !== "" && root.confirmingRemoveId === entry.id
          width: parent ? parent.width : 0
          spacing: Style.space(2)

          TrCardDivider { visible: pathItem.index > 0 }

          // Inline remove confirmation card
          Rectangle {
            visible: pathItem.confirming
            width: parent.width
            radius: Style.cornerRadius
            color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.1)
            border.width: 1
            border.color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.28)
            implicitHeight: confirmRow.implicitHeight + Style.space(12)

            RowLayout {
              id: confirmRow
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              anchors.margins: Style.space(6)
              spacing: Style.space(6)

              Text {
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: root.tr("network.trRemovePrompt", "Remove \"%1\"?").arg(pathItem.entry.name || pathItem.entry.host || "")
                color: root.fg
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                elide: Text.ElideRight
              }

              Button {
                text: root.tr("network.trRemove", "Remove")
                bordered: true
                active: true
                foreground: root.urgent
                accent: root.urgent
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                horizontalPadding: Style.space(8)
                verticalPadding: Style.space(3)
                onClicked: {
                  var d = TrCfg.clone(root.draftConfig)
                  var kept = []
                  for (var i = 0; i < d.targets.length; i++)
                    if (d.targets[i].id !== pathItem.entry.id)
                      kept.push(d.targets[i])
                  d.targets = kept
                  root.confirmingRemoveId = ""
                  root.setDraft(d)
                }
              }

              Button {
                text: root.tr("common.cancel", "Cancel")
                bordered: true
                foreground: root.fg
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                horizontalPadding: Style.space(8)
                verticalPadding: Style.space(3)
                onClicked: root.confirmingRemoveId = ""
              }
            }
          }

          // Normal path row
          RowLayout {
            visible: !pathItem.confirming
            width: parent.width
            spacing: Style.space(8)

            ToggleSwitch {
              checked: pathItem.entry.enabled !== false
              foreground: root.fg
              Layout.alignment: Qt.AlignVCenter
              onToggled: {
                var d = TrCfg.clone(root.draftConfig)
                d.targets[pathItem.index].enabled = !(d.targets[pathItem.index].enabled !== false)
                root.setDraft(d)
              }
            }

            Rectangle {
              Layout.fillWidth: true
              implicitHeight: pathLabelRow.implicitHeight + Style.space(10)
              radius: Math.max(2, Style.cornerRadius - 2)
              color: pathRowHover.hovered ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.05) : "transparent"
              Behavior on color { ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }

              HoverHandler { id: pathRowHover; cursorShape: Qt.PointingHandCursor }
              MouseArea {
                anchors.fill: parent
                onClicked: root.openTargetEdit(pathItem.entry.id)
              }

              RowLayout {
                id: pathLabelRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(6)
                anchors.rightMargin: Style.space(6)
                spacing: Style.space(8)

                Text {
                  textFormat: Text.PlainText
                  text: pathItem.entry.name || pathItem.entry.host || ""
                  color: root.fg
                  opacity: pathItem.entry.enabled !== false ? 1 : 0.5
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  font.bold: true
                  elide: Text.ElideRight
                  Layout.maximumWidth: parent.width * 0.5
                }

                Text {
                  Layout.fillWidth: true
                  textFormat: Text.PlainText
                  text: (pathItem.entry.host || "")
                    + (pathItem.entry.protocol === "tcp" ? " · tcp/" + (pathItem.entry.port || 443) : "")
                  color: root.dim
                  opacity: pathItem.entry.enabled !== false ? 1 : 0.5
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  elide: Text.ElideRight
                }

                Text {
                  textFormat: Text.PlainText
                  text: "›"
                  color: pathRowHover.hovered ? root.fg : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.subtitle
                }
              }
            }

            Rectangle {
              width: Style.space(26)
              height: Style.space(26)
              radius: Math.max(2, Style.cornerRadius - 2)
              color: rmHover.hovered ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.14) : "transparent"
              Behavior on color { ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }

              Text {
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: "󰅖"
                color: rmHover.hovered ? root.urgent : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }

              HoverHandler { id: rmHover; cursorShape: Qt.PointingHandCursor }
              MouseArea {
                anchors.fill: parent
                onClicked: root.confirmingRemoveId = pathItem.entry.id
              }
            }
          }
        }
      }

      Item { width: 1; height: Style.space(2) }

      Button {
        readonly property bool atCap: !!(root.draftConfig && (root.draftConfig.targets || []).length >= 10)
        width: parent.width
        enabled: !atCap
        opacity: atCap ? 0.45 : 1
        text: root.tr("network.trAddPath", "Add path")
        iconText: "󰐕"
        bordered: true
        foreground: root.fg
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        horizontalPadding: Style.space(10)
        verticalPadding: Style.space(6)
        onClicked: root.openTargetEdit("")
      }

      Text {
        visible: !!(root.draftConfig && (root.draftConfig.targets || []).length >= 10)
        width: parent.width
        textFormat: Text.PlainText
        text: root.tr("network.trMaxPaths", "10 of 10 paths — remove one to add another")
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    // ---- Card 2: Probing ---------------------------------------------------
    TrSectionCard {
      visible: root.subTab === "probing"
      title: root.tr("network.trSectionProbing", "PROBING")
      contentSpacing: Style.space(4)

      TrStepperRow {
        label: root.tr("network.trCycle", "Cycle")
        value: root.draftConfig ? root.draftConfig.cycle_seconds : 60
        min: 15; max: 600; step: 5; suffix: "s"
        onChanged: function(v) {
          var d = TrCfg.clone(root.draftConfig)
          d.cycle_seconds = v
          root.setDraft(d)
        }
      }
      TrCardDivider {}
      TrStepperRow {
        label: root.tr("network.trPingsPerCycle", "Pings per cycle")
        hint: root.tr("network.trPingsHint", "Each cycle's ping loss changes in %1% steps")
          .arg(Math.round(100 / Math.max(1, value)))
        value: root.draftConfig ? root.draftConfig.ping_count : 10
        min: 1; max: 20; step: 1
        onChanged: function(v) {
          var d = TrCfg.clone(root.draftConfig)
          d.ping_count = v
          root.setDraft(d)
        }
      }
      TrCardDivider {}
      TrStepperRow {
        label: root.tr("network.trHistoryKept", "History kept")
        hint: {
          var cyc = root.draftConfig ? (root.draftConfig.cycle_seconds || 60) : 60
          var mins = Math.round(value * cyc / 60)
          var span = mins >= 120
            ? root.tr("network.trHours", "%1 hours").arg(Math.round(mins / 60))
            : root.tr("network.trMinutes", "%1 minutes").arg(mins)
          return root.tr("network.trHistoryHint", "Cycles — about %1 at the current interval").arg(span)
        }
        value: root.draftConfig ? root.draftConfig.history_cycles : 120
        min: 10; max: 500; step: 10; suffix: "cy"
        onChanged: function(v) {
          var d = TrCfg.clone(root.draftConfig)
          d.history_cycles = v
          root.setDraft(d)
        }
      }
    }

    // ---- Card 3: Thresholds ------------------------------------------------
    TrSectionCard {
      visible: root.subTab === "thresholds"
      title: root.tr("network.trSectionThresholds", "THRESHOLDS")
      subtitle: root.tr("network.trThresholdsDefaults", "Defaults: 25/100 ms per segment, 5/10% confirmed loss.")
      contentSpacing: Style.space(4)

      TrStepperRow {
        label: root.tr("network.trSegmentWarn", "Segment warning")
        value: root.draftConfig ? root.draftConfig.thresholds.segment_warn_ms : 25
        min: 1; max: 1000; step: 5; suffix: "ms"
        onChanged: function(v) {
          var d = TrCfg.clone(root.draftConfig)
          d.thresholds.segment_warn_ms = v
          if (d.thresholds.segment_crit_ms < v + 5) d.thresholds.segment_crit_ms = v + 5
          root.setDraft(d)
        }
      }
      TrCardDivider {}
      TrStepperRow {
        label: root.tr("network.trSegmentCrit", "Segment critical")
        value: root.draftConfig ? root.draftConfig.thresholds.segment_crit_ms : 100
        min: root.draftConfig ? root.draftConfig.thresholds.segment_warn_ms + 5 : 30
        max: 5000; step: 5; suffix: "ms"
        onChanged: function(v) {
          var d = TrCfg.clone(root.draftConfig)
          d.thresholds.segment_crit_ms = v
          root.setDraft(d)
        }
      }
      TrCardDivider {}
      TrStepperRow {
        label: root.tr("network.trLossWarn", "Loss warning")
        value: root.draftConfig ? root.draftConfig.thresholds.loss_warn_pct : 5
        min: 1; max: 99; step: 1; suffix: "%"
        onChanged: function(v) {
          var d = TrCfg.clone(root.draftConfig)
          d.thresholds.loss_warn_pct = v
          if (d.thresholds.loss_crit_pct < v + 1) d.thresholds.loss_crit_pct = v + 1
          root.setDraft(d)
        }
      }
      TrCardDivider {}
      TrStepperRow {
        label: root.tr("network.trLossCrit", "Loss critical")
        value: root.draftConfig ? root.draftConfig.thresholds.loss_crit_pct : 10
        min: root.draftConfig ? root.draftConfig.thresholds.loss_warn_pct + 1 : 6
        max: 100; step: 1; suffix: "%"
        onChanged: function(v) {
          var d = TrCfg.clone(root.draftConfig)
          d.thresholds.loss_crit_pct = v
          root.setDraft(d)
        }
      }
      TrCardDivider {}
      TrStepperRow {
        label: root.tr("network.trEndpointWarn", "Endpoint warning")
        value: root.draftConfig ? root.draftConfig.thresholds.endpoint_warn_ms : 100
        min: 10; max: 5000; step: 10; suffix: "ms"
        onChanged: function(v) {
          var d = TrCfg.clone(root.draftConfig)
          d.thresholds.endpoint_warn_ms = v
          if (d.thresholds.endpoint_crit_ms < v + 5) d.thresholds.endpoint_crit_ms = v + 5
          root.setDraft(d)
        }
      }
      TrCardDivider {}
      TrStepperRow {
        label: root.tr("network.trEndpointCrit", "Endpoint critical")
        value: root.draftConfig ? root.draftConfig.thresholds.endpoint_crit_ms : 250
        min: root.draftConfig ? root.draftConfig.thresholds.endpoint_warn_ms + 5 : 105
        max: 10000; step: 10; suffix: "ms"
        onChanged: function(v) {
          var d = TrCfg.clone(root.draftConfig)
          d.thresholds.endpoint_crit_ms = v
          root.setDraft(d)
        }
      }
    }

    // ---- Card 4: List display ----------------------------------------------
    TrSectionCard {
      visible: root.subTab === "display"
      title: root.tr("network.trSectionDisplay", "LIST DISPLAY")
      contentSpacing: Style.space(2)

      TrToggleRow {
        iconText: "󱎫"
        label: root.tr("network.trShowEndpointMs", "Endpoint latency")
        checked: root.draftConfig && root.draftConfig.listMetrics
          ? root.draftConfig.listMetrics.endpointMs !== false : true
        onToggled: {
          var d = TrCfg.clone(root.draftConfig)
          if (!d.listMetrics) d.listMetrics = {}
          d.listMetrics.endpointMs = !(d.listMetrics.endpointMs !== false)
          root.setDraft(d)
        }
      }
      TrCardDivider {}
      TrToggleRow {
        iconText: "󰀦"
        label: root.tr("network.trShowEndpointLoss", "Endpoint loss / failed connections")
        checked: root.draftConfig && root.draftConfig.listMetrics
          ? root.draftConfig.listMetrics.endpointLoss !== false : true
        onToggled: {
          var d = TrCfg.clone(root.draftConfig)
          if (!d.listMetrics) d.listMetrics = {}
          d.listMetrics.endpointLoss = !(d.listMetrics.endpointLoss !== false)
          root.setDraft(d)
        }
      }
      TrCardDivider {}
      TrToggleRow {
        iconText: "󰍉"
        label: root.tr("network.trShowWorstHop", "Diagnosis under each path")
        checked: root.draftConfig && root.draftConfig.listMetrics
          ? root.draftConfig.listMetrics.worstHop !== false : true
        onToggled: {
          var d = TrCfg.clone(root.draftConfig)
          if (!d.listMetrics) d.listMetrics = {}
          d.listMetrics.worstHop = !(d.listMetrics.worstHop !== false)
          root.setDraft(d)
        }
      }
      TrCardDivider {}
      TrToggleRow {
        iconText: "󰥔"
        label: root.tr("network.trShowSince", "Incident duration")
        checked: root.draftConfig && root.draftConfig.listMetrics
          ? root.draftConfig.listMetrics.since === true : false
        onToggled: {
          var d = TrCfg.clone(root.draftConfig)
          if (!d.listMetrics) d.listMetrics = {}
          d.listMetrics.since = !(d.listMetrics.since === true)
          root.setDraft(d)
        }
      }
      TrCardDivider {}
      TrToggleRow {
        iconText: "󰋼"
        label: root.tr("network.trShowWorstTooltip", "Worst endpoint latency in bar tooltip")
        checked: root.draftConfig && root.draftConfig.bar
          ? root.draftConfig.bar.showWorstMs === true : false
        onToggled: {
          var d = TrCfg.clone(root.draftConfig)
          if (!d.bar) d.bar = {}
          d.bar.showWorstMs = !(d.bar.showWorstMs === true)
          root.setDraft(d)
        }
      }
    }

    // ---- Card 5: Incident export & advanced --------------------------------
    TrSectionCard {
      visible: root.subTab === "export"
      title: root.tr("network.trSectionExport", "INCIDENT EXPORT")
      contentSpacing: Style.space(8)

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: root.tr("network.trExportHint", "Save a JSON report with measurements, configuration and recent history — ready to send to your ISP.")
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }

      RowLayout {
        width: parent.width
        spacing: Style.space(8)

        Button {
          readonly property bool busy: !!(root.pathService && root.pathService.exporting)
          enabled: !busy
          text: busy
            ? root.tr("network.trExporting", "Exporting…")
            : root.tr("network.trExportAction", "Export incident")
          iconText: "󰈇"
          bordered: true
          foreground: root.fg
          fontFamily: root.fontFamily
          fontSize: Style.font.caption
          horizontalPadding: Style.space(10)
          verticalPadding: Style.space(5)
          onClicked: {
            root.exportNote = ""
            root.exportFailed = false
            if (root.pathService) root.pathService.exportIncident()
          }
        }

        Item { Layout.fillWidth: true }

        Button {
          text: (root.advancedOpen ? "▾ " : "▸ ") + root.tr("network.trAdvanced", "Advanced")
          bordered: true
          foreground: root.fg
          fontFamily: root.fontFamily
          fontSize: Style.font.caption
          horizontalPadding: Style.space(8)
          verticalPadding: Style.space(5)
          onClicked: root.advancedOpen = !root.advancedOpen
        }
      }

      TrNoticeCard {
        visible: root.exportNote !== ""
        width: parent.width
        iconText: root.exportFailed ? "󰀪" : "󰄬"
        tone: root.exportFailed ? root.urgent : root.okTone
        text: root.exportNote
      }

      Column {
        visible: root.advancedOpen
        width: parent.width
        spacing: Style.space(6)

        TrCardDivider {}

        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: root.tr("network.trConfigFile", "Configuration file") + "\n"
            + (root.pathService ? root.pathService.configPath : "")
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WrapAnywhere
        }

        Button {
          visible: !!(root.pathService && root.pathService.configPath)
          text: root.tr("network.trOpenConfig", "Open config.json")
          iconText: "󰏌"
          bordered: true
          foreground: root.fg
          fontFamily: root.fontFamily
          fontSize: Style.font.caption
          horizontalPadding: Style.space(10)
          verticalPadding: Style.space(4)
          onClicked: root.openConfigFile()
        }

        TrNoticeCard {
          visible: !!(root.pathService && root.pathService.daemonInfo && root.pathService.daemonInfo.config_error)
          width: parent.width
          iconText: "󰀪"
          tone: root.urgent
          text: root.pathService && root.pathService.daemonInfo ? (root.pathService.daemonInfo.config_error || "") : ""
        }
      }
    }
  }

  // ==================== INLINE ADD / EDIT PATH VIEW =========================
  Column {
    visible: root.editingPath
    width: parent.width
    spacing: Style.space(10)

    RowLayout {
      width: parent.width
      spacing: Style.space(8)

      Button {
        text: root.tr("network.trBackToSettings", "Traceroute")
        iconText: "󰁍"
        bordered: true
        foreground: root.fg
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        horizontalPadding: Style.space(10)
        verticalPadding: Style.space(4)
        onClicked: root.closeTargetEdit()
      }

      Text {
        Layout.fillWidth: true
        textFormat: Text.PlainText
        text: root.editingNew
          ? root.tr("network.trAddPath", "Add path")
          : root.tr("network.trEditPath", "Edit path")
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.subtitle
        font.bold: true
        elide: Text.ElideRight
      }
    }

    TrSectionCard {
      title: root.tr("network.trSectionDestination", "DESTINATION")
      contentSpacing: Style.space(8)

      Column {
        width: parent.width
        spacing: Style.space(4)

        TrFieldLabel { text: root.tr("network.trDestination", "Destination") }

        RowLayout {
          width: parent.width
          spacing: Style.space(6)

          TextField {
            id: hostField
            Layout.fillWidth: true
            placeholderText: "Hostname or IP, e.g. example.com"
            maximumLength: 253
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            foreground: root.fg
            horizontalPadding: Style.spacing.controlGap
            verticalPadding: Style.spacing.controlPaddingY
            text: root.editTarget ? (root.editTarget.host || "") : ""
            onTextChanged: {
              if (root.hostError !== "" && TrCfg.validHost(text.trim()))
                root.hostError = ""
              if (root.editTarget && text !== (root.editTarget.host || ""))
                root.setEditField("host", text)
            }
          }

          Button {
            visible: root.editingNew
            text: root.tr("network.trUseGateway", "Gateway (auto)")
            iconText: "󰑩"
            bordered: true
            foreground: root.fg
            fontFamily: root.fontFamily
            fontSize: Style.font.caption
            horizontalPadding: Style.space(8)
            verticalPadding: Style.space(5)
            onClicked: {
              root.setEditField("host", "auto")
              root.hostError = ""
            }
          }
        }

        Text {
          visible: root.hostError !== ""
          width: parent.width
          textFormat: Text.PlainText
          text: root.hostError
          color: root.urgent
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }

      Column {
        width: parent.width
        spacing: Style.space(4)

        TrFieldLabel { text: root.tr("network.trNameOptional", "Name (optional)") }

        TextField {
          id: nameField
          width: parent.width
          placeholderText: root.tr("network.trNamePlaceholder", "Defaults to the destination")
          maximumLength: 40
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          foreground: root.fg
          horizontalPadding: Style.spacing.controlGap
          verticalPadding: Style.spacing.controlPaddingY
          text: root.editTarget ? (root.editTarget.name || "") : ""
          onTextChanged: {
            if (root.editTarget && text !== (root.editTarget.name || ""))
              root.setEditField("name", text)
          }
        }
      }

      TrCardDivider {}

      TrToggleRow {
        iconText: "󰄬"
        label: root.tr("network.trEnabled", "Enabled")
        checked: root.editTarget ? root.editTarget.enabled !== false : true
        onToggled: root.setEditField("enabled", !(root.editTarget ? root.editTarget.enabled !== false : true))
      }
    }

    TrSectionCard {
      title: root.tr("network.trSectionProtocol", "PROTOCOL")
      contentSpacing: Style.space(8)

      RowLayout {
        width: parent.width
        spacing: Style.space(6)

        Button {
          Layout.fillWidth: true
          text: "ICMP"
          iconText: "󰓅"
          bordered: true
          active: !(root.editTarget && root.editTarget.protocol === "tcp")
          foreground: root.fg
          fontFamily: root.fontFamily
          fontSize: Style.font.caption
          horizontalPadding: Style.space(10)
          verticalPadding: Style.space(6)
          onClicked: {
            var e = TrCfg.clone(root.editTarget || {})
            delete e.protocol
            delete e.port
            root.editTarget = e
          }
        }

        Button {
          Layout.fillWidth: true
          text: "TCP"
          iconText: "󰌘"
          bordered: true
          active: !!(root.editTarget && root.editTarget.protocol === "tcp")
          foreground: root.fg
          fontFamily: root.fontFamily
          fontSize: Style.font.caption
          horizontalPadding: Style.space(10)
          verticalPadding: Style.space(6)
          onClicked: {
            var e = TrCfg.clone(root.editTarget || {})
            e.protocol = "tcp"
            if (!e.port) e.port = 443
            root.editTarget = e
          }
        }
      }

      Text {
        width: parent.width
        textFormat: Text.PlainText
        text: (root.editTarget && root.editTarget.protocol === "tcp")
          ? root.tr("network.trTcpDesc", "Checks whether the destination port accepts connections each cycle. Per-hop TCP tracing needs Trippy.")
          : root.tr("network.trIcmpDesc", "Pings the destination each cycle and traces the route hop by hop.")
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }

      TrStepperRow {
        visible: !!(root.editTarget && root.editTarget.protocol === "tcp")
        label: root.tr("network.trPort", "Port")
        value: root.editTarget && root.editTarget.port ? root.editTarget.port : 443
        min: 1; max: 65535; step: 1
        onChanged: function(v) { root.setEditField("port", v) }
      }
    }

    Button {
      text: (root.editAdvanced ? "▾ " : "▸ ")
        + root.tr("network.trAdvanced", "Advanced") + " · "
        + root.tr("network.trSectionEndpointOverrides", "ENDPOINT THRESHOLDS").toLowerCase()
      bordered: true
      foreground: root.fg
      fontFamily: root.fontFamily
      fontSize: Style.font.caption
      horizontalPadding: Style.space(10)
      verticalPadding: Style.space(4)
      onClicked: root.editAdvanced = !root.editAdvanced
    }

    TrSectionCard {
      visible: root.editAdvanced
      title: root.tr("network.trSectionEndpointOverrides", "ENDPOINT THRESHOLDS")
      contentSpacing: Style.space(6)

      TrToggleRow {
        iconText: "󰒓"
        label: root.tr("network.trUseGlobalThresholds", "Use global endpoint thresholds")
        checked: !(root.editTarget && root.editTarget.thresholds)
        onToggled: {
          var e = TrCfg.clone(root.editTarget || {})
          if (e.thresholds) {
            delete e.thresholds
          } else {
            var g = root.draftConfig ? root.draftConfig.thresholds : null
            e.thresholds = {
              "warn_ms": g ? g.endpoint_warn_ms : 100,
              "crit_ms": g ? g.endpoint_crit_ms : 250
            }
          }
          root.editTarget = e
        }
      }

      TrCardDivider { visible: !!(root.editTarget && root.editTarget.thresholds) }

      TrStepperRow {
        visible: !!(root.editTarget && root.editTarget.thresholds)
        label: root.tr("network.trEndpointWarn", "Endpoint warning")
        value: root.editTarget && root.editTarget.thresholds ? root.editTarget.thresholds.warn_ms : 100
        min: 10; max: 5000; step: 10; suffix: "ms"
        onChanged: function(v) {
          var e = TrCfg.clone(root.editTarget || {})
          if (!e.thresholds) e.thresholds = { "warn_ms": 100, "crit_ms": 250 }
          e.thresholds.warn_ms = v
          if (e.thresholds.crit_ms < v + 5) e.thresholds.crit_ms = v + 5
          root.editTarget = e
        }
      }

      TrCardDivider { visible: !!(root.editTarget && root.editTarget.thresholds) }

      TrStepperRow {
        visible: !!(root.editTarget && root.editTarget.thresholds)
        label: root.tr("network.trEndpointCrit", "Endpoint critical")
        value: root.editTarget && root.editTarget.thresholds ? root.editTarget.thresholds.crit_ms : 250
        min: root.editTarget && root.editTarget.thresholds ? root.editTarget.thresholds.warn_ms + 5 : 105
        max: 10000; step: 10; suffix: "ms"
        onChanged: function(v) {
          var e = TrCfg.clone(root.editTarget || {})
          if (!e.thresholds) e.thresholds = { "warn_ms": 100, "crit_ms": 250 }
          e.thresholds.crit_ms = v
          root.editTarget = e
        }
      }
    }

    RowLayout {
      width: parent.width
      spacing: Style.space(8)

      Button {
        Layout.fillWidth: true
        text: root.tr("network.trSavePath", "Save path")
        iconText: "󰄬"
        bordered: true
        active: true
        foreground: root.fg
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        horizontalPadding: Style.space(12)
        verticalPadding: Style.space(6)
        onClicked: root.saveEditedTarget()
      }

      Button {
        text: root.tr("common.cancel", "Cancel")
        bordered: true
        foreground: root.fg
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        horizontalPadding: Style.space(12)
        verticalPadding: Style.space(6)
        onClicked: root.closeTargetEdit()
      }
    }

    Text {
      width: parent.width
      textFormat: Text.PlainText
      text: root.tr("network.trSavePathNote", "Save path saves this path. General settings save automatically. Monitoring applies changes on the next cycle.")
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
    }
  }

  // ---- Local styled building blocks (matching SettingsView.qml) ------------
  component TrSectionCard: Rectangle {
    id: card
    property string title: ""
    property string subtitle: ""
    property real contentSpacing: Style.space(2)
    default property alias content: cardBody.data

    width: parent ? parent.width : 0
    radius: Style.cornerRadius
    color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.04)
    border.width: 1
    border.color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.09)
    implicitHeight: cardContainer.implicitHeight + Style.space(20)

    Column {
      id: cardContainer
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: Style.space(10)
      spacing: Style.space(6)

      Text {
        visible: card.title !== ""
        width: parent.width
        textFormat: Text.PlainText
        text: card.title
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
        font.letterSpacing: 0.8
        elide: Text.ElideRight
      }

      Text {
        visible: card.subtitle !== ""
        width: parent.width
        textFormat: Text.PlainText
        text: card.subtitle
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        wrapMode: Text.WordWrap
      }

      Column {
        id: cardBody
        width: parent.width
        spacing: card.contentSpacing
      }
    }
  }

  component TrCardDivider: Rectangle {
    width: parent ? parent.width : 0
    height: 1
    color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.07)
  }

  component TrFieldLabel: Text {
    width: parent ? parent.width : 0
    textFormat: Text.PlainText
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    font.bold: true
    elide: Text.ElideRight
  }

  component TrNoticeCard: Rectangle {
    id: notice
    property string iconText: "󰋽"
    property color tone: root.accent
    property string text: ""
    property string actionLabel: ""
    signal actionClicked()

    radius: Style.cornerRadius
    color: Qt.rgba(tone.r, tone.g, tone.b, 0.1)
    border.width: 1
    border.color: Qt.rgba(tone.r, tone.g, tone.b, 0.25)
    implicitHeight: noticeCol.implicitHeight + Style.space(16)

    Column {
      id: noticeCol
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.margins: Style.space(8)
      spacing: Style.space(6)

      RowLayout {
        width: parent.width
        spacing: Style.space(8)

        Text {
          textFormat: Text.PlainText
          text: notice.iconText
          color: notice.tone
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          Layout.alignment: Qt.AlignTop
        }

        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          text: notice.text
          color: root.fg
          opacity: 0.9
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }

      Button {
        visible: notice.actionLabel !== ""
        text: notice.actionLabel
        bordered: true
        foreground: root.fg
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        horizontalPadding: Style.space(10)
        verticalPadding: Style.space(4)
        onClicked: notice.actionClicked()
      }
    }
  }

  component TrToggleRow: Rectangle {
    id: toggleRow
    property string iconText: ""
    property string label: ""
    property bool checked: false
    signal toggled()

    width: parent ? parent.width : 0
    implicitHeight: Math.max(labelRow.implicitHeight, toggleSwitch.implicitHeight) + Style.space(10)
    radius: Math.max(2, Style.cornerRadius - 2)
    color: rowHover.hovered ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.05) : "transparent"
    Behavior on color { ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }

    HoverHandler { id: rowHover; cursorShape: Qt.PointingHandCursor }
    MouseArea {
      anchors.fill: parent
      onClicked: toggleRow.toggled()
    }

    RowLayout {
      id: labelRow
      anchors.left: parent.left
      anchors.leftMargin: Style.space(6)
      anchors.right: toggleSwitch.left
      anchors.rightMargin: Style.space(10)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(8)

      Text {
        visible: toggleRow.iconText !== ""
        textFormat: Text.PlainText
        text: toggleRow.iconText
        color: toggleRow.checked ? root.accent : root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.subtitle
        Behavior on color { ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }
      }

      Text {
        Layout.fillWidth: true
        textFormat: Text.PlainText
        text: toggleRow.label
        color: root.fg
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        elide: Text.ElideRight
      }
    }

    ToggleSwitch {
      id: toggleSwitch
      anchors.right: parent.right
      anchors.rightMargin: Style.space(4)
      anchors.verticalCenter: parent.verticalCenter
      checked: toggleRow.checked
      foreground: root.fg
      onToggled: toggleRow.toggled()
    }
  }

  component TrStepperRow: Item {
    id: stepRow
    property string label: ""
    property string hint: ""
    property int value: 0
    property int min: 0
    property int max: 100
    property int step: 1
    property string suffix: ""
    signal changed(int newValue)

    width: parent ? parent.width : 0
    implicitHeight: Math.max(stepLabelCol.implicitHeight, stepControls.implicitHeight) + Style.space(8)

    function commitNumber(raw) {
      var n = parseInt(String(raw || "").trim(), 10)
      if (isNaN(n)) {
        valInput.text = String(stepRow.value)
        return
      }
      var clamped = Math.max(stepRow.min, Math.min(stepRow.max, n))
      valInput.text = String(clamped)
      if (clamped !== stepRow.value) stepRow.changed(clamped)
    }

    RowLayout {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(6)
      anchors.rightMargin: Style.space(2)
      spacing: Style.space(8)

      Column {
        id: stepLabelCol
        Layout.fillWidth: true
        spacing: Style.space(2)

        Text {
          width: parent.width
          textFormat: Text.PlainText
          text: stepRow.label
          color: root.fg
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          elide: Text.ElideRight
        }

        Text {
          visible: stepRow.hint !== ""
          width: parent.width
          textFormat: Text.PlainText
          text: stepRow.hint
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.WordWrap
        }
      }

      Row {
        id: stepControls
        spacing: Style.space(4)
        Layout.alignment: Qt.AlignVCenter

        Button {
          enabled: stepRow.value > stepRow.min
          opacity: enabled ? 1 : 0.4
          text: "−"
          bordered: true
          foreground: root.fg
          fontFamily: root.fontFamily
          fontSize: Style.font.bodySmall
          horizontalPadding: Style.space(7)
          verticalPadding: Style.space(2)
          onClicked: stepRow.changed(Math.max(stepRow.min, stepRow.value - stepRow.step))
        }

        TextField {
          id: valInput
          width: Style.space(56)
          horizontalAlignment: Text.AlignHCenter
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          foreground: root.fg
          horizontalPadding: Style.space(4)
          verticalPadding: Style.space(2)
          text: String(stepRow.value)
          validator: IntValidator { bottom: stepRow.min; top: stepRow.max }
          onActiveFocusChanged: {
            if (activeFocus) {
              root.activeStepperInputs += 1
              selectAll()
            } else {
              root.activeStepperInputs = Math.max(0, root.activeStepperInputs - 1)
              stepRow.commitNumber(text)
            }
          }
          onAccepted: {
            stepRow.commitNumber(text)
            focus = false
          }
          Connections {
            target: stepRow
            function onValueChanged() {
              if (!valInput.activeFocus) valInput.text = String(stepRow.value)
            }
          }
        }

        Text {
          visible: stepRow.suffix !== ""
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: stepRow.suffix
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          width: Style.space(18)
        }

        Button {
          enabled: stepRow.value < stepRow.max
          opacity: enabled ? 1 : 0.4
          text: "+"
          bordered: true
          foreground: root.fg
          fontFamily: root.fontFamily
          fontSize: Style.font.bodySmall
          horizontalPadding: Style.space(7)
          verticalPadding: Style.space(2)
          onClicked: stepRow.changed(Math.min(stepRow.max, stepRow.value + stepRow.step))
        }
      }
    }
  }
}
