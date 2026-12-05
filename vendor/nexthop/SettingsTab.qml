pragma ComponentBehavior: Bound

import QtQuick
import qs.Commons
import qs.Ui

// Quality monitoring settings for the embedded Nexthop view.
Column {
  id: tab

  required property var panel

  spacing: Style.space(12)

  readonly property bool canWrite: !!(panel && typeof panel.setQualitySetting === "function")

  function put(key, value) {
    if (!canWrite) return
    panel.setQualitySetting(key, value)
  }

  function get(key, fallback) {
    if (panel && typeof panel.qualitySetting === "function")
      return panel.qualitySetting(key, fallback)
    return fallback
  }

  Text {
    textFormat: Text.PlainText
    text: "QUALITY MONITORING"
    color: tab.panel.dim
    font.family: tab.panel.fontFamily
    font.pixelSize: Style.font.caption
    font.letterSpacing: 1
  }

  component Row_: Item {
    id: row
    required property string label
    required property string detail
    required property bool value
    required property string settingKey

    width: parent ? parent.width : 0
    height: Math.max(texts.implicitHeight, sw.implicitHeight)

    Column {
      id: texts
      width: parent.width - sw.width - Style.space(14)
      spacing: Style.space(2)
      anchors.verticalCenter: parent.verticalCenter

      Text {
        textFormat: Text.PlainText
        text: row.label
        color: tab.panel.fg
        font.family: tab.panel.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
      Text {
        textFormat: Text.PlainText
        width: parent.width
        wrapMode: Text.WordWrap
        text: row.detail
        color: tab.panel.dim
        font.family: tab.panel.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    ToggleSwitch {
      id: sw
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      checked: row.value
      interactive: tab.canWrite
      foreground: tab.panel.fg
      onToggled: tab.put(row.settingKey, !row.value)
    }
  }

  Row_ {
    label: "Enable quality monitoring"
    detail: "Runs the local Nexthop daemon to measure latency, loss, route changes, and connection quality. Off by default."
    value: tab.get("qualityMonitoringEnabled", false)
    settingKey: "qualityMonitoringEnabled"
  }

  PanelSeparator { width: parent.width }

  Row_ {
    label: "Go easy on phone hotspots"
    detail: "When the connection comes from a phone, pause hourly speed checks and ask twice before a full test."
    value: tab.get("meteredCare", true)
    settingKey: "meteredCare"
  }

  PanelSeparator { width: parent.width }

  Row_ {
    label: "Measure speed automatically"
    detail: "A small download every hour so the Speed score means something. Off by default for privacy."
    value: tab.get("contentSpeed", false)
    settingKey: "contentSpeed"
  }

  PanelSeparator { width: parent.width }

  Row_ {
    label: "Notify on outages"
    detail: "A desktop notification when the connection drops and when it returns."
    value: tab.get("notifyOutage", true)
    settingKey: "notifyOutage"
  }

  PanelSeparator { width: parent.width }

  Row_ {
    label: "Tell me about updates"
    detail: "Once a day asks the Nexthop repository whether a newer version exists. Off by default for privacy."
    value: tab.get("updateCheck", false)
    settingKey: "updateCheck"
  }

  PanelSeparator { width: parent.width }

  Text {
    textFormat: Text.PlainText
    text: "ABOUT"
    color: tab.panel.dim
    font.family: tab.panel.fontFamily
    font.pixelSize: Style.font.caption
    font.letterSpacing: 1
  }

  Text {
    textFormat: Text.PlainText
    width: parent.width
    wrapMode: Text.WordWrap
    text: "Quality monitoring is powered by Nexthop (vendored) by Extreme Labs / x3me. Settings are saved in the Network Plus plugin config."
    color: tab.panel.dim
    font.family: tab.panel.fontFamily
    font.pixelSize: Style.font.caption
  }
}
