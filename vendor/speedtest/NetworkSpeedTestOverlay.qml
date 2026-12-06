import QtQuick
import QtQuick.Layouts
import QtQuick.Shapes
import Quickshell
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Centered speed test overlay shared by the network and disk speed tests. No
// card: like the Tucson's floating cluster, the two dials sit directly on a
// darkened scrim -- open 270° arcs, faint tick rings, hubless gradient
// needles, and a digital readout in the middle. Esc, the scrim, or the corner
// dismiss close it; the needles sweep to full scale and back on open, then
// track the live readings. Callers name the dials, the unit, and the scale.
PanelWindow {
  id: root
  // Right-to-left languages read this window mirrored.
  Binding { target: root.contentItem; property: "LayoutMirroring.enabled"; value: Commons.I18n.rightToLeft }
  Binding { target: root.contentItem; property: "LayoutMirroring.childrenInherit"; value: true }


  required property string fontFamily
  required property bool running
  required property string leftLabel
  required property string rightLabel
  property string unit: "Mbps"
  property string title: ""
  property string layerNamespace: "omarchy-speed-test"
  property string runAgainTooltip: Commons.I18n.t("speedtest.measureAgain")
  property real leftValue: 0
  property real rightValue: 0
  property bool leftLive: false
  property bool rightLive: false
  property string error: ""
  property bool open: false
  property var historyItems: []
  property string historyTitle: ""
  property string noHistoryText: ""
  property string clearHistoryText: ""
  property string pingLabel: "Ping"
  property string packetLossLabel: "Loss"
  property string publicIpLabel: "Public IP"
  property string localIpLabel: "Local IP"
  property string providerLabel: "Provider"
  property string asnLabel: "ASN"
  property string asnPrefixesLabel: "IPv4 prefixes"
  property string serverLabel: "Server"
  property string backText: "Back"
  property string copyHint: "Click to copy"
  property string deleteText: "Delete"
  property string downloadLabel: "Download"
  property string uploadLabel: "Upload"
  property string peakLabel: "Peak"
  property string avgLabel: "Avg"
  property string durationLabel: "Duration"
  property string samplesLabel: "Samples"
  property var detailItem: null
  // Full-scale latch points for the dials, smallest first. The first stop is
  // the base scale a fresh run starts from.
  property var scaleStops: [100, 250, 500, 1000, 2500, 5000, 10000]
  property real fullScale: scaleStops[0]

  signal closeRequested()
  signal runAgainRequested()
  signal clearHistoryRequested()
  signal deleteHistoryRequested(string timestamp)
  // The panel owns the bounded clipboard script, so the overlay only asks for
  // the copy instead of spawning wl-copy itself.
  signal copyRequested(string text)

  readonly property bool failed: error !== ""

  function copyText(value) {
    var text = String(value || "").trim()
    if (!text) return
    copyRequested(text)
  }

  function resetScale() {
    fullScale = scaleStops[0]
  }

  function expandScale(value) {
    // Either reading ranges the entire cluster upward. Keeping this latch on
    // the overlay ensures both dials always describe the same scale.
    for (var i = 0; i < scaleStops.length; i++) {
      if (value <= scaleStops[i] * 0.92) {
        if (scaleStops[i] > fullScale) fullScale = scaleStops[i]
        return
      }
    }
    fullScale = scaleStops[scaleStops.length - 1]
  }

  onRunningChanged: if (running) resetScale()
  onScaleStopsChanged: resetScale()
  onLeftValueChanged: expandScale(leftValue)
  onRightValueChanged: expandScale(rightValue)

  Behavior on fullScale {
    NumberAnimation { duration: Style.duration(400); easing.type: Easing.OutCubic }
  }

  // The scrim below is a fixed near-black regardless of theme, so text and
  // ticks on it need a fixed light palette, not the themed bar.foreground.
  readonly property color onScrim: "white"
  readonly property color onScrimDim: Qt.rgba(1, 1, 1, 0.55)
  readonly property color onScrimUrgent: "#ff6b6b"

  visible: open
  // The window is instantiated hidden, so re-acquire focus after mapping and
  // fire the ignition sweep once the surface is actually on screen.
  onOpenChanged: {
    if (open) Qt.callLater(function() {
      if (!root.open) return
      keyCatcher.forceActiveFocus()
      leftDial.ignite()
      rightDial.ignite()
    })
    else root.detailItem = null
  }
  anchors { top: true; bottom: true; left: true; right: true }
  color: "transparent"
  exclusionMode: ExclusionMode.Ignore
  WlrLayershell.namespace: root.layerNamespace
  WlrLayershell.layer: WlrLayer.Overlay
  WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive

  // Deep scrim: with no card behind them, the floating dials need the
  // backdrop to carry the contrast on any wallpaper, like the near-black
  // panel behind a real cluster.
  Rectangle {
    anchors.fill: parent
    color: Qt.rgba(0, 0, 0, 0.78)

    MouseArea {
      anchors.fill: parent
      onClicked: root.closeRequested()
    }
  }

  Item {
    id: keyCatcher
    anchors.fill: parent
    focus: true

    Keys.onEscapePressed: root.closeRequested()
    Keys.onReturnPressed: if (!root.running) root.runAgainRequested()
    Keys.onEnterPressed: if (!root.running) root.runAgainRequested()

    Item {
      id: cluster
      anchors.centerIn: parent
      width: content.implicitWidth
      height: content.implicitHeight
      scale: 1

      // Swallow clicks so only the scrim outside the cluster dismisses.
      MouseArea { anchors.fill: parent; onClicked: {} }

      ColumnLayout {
        id: content
        anchors.fill: parent
        spacing: Style.space(16)

        Text {
          textFormat: Text.PlainText
          visible: root.title !== ""
          text: root.title.toUpperCase()
          color: root.onScrimDim
          font.family: root.fontFamily
          font.pixelSize: Style.font.subtitle
          font.bold: true
          font.letterSpacing: 2
          Layout.fillWidth: true
          horizontalAlignment: Text.AlignHCenter
        }

        Row {
          spacing: Style.space(48)
          Layout.alignment: Qt.AlignHCenter

          SpeedDial {
            id: leftDial
            label: root.leftLabel
            value: root.leftValue
            live: root.leftLive
          }

          SpeedDial {
            id: rightDial
            label: root.rightLabel
            value: root.rightValue
            live: root.rightLive
          }
        }

        // Centered on the dial pair. Fades rather than unmounts while a run
        // is in flight, so the cluster never shifts.
        Button {
          text: Commons.I18n.t("speedtest.runAgain")
          tooltipText: root.runAgainTooltip
          bordered: true
          enabled: !root.running
          opacity: root.running ? 0 : 1
          foreground: root.onScrim
          fontFamily: root.fontFamily
          fontSize: Style.font.bodySmall
          horizontalPadding: Style.space(14)
          verticalPadding: Style.space(4)
          Layout.alignment: Qt.AlignHCenter
          onClicked: root.runAgainRequested()

          Behavior on opacity {
            NumberAnimation { duration: Style.duration(240); easing.type: Easing.OutCubic }
          }
        }

        Text {
          textFormat: Text.PlainText
          visible: root.failed
          text: root.error
          color: root.onScrimUrgent
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.Wrap
          Layout.fillWidth: true
          Layout.maximumWidth: Style.space(440)
          horizontalAlignment: Text.AlignHCenter
        }

        ColumnLayout {
          Layout.fillWidth: true
          Layout.maximumWidth: root.width * 0.80
          Layout.alignment: Qt.AlignHCenter
          spacing: Style.space(10)
          visible: root.historyTitle !== "" || root.historyItems.length > 0 || root.noHistoryText !== ""

          RowLayout {
            Layout.fillWidth: true
            spacing: Style.space(8)
            visible: root.historyTitle !== "" || root.detailItem !== null

            Button {
              visible: root.detailItem !== null
              text: "← " + root.backText
              bordered: true
              foreground: root.onScrim
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              horizontalPadding: Style.space(10)
              verticalPadding: Style.space(2)
              onClicked: root.detailItem = null
            }

            Text {
              textFormat: Text.PlainText
              text: root.detailItem ? (root.detailItem.time || "") : root.historyTitle
              color: root.onScrimDim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              font.letterSpacing: root.detailItem ? 0 : 1.5
              Layout.fillWidth: true
              elide: Text.ElideRight
            }

            Button {
              visible: root.detailItem === null && root.historyItems.length > 0 && !root.running
              text: root.clearHistoryText
              bordered: true
              foreground: root.onScrim
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              horizontalPadding: Style.space(10)
              verticalPadding: Style.space(2)
              onClicked: root.clearHistoryRequested()
            }
          }

          Text {
            textFormat: Text.PlainText
            visible: root.detailItem === null && root.historyItems.length === 0 && root.noHistoryText !== ""
            text: root.noHistoryText
            color: root.onScrimDim
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            horizontalAlignment: Text.AlignHCenter
            Layout.fillWidth: true
          }

          ListView {
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(contentHeight, Style.space(480))
            visible: root.detailItem === null
            model: root.historyItems.slice(0, 8)
            clip: true
            spacing: Style.space(8)
            boundsBehavior: Flickable.StopAtBounds

            delegate: Rectangle {
              required property var modelData
              required property int index
              width: ListView.view.width
              readonly property real fillHeight: ListView.view.count > 0 && ListView.view.count <= 2
                ? Math.floor((Style.space(480) - ListView.view.spacing * (ListView.view.count - 1)) / ListView.view.count)
                : 0
              implicitHeight: Math.max(cardContent.implicitHeight + Style.space(48), Math.max(Style.space(220), fillHeight))
              radius: Style.cornerRadius
              color: cardMouse.containsMouse ? Qt.rgba(1, 1, 1, 0.12) : Qt.rgba(1, 1, 1, index === 0 ? 0.08 : 0.04)
              border.width: 1
              border.color: Qt.rgba(1, 1, 1, cardMouse.containsMouse ? 0.18 : (index === 0 ? 0.12 : 0.07))

              MouseArea {
                id: cardMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.detailItem = modelData
              }

              Column {
                id: cardContent
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.margins: Style.space(18)
                spacing: Style.space(12)

                RowLayout {
                  width: parent.width
                  spacing: Style.space(8)

                  Text {
                    textFormat: Text.PlainText
                    text: "󰥔 " + (modelData.time || "")
                    color: root.onScrimDim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    Layout.fillWidth: true
                    elide: Text.ElideRight
                  }

                  Text {
                    textFormat: Text.PlainText
                    text: "󰇚 " + (modelData.download || "--")
                    color: Commons.Color.accent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.bold: true
                  }

                  Text {
                    textFormat: Text.PlainText
                    text: "󰕒 " + (modelData.upload || "--")
                    color: root.onScrim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.bold: true
                  }

                  Rectangle {
                    implicitWidth: Style.space(24)
                    implicitHeight: Style.space(24)
                    radius: Style.space(6)
                    color: deleteMouse.containsMouse ? Qt.rgba(1, 0.35, 0.35, 0.18) : "transparent"

                    Text {
                      anchors.centerIn: parent
                      textFormat: Text.PlainText
                      text: "󰆴"
                      color: deleteMouse.containsMouse ? "#ff8080" : root.onScrimDim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                    }

                    MouseArea {
                      id: deleteMouse
                      anchors.fill: parent
                      hoverEnabled: true
                      cursorShape: Qt.PointingHandCursor
                      onClicked: function(mouse) {
                        mouse.accepted = true
                        var ts = modelData.timestamp || ""
                        if (root.detailItem && String(root.detailItem.timestamp || "") === String(ts)) root.detailItem = null
                        root.deleteHistoryRequested(ts)
                      }
                    }

                    PanelToolTip { visible: deleteMouse.containsMouse; text: root.deleteText; fontFamily: root.fontFamily }
                  }
                }

                Flow {
                  width: parent.width
                  spacing: Style.space(6)

                  Repeater {
                    model: {
                      var items = []
                      if (modelData.ping) items.push({ icon: "󱎫", label: root.pingLabel, value: modelData.ping })
                      if (modelData.packetLoss) items.push({ icon: "󰀦", label: root.packetLossLabel, value: modelData.packetLoss })
                      if (modelData.publicIp) items.push({ icon: "󰩟", label: root.publicIpLabel, value: modelData.publicIp })
                      if (modelData.localIp) items.push({ icon: "󰌗", label: root.localIpLabel, value: modelData.localIp })
                      if (modelData.provider) items.push({ icon: "󰒢", label: root.providerLabel, value: modelData.provider })
                      if (modelData.asn) items.push({ icon: "󰖟", label: root.asnLabel, value: modelData.asn })
                      if (modelData.asnPrefixes) items.push({ icon: "󰩠", label: root.asnPrefixesLabel, value: modelData.asnPrefixes })
                      if (modelData.city || modelData.country) items.push({ icon: "󰍎", label: "", value: [modelData.city, modelData.country].filter(function(x){ return !!x }).join(", ") })
                      if (modelData.wifiStandard || modelData.wifiBand) items.push({ icon: "󰖩", label: "", value: [modelData.wifiStandard, modelData.wifiBand].filter(function(x){ return !!x }).join(" · ") })
                      if (modelData.linkSpeed) items.push({ icon: "󰓅", label: "", value: modelData.linkSpeed })
                      if (modelData.server) items.push({ icon: "󰒍", label: root.serverLabel, value: modelData.server })
                      if (modelData.connection) items.push({ icon: "󰌘", label: "", value: modelData.connection })
                      return items
                    }

                    delegate: Rectangle {
                      required property var modelData
                      implicitWidth: chipRow.implicitWidth + Style.space(12)
                      implicitHeight: chipRow.implicitHeight + Style.space(8)
                      radius: Style.space(6)
                      color: Qt.rgba(1, 1, 1, 0.05)
                      border.width: 1
                      border.color: Qt.rgba(1, 1, 1, 0.06)

                      Row {
                        id: chipRow
                        anchors.centerIn: parent
                        spacing: Style.space(4)

                        Text {
                          textFormat: Text.PlainText
                          visible: !!(modelData.icon)
                          text: modelData.icon || ""
                          color: root.onScrimDim
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                        }

                        Text {
                          textFormat: Text.PlainText
                          visible: !!modelData.label
                          text: modelData.label
                          color: root.onScrimDim
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                        }

                        Text {
                          textFormat: Text.PlainText
                          text: modelData.value || ""
                          color: root.onScrim
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                          width: Math.min(implicitWidth, Style.space(220))
                          elide: Text.ElideRight
                          maximumLineCount: 1
                        }
                      }
                    }
                  }
                }
              }
            }
          }

          ColumnLayout {
            visible: root.detailItem !== null
            Layout.fillWidth: true
            spacing: Style.space(12)

            Rectangle {
              Layout.fillWidth: true
              implicitHeight: detailSummary.implicitHeight + Style.space(20)
              radius: Style.cornerRadius
              color: Qt.rgba(1, 1, 1, 0.06)
              border.width: 1
              border.color: Qt.rgba(1, 1, 1, 0.08)

              Column {
                id: detailSummary
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.margins: Style.space(12)
                spacing: Style.space(10)

                RowLayout {
                  width: parent.width
                  spacing: Style.space(12)

                  Column {
                    Layout.fillWidth: true
                    spacing: Style.space(2)
                    Text {
                      id: detailDownValue
                      textFormat: Text.PlainText
                      text: root.detailItem ? root.detailItem.download : ""
                      color: Commons.Color.accent
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.title
                      font.bold: true
                      MouseArea { id: downCopyMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.copyText(root.detailItem ? root.detailItem.download : "") }
                      PanelToolTip { visible: downCopyMouse.containsMouse; text: root.downloadLabel + ": " + (root.detailItem ? root.detailItem.download : "") + "\n" + root.copyHint; fontFamily: root.fontFamily }
                    }
                    Text { textFormat: Text.PlainText; text: "↓ " + root.downloadLabel; color: root.onScrimDim; font.family: root.fontFamily; font.pixelSize: Style.font.caption }
                  }

                  Column {
                    Layout.fillWidth: true
                    spacing: Style.space(2)
                    Text {
                      id: detailUpValue
                      textFormat: Text.PlainText
                      text: root.detailItem ? root.detailItem.upload : ""
                      color: root.onScrim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.title
                      font.bold: true
                      MouseArea { id: upCopyMouse; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: root.copyText(root.detailItem ? root.detailItem.upload : "") }
                      PanelToolTip { visible: upCopyMouse.containsMouse; text: root.uploadLabel + ": " + (root.detailItem ? root.detailItem.upload : "") + "\n" + root.copyHint; fontFamily: root.fontFamily }
                    }
                    Text { textFormat: Text.PlainText; text: "↑ " + root.uploadLabel; color: root.onScrimDim; font.family: root.fontFamily; font.pixelSize: Style.font.caption }
                  }
                }

                Flow {
                  width: parent.width
                  spacing: Style.space(6)

                  Repeater {
                    model: {
                      if (!root.detailItem) return []
                      var d = root.detailItem
                      var items = []
                      if (d.downloadPeak) items.push({ icon: "󰇚", label: root.peakLabel + " ↓", value: d.downloadPeak })
                      if (d.uploadPeak) items.push({ icon: "󰕒", label: root.peakLabel + " ↑", value: d.uploadPeak })
                      if (d.downloadAvg) items.push({ icon: "󰇚", label: root.avgLabel + " ↓", value: d.downloadAvg })
                      if (d.uploadAvg) items.push({ icon: "󰕒", label: root.avgLabel + " ↑", value: d.uploadAvg })
                      if (d.ping) items.push({ icon: "󱎫", label: root.pingLabel, value: d.ping })
                      if (d.packetLoss) items.push({ icon: "󰀦", label: root.packetLossLabel, value: d.packetLoss })
                      if (d.publicIp) items.push({ icon: "󰩟", label: root.publicIpLabel, value: d.publicIp })
                      if (d.localIp) items.push({ icon: "󰌗", label: root.localIpLabel, value: d.localIp })
                      if (d.provider) items.push({ icon: "󰒢", label: root.providerLabel, value: d.provider })
                      if (d.asn) items.push({ icon: "󰖟", label: root.asnLabel, value: d.asn })
                      if (d.asnPrefixes) items.push({ icon: "󰩠", label: root.asnPrefixesLabel, value: d.asnPrefixes })
                      if (d.city || d.country) items.push({ icon: "󰍎", label: "", value: [d.city, d.country].filter(function(x){ return !!x }).join(", ") })
                      if (d.server) items.push({ icon: "󰒍", label: root.serverLabel, value: d.server })
                      if (d.connection) items.push({ icon: "󰌘", label: "", value: d.connection })
                      if (d.interfaceName) items.push({ icon: "󰈀", label: "", value: d.interfaceName })
                      if (d.wifiStandard || d.wifiBand) items.push({ icon: "󰖩", label: "", value: [d.wifiStandard, d.wifiBand].filter(function(x){ return !!x }).join(" · ") })
                      if (d.wifiSignal !== undefined && d.wifiSignal >= 0) items.push({ icon: "󰤥", label: "Wi-Fi", value: d.wifiSignal + "%" })
                      if (d.linkSpeed) items.push({ icon: "󰓅", label: "Link", value: d.linkSpeed })
                      if (d.duration) items.push({ icon: "󰔛", label: root.durationLabel, value: d.duration })
                      return items
                    }

                    delegate: Rectangle {
                      required property var modelData
                      implicitWidth: detailChip.implicitWidth + Style.space(12)
                      implicitHeight: detailChip.implicitHeight + Style.space(8)
                      radius: Style.space(6)
                      color: chipMouse.containsMouse ? Qt.rgba(1, 1, 1, 0.10) : Qt.rgba(1, 1, 1, 0.05)
                      border.width: 1
                      border.color: Qt.rgba(1, 1, 1, chipMouse.containsMouse ? 0.14 : 0.06)

                      Row {
                        id: detailChip
                        anchors.centerIn: parent
                        spacing: Style.space(4)
                        Text { textFormat: Text.PlainText; visible: !!(modelData.icon); text: modelData.icon || ""; color: root.onScrimDim; font.family: root.fontFamily; font.pixelSize: Style.font.caption }
                        Text { textFormat: Text.PlainText; visible: !!modelData.label; text: modelData.label; color: root.onScrimDim; font.family: root.fontFamily; font.pixelSize: Style.font.caption }
                        Text { textFormat: Text.PlainText; text: modelData.value || ""; color: root.onScrim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; width: Math.min(implicitWidth, Style.space(260)); elide: Text.ElideRight; maximumLineCount: 1 }
                      }

                      MouseArea {
                        id: chipMouse
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.copyText(modelData.value || "")
                      }

                      PanelToolTip {
                        visible: chipMouse.containsMouse
                        text: (modelData.label ? (modelData.label + ": ") : "") + (modelData.value || "") + "\n" + root.copyHint
                        fontFamily: root.fontFamily
                      }
                    }
                  }
                }
              }
            }

            Rectangle {
              Layout.fillWidth: true
              visible: {
                if (!root.detailItem || !root.detailItem.linkSpeed) return false
                var m = /([0-9]+(?:\.[0-9]+)?)/.exec(String(root.detailItem.linkSpeed))
                return !!m
              }
              implicitHeight: 92
              radius: Style.cornerRadius
              color: Qt.rgba(1, 1, 1, 0.04)
              border.width: 1
              border.color: Qt.rgba(1, 1, 1, 0.06)

              Column {
                anchors.fill: parent
                anchors.margins: Style.space(10)
                spacing: Style.space(8)

                Text { textFormat: Text.PlainText; text: "󰓅 " + root.downloadLabel + " vs Link"; color: root.onScrimDim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }

                RowLayout {
                  id: linkCompareRow
                  width: parent.width
                  spacing: Style.space(8)

                  property real linkMbps: {
                    if (!root.detailItem || !root.detailItem.linkSpeed) return 0
                    var m = /([0-9]+(?:\.[0-9]+)?)/.exec(String(root.detailItem.linkSpeed))
                    return m ? parseFloat(m[1]) : 0
                  }
                  property real downMbps: root.detailItem ? (root.detailItem.downloadValue || 0) : 0
                  property real maxMbps: Math.max(linkMbps, downMbps, 1)

                  Column {
                    Layout.fillWidth: true
                    spacing: Style.space(4)
                    Text { textFormat: Text.PlainText; text: "Link " + (root.detailItem ? root.detailItem.linkSpeed : ""); color: root.onScrimDim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; elide: Text.ElideRight; width: parent.width }
                    Rectangle { width: parent.width; height: 8; radius: 4; color: Qt.rgba(1,1,1,0.08)
                      Rectangle { width: parent.width * Math.min(1, linkCompareRow.linkMbps / linkCompareRow.maxMbps); height: parent.height; radius: 4; color: Qt.rgba(1,1,1,0.45) }
                    }
                    Text { textFormat: Text.PlainText; text: "↓ " + (root.detailItem ? root.detailItem.download : ""); color: Commons.Color.accent; font.family: root.fontFamily; font.pixelSize: Style.font.caption; elide: Text.ElideRight; width: parent.width }
                    Rectangle { width: parent.width; height: 8; radius: 4; color: Qt.rgba(1,1,1,0.08)
                      Rectangle { width: parent.width * Math.min(1, linkCompareRow.downMbps / linkCompareRow.maxMbps); height: parent.height; radius: 4; color: Commons.Color.accent }
                    }
                  }
                }
              }
            }

            Rectangle {
              Layout.fillWidth: true
              visible: root.detailItem && root.detailItem.downloadSamples && root.detailItem.downloadSamples.length > 0
              implicitHeight: 120
              radius: Style.cornerRadius
              color: Qt.rgba(1, 1, 1, 0.04)
              border.width: 1
              border.color: Qt.rgba(1, 1, 1, 0.06)

              Column {
                anchors.fill: parent
                anchors.margins: Style.space(10)
                spacing: Style.space(6)

                Text { textFormat: Text.PlainText; text: "↓ " + root.downloadLabel + " " + root.samplesLabel; color: root.onScrimDim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }

                Row {
                  id: downChart
                  width: parent.width
                  height: parent.height - 20
                  spacing: 2
                  property var samples: root.detailItem ? (root.detailItem.downloadSamples || []) : []
                  property real maxVal: {
                    var m = 1
                    for (var i = 0; i < samples.length; i++) if (samples[i] > m) m = samples[i]
                    return m
                  }
                  Repeater {
                    model: downChart.samples
                    delegate: Rectangle {
                      required property var modelData
                      required property int index
                      width: Math.max(2, (downChart.width - (downChart.samples.length - 1) * downChart.spacing) / Math.max(1, downChart.samples.length))
                      height: Math.max(2, downChart.height * (modelData / downChart.maxVal))
                      y: downChart.height - height
                      radius: 2
                      color: Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.85)
                    }
                  }
                }
              }
            }

            Rectangle {
              Layout.fillWidth: true
              visible: root.detailItem && root.detailItem.uploadSamples && root.detailItem.uploadSamples.length > 0
              implicitHeight: 120
              radius: Style.cornerRadius
              color: Qt.rgba(1, 1, 1, 0.04)
              border.width: 1
              border.color: Qt.rgba(1, 1, 1, 0.06)

              Column {
                anchors.fill: parent
                anchors.margins: Style.space(10)
                spacing: Style.space(6)

                Text { textFormat: Text.PlainText; text: "↑ " + root.uploadLabel + " " + root.samplesLabel; color: root.onScrimDim; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true }

                Row {
                  id: upChart
                  width: parent.width
                  height: parent.height - 20
                  spacing: 2
                  property var samples: root.detailItem ? (root.detailItem.uploadSamples || []) : []
                  property real maxVal: {
                    var m = 1
                    for (var i = 0; i < samples.length; i++) if (samples[i] > m) m = samples[i]
                    return m
                  }
                  Repeater {
                    model: upChart.samples
                    delegate: Rectangle {
                      required property var modelData
                      required property int index
                      width: Math.max(2, (upChart.width - (upChart.samples.length - 1) * upChart.spacing) / Math.max(1, upChart.samples.length))
                      height: Math.max(2, upChart.height * (modelData / upChart.maxVal))
                      y: upChart.height - height
                      radius: 2
                      color: Qt.rgba(1, 1, 1, 0.75)
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }

  // One floating cluster dial: an open 270° scale with the gap at the
  // bottom, a faint tick ring, a glowing accent value arc, a hubless needle
  // that fades toward the pivot, and a digital readout in the middle. All
  // writes to the needle funnel through `shown` so the ignition sweep and
  // live readings share one animation.
  component SpeedDial: Item {
    id: dial

    required property string label
    required property real value
    required property bool live

    readonly property real diameter: Style.space(210)
    // 0° = 3 o'clock, increasing clockwise (PathAngleArc's convention).
    readonly property real dialStart: 135
    readonly property real dialSweep: 270
    readonly property int tickCount: 46
    readonly property real arcWidth: Style.space(4)
    readonly property real arcRadius: diameter / 2 - arcWidth
    readonly property color trackColor: Qt.rgba(1, 1, 1, 0.14)
    readonly property color minorTickColor: Qt.rgba(1, 1, 1, 0.12)
    readonly property color majorTickColor: Qt.rgba(1, 1, 1, 0.3)
    // The dial that isn't measuring yet sits dimmed until it gets a figure.
    readonly property bool engaged: live || value > 0

    property real shown: 0
    // The digital readout stays on the real figure while the ignition sweep
    // drives the needle -- a cluster sweeps its gauges, not its numerals.
    readonly property real reading: ignition.running ? value : shown
    readonly property real fullScale: root.fullScale
    readonly property real fraction: fullScale > 0 ? Math.max(0, Math.min(1, shown / fullScale)) : 0
    readonly property bool arcVisible: fraction > 0.004

    width: diameter
    height: diameter
    opacity: engaged ? 1 : 0.5

    Behavior on opacity {
      NumberAnimation { duration: Style.duration(240); easing.type: Easing.OutCubic }
    }

    // Live readings land once a second; glide between them rather than snap.
    Behavior on shown {
      enabled: !ignition.running
      NumberAnimation { duration: Style.duration(600); easing.type: Easing.OutCubic }
    }

    onValueChanged: {
      if (!ignition.running) shown = value
    }

    function ignite() {
      ignition.restart()
    }

    // Car-cluster power-on: needle sweeps to full scale and falls back before
    // the live figures take over.
    SequentialAnimation {
      id: ignition
      NumberAnimation { target: dial; property: "shown"; to: dial.fullScale; duration: Style.duration(550); easing.type: Easing.InOutCubic }
      NumberAnimation { target: dial; property: "shown"; to: 0; duration: Style.duration(650); easing.type: Easing.OutCubic }
      onFinished: dial.shown = dial.value
    }

    Shape {
      anchors.fill: parent
      preferredRendererType: Shape.CurveRenderer

      // Track: the full scale, always visible, dim.
      ShapePath {
        strokeWidth: dial.arcWidth
        strokeColor: dial.trackColor
        fillColor: "transparent"
        capStyle: ShapePath.RoundCap

        PathAngleArc {
          centerX: dial.width / 2
          centerY: dial.height / 2
          radiusX: dial.arcRadius
          radiusY: dial.arcRadius
          startAngle: dial.dialStart
          sweepAngle: dial.dialSweep
        }
      }

      // Soft under-glow beneath the value arc, standing in for the backlit
      // ring of a real cluster. Both arcs go transparent at rest, or their
      // round caps would leave a stray dot at the foot of the scale.
      ShapePath {
        strokeWidth: dial.arcWidth * 3
        strokeColor: dial.arcVisible ? Qt.rgba(Commons.Color.accent.r, Commons.Color.accent.g, Commons.Color.accent.b, 0.18) : "transparent"
        fillColor: "transparent"
        capStyle: ShapePath.RoundCap

        PathAngleArc {
          centerX: dial.width / 2
          centerY: dial.height / 2
          radiusX: dial.arcRadius
          radiusY: dial.arcRadius
          startAngle: dial.dialStart
          sweepAngle: dial.dialSweep * dial.fraction
        }
      }

      // Value: fills behind the needle.
      ShapePath {
        strokeWidth: dial.arcWidth
        strokeColor: dial.arcVisible ? Commons.Color.accent : "transparent"
        fillColor: "transparent"
        capStyle: ShapePath.RoundCap

        PathAngleArc {
          centerX: dial.width / 2
          centerY: dial.height / 2
          radiusX: dial.arcRadius
          radiusY: dial.arcRadius
          startAngle: dial.dialStart
          sweepAngle: dial.dialSweep * dial.fraction
        }
      }
    }

    // Faint tick ring just inside the arc; every fifth tick is a major.
    Repeater {
      model: dial.tickCount

      Item {
        required property int index
        readonly property bool major: index % 5 === 0

        anchors.fill: parent
        rotation: dial.dialStart + (index / (dial.tickCount - 1)) * dial.dialSweep - 270

        Rectangle {
          anchors.horizontalCenter: parent.horizontalCenter
          y: dial.arcWidth * 2 + (parent.major ? 0 : Style.space(2))
          width: parent.major ? Math.max(2, Style.space(2)) : 1
          height: parent.major ? Style.space(10) : Style.space(6)
          radius: width / 2
          color: parent.major ? dial.majorTickColor : dial.minorTickColor
        }
      }
    }

    // Hubless needle: a slender sliver that fades out toward the pivot, so
    // it reads as floating like the rest of the cluster.
    Item {
      anchors.fill: parent
      rotation: dial.dialStart + dial.fraction * dial.dialSweep - 270

      Rectangle {
        anchors.horizontalCenter: parent.horizontalCenter
        y: dial.arcWidth * 2 + Style.space(10)
        width: Math.max(2, Style.space(3))
        height: dial.diameter * 0.32
        radius: width / 2

        gradient: Gradient {
          GradientStop { position: 0.0; color: Commons.Color.accent }
          GradientStop { position: 0.55; color: Commons.Color.accent }
          GradientStop { position: 1.0; color: "transparent" }
        }
      }
    }

    Column {
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: parent.verticalCenter
      anchors.topMargin: Style.space(14)
      spacing: 0

      Text {
        textFormat: Text.PlainText
        anchors.horizontalCenter: parent.horizontalCenter
        // Written in the interface language's decimal separator and digits.
        text: Commons.I18n.formatNumber(dial.reading, dial.reading < 10 ? 1 : 0)
        color: root.onScrim
        font.family: root.fontFamily
        font.pixelSize: Style.font.display
        font.bold: true
      }

      Text {
        textFormat: Text.PlainText
        anchors.horizontalCenter: parent.horizontalCenter
        text: root.unit
        color: root.onScrimDim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    // The 90° gap at the bottom of the scale is where a cluster prints its
    // unit; here it names the direction.
    Text {
      textFormat: Text.PlainText
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.bottom: parent.bottom
      text: dial.label
      color: root.onScrimDim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
      font.bold: true
      font.letterSpacing: 1.5
    }
  }
}
