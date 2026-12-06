pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Embedded Settings view for Network Plus.
// Matches the embedded sub-view architecture of NexthopView and TracerouteView:
// Back header + icon tab strip + grouped surface cards inside a bounded scroll viewport.
Column {
  id: root

  // Host provides these.
  property var bar: null
  property var strings: null
  property var host: null
  property var hostPanel: null
  property var pathService: null
  signal closeRequested()

  function handleBack() {
    if (activeTab === "vendor" && activeVendorTab === "traceroute" && trSettingsTab.handleBack())
      return true
    return false
  }

  spacing: Style.space(12)

  function tr(key, fallback) {
    return (strings && typeof strings.t === "function") ? strings.t(key) : fallback
  }

  readonly property color fg: bar ? bar.foreground : Commons.Color.popups.text
  readonly property color dim: Commons.Color.muted
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color warnTone: "#e0af68"
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  readonly property string activeTab: host ? host.configTab : "visibility"
  readonly property string activeVendorTab: host ? host.vendorConfigTab : "speedtest"
  readonly property bool inputActive: ipField.activeFocus || prefixField.activeFocus
    || gwField.activeFocus || dnsField.activeFocus
    || dnsNameField.activeFocus || dns1Field.activeFocus || dns2Field.activeFocus
    || (activeTab === "vendor" && activeVendorTab === "traceroute" && trSettingsTab.inputActive)

  property string dnsEditId: ""
  property string dnsNameInput: ""
  property string dns1Input: ""
  property string dns2Input: ""
  property string dnsFormError: ""
  property string confirmingDeleteDnsId: ""

  function resetCustomDnsForm() {
    dnsEditId = ""
    dnsNameInput = ""
    dns1Input = ""
    dns2Input = ""
    dnsFormError = ""
  }

  function editCustomDnsProfile(profile) {
    if (!profile) return
    confirmingDeleteDnsId = ""
    dnsEditId = String(profile.id || "")
    dnsNameInput = String(profile.name || "")
    dns1Input = String(profile.dns1 || "")
    dns2Input = String(profile.dns2 || "")
    dnsFormError = ""
    bodyFlick.contentY = 0
  }

  function submitCustomDnsForm() {
    if (!host) return
    var res = host.saveCustomDnsProfile(dnsEditId, dnsNameInput, dns1Input, dns2Input)
    if (!res || !res.ok) {
      dnsFormError = (res && res.error) ? res.error : tr("network.dnsCustomInvalid", "Invalid DNS address")
      return
    }
    resetCustomDnsForm()
  }

  readonly property var tabs: [
    { id: "visibility", label: root.tr("network.visibleInfo", "Visible information"), icon: "󰈈" },
    { id: "network",    label: root.tr("network.networkConfig", "Network"),           icon: "󰛳" },
    { id: "customdns",  label: root.tr("network.customDnsTab", "Custom DNS"),         icon: "󰖟" },
    { id: "vendor",     label: root.tr("network.vendorTab", "Vendor"),                icon: "󰏖" }
  ]

  readonly property var vendorTabs: [
    { id: "speedtest",  label: root.tr("network.speedTestPrivacy", "Speed Test"), icon: "󰓅" },
    { id: "quality",    label: root.tr("network.quality", "Quality"),             icon: "󰋼" },
    { id: "traceroute", label: root.tr("network.tracerouteTitle", "Traceroute"),  icon: "󰇘" }
  ]

  readonly property string missingBaseDeps: {
    if (!host) return ""
    var parts = []
    if (host.depMissing("nmcli")) parts.push("nmcli")
    if (host.depMissing("ip")) parts.push("ip")
    if (host.depMissing("jq")) parts.push("jq")
    return parts.join(", ")
  }

  readonly property string missingSpeedDeps: {
    if (!host) return ""
    var parts = []
    if (host.depMissing("curl")) parts.push("curl")
    if (host.depMissing("python3")) parts.push("python3")
    return parts.join(", ")
  }

  readonly property real headerReserve: headerRow.implicitHeight + tabStrip.implicitHeight
    + (baseDepBanner.visible ? baseDepBanner.implicitHeight + root.spacing : 0)
    + (vendorTabBar.visible ? vendorTabBar.implicitHeight + root.spacing : 0)
    + root.spacing * 2 + Style.space(8)
  readonly property real maxBodyHeight: {
    var avail = hostPanel && hostPanel.availableCardHeight > 0
      ? hostPanel.availableCardHeight - hostPanel.verticalContentInset - headerReserve
      : Style.space(520)
    return Math.max(Style.space(220), avail)
  }

  // ---- Header (matches NexthopView & TracerouteView) -----------------------
  RowLayout {
    id: headerRow
    width: parent.width
    spacing: Style.space(8)

    Button {
      text: root.tr("network.settingsBack", "Back")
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
      text: root.tr("network.settings", "Settings")
      color: root.fg
      font.family: root.fontFamily
      font.pixelSize: Style.font.title
      font.bold: true
      elide: Text.ElideRight
    }
  }

  // ---- Missing base dependencies alert -------------------------------------
  NoticeCard {
    id: baseDepBanner
    visible: root.missingBaseDeps !== ""
    width: parent.width
    iconText: "󰀪"
    tone: root.urgent
    text: root.tr("network.baseDepsMissing", "Missing base dependencies: %1").arg(root.missingBaseDeps)
  }

  // ---- Tab strip -----------------------------------------------------------
  Flickable {
    id: tabStrip
    width: parent.width
    height: tabRow.implicitHeight
    contentWidth: tabRow.implicitWidth
    contentHeight: height
    clip: true
    boundsBehavior: Flickable.StopAtBounds

    Row {
      id: tabRow
      spacing: Style.space(6)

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
          verticalPadding: Style.space(5)
          onClicked: {
            if (root.host) root.host.configTab = modelData.id
            bodyFlick.contentY = 0
          }
        }
      }
    }
  }

  // ---- Vendor sub-tab strip (Speed Test / Quality / Traceroute) ------------
  Rectangle {
    id: vendorTabBar
    visible: root.activeTab === "vendor"
    width: parent.width
    radius: Style.cornerRadius
    color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.04)
    border.width: 1
    border.color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.09)
    implicitHeight: vendorTabRow.implicitHeight + Style.space(8)

    RowLayout {
      id: vendorTabRow
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.margins: Style.space(4)
      spacing: Style.space(4)

      Repeater {
        model: root.vendorTabs
        delegate: Button {
          required property var modelData
          readonly property bool selected: root.activeVendorTab === modelData.id
          Layout.fillWidth: true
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
            if (root.host) root.host.vendorConfigTab = modelData.id
            bodyFlick.contentY = 0
          }
        }
      }
    }
  }

  // ---- Scrollable body -----------------------------------------------------
  Item {
    width: parent.width
    implicitHeight: Math.min(bodyCol.implicitHeight, root.maxBodyHeight)
    height: implicitHeight

    Flickable {
      id: bodyFlick
      anchors.fill: parent
      contentWidth: width
      contentHeight: bodyCol.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      interactive: bodyCol.implicitHeight > height + 1

      ScrollBar.vertical: ScrollBar {
        policy: bodyFlick.interactive ? ScrollBar.AsNeeded : ScrollBar.AlwaysOff
      }

      Column {
        id: bodyCol
        width: bodyFlick.width - (bodyFlick.interactive ? Style.space(8) : 0)
        spacing: Style.space(10)

        // ==================== TAB 1: VISIBLE INFORMATION ====================
        Column {
          visible: root.activeTab === "visibility"
          width: parent.width
          spacing: Style.space(10)

          SectionCard {
            title: root.tr("network.settingsSectionMetrics", "METRICS & TRANSFER")

            SettingToggleRow {
              iconText: "󰓅"
              label: root.tr("network.ping", "Ping") + " / " + root.tr("network.packetLoss", "Packet Loss")
              checked: !!(root.host && root.host.cfgShowPing)
              onToggled: if (root.host) { root.host.cfgShowPing = !root.host.cfgShowPing; root.host.saveConfig() }
            }
            CardDivider {}
            SettingToggleRow {
              iconText: "󰇚"
              label: root.tr("network.receiving", "Receiving") + " / " + root.tr("network.sending", "Sending")
              checked: !!(root.host && root.host.cfgShowRates)
              onToggled: if (root.host) { root.host.cfgShowRates = !root.host.cfgShowRates; root.host.saveConfig() }
            }
            CardDivider {}
            SettingToggleRow {
              iconText: "󰛴"
              label: root.tr("network.downloaded", "Downloaded") + " / " + root.tr("network.uploaded", "Uploaded")
              checked: !!(root.host && root.host.cfgShowTransfer)
              onToggled: if (root.host) { root.host.cfgShowTransfer = !root.host.cfgShowTransfer; root.host.saveConfig() }
            }
          }

          SectionCard {
            title: root.tr("network.settingsSectionDetails", "CONNECTION DETAILS")

            SettingToggleRow {
              iconText: "󰩟"
              label: root.tr("network.ipAddress", "IP Address") + " / " + root.tr("network.netmask", "Netmask")
              checked: !!(root.host && root.host.cfgShowIp)
              onToggled: if (root.host) {
                root.host.cfgShowIp = !root.host.cfgShowIp
                root.host.cfgShowNetmask = root.host.cfgShowIp
                root.host.saveConfig()
              }
            }
            CardDivider {}
            SettingToggleRow {
              iconText: "󰑩"
              label: root.tr("network.gateway", "Gateway")
              checked: !!(root.host && root.host.cfgShowGateway)
              onToggled: if (root.host) { root.host.cfgShowGateway = !root.host.cfgShowGateway; root.host.saveConfig() }
            }
            CardDivider {}
            SettingToggleRow {
              iconText: "󰈀"
              label: root.tr("network.interface", "Interface") + " / " + root.tr("network.macAddress", "MAC")
              checked: !!(root.host && root.host.cfgShowInterface)
              onToggled: if (root.host) {
                root.host.cfgShowInterface = !root.host.cfgShowInterface
                root.host.cfgShowMac = root.host.cfgShowInterface
                root.host.saveConfig()
              }
            }
            CardDivider {}
            SettingToggleRow {
              iconText: "󰖟"
              label: root.tr("network.dns", "DNS")
              checked: !!(root.host && root.host.cfgShowDns)
              onToggled: if (root.host) { root.host.cfgShowDns = !root.host.cfgShowDns; root.host.saveConfig() }
            }
            CardDivider {}
            SettingToggleRow {
              iconText: "󰇧"
              label: root.tr("network.egressIp", "Egress IP")
              checked: !!(root.host && root.host.cfgShowEgressIp)
              onToggled: if (root.host) { root.host.cfgShowEgressIp = !root.host.cfgShowEgressIp; root.host.saveConfig() }
            }
          }
        }

        // ==================== TAB 2: NETWORK ================================
        Column {
          visible: root.activeTab === "network"
          width: parent.width
          spacing: Style.space(10)

          SectionCard {
            title: root.tr("network.settingsSectionEgress", "PUBLIC IP LOOKUP")

            SettingToggleRow {
              iconText: "󰇧"
              label: root.tr("network.publicIpLookup", "Fetch public IP (external service)")
              checked: !!(root.host && root.host.cfgEgressFetchEnabled)
              onToggled: if (root.host) {
                root.host.cfgEgressFetchEnabled = !root.host.cfgEgressFetchEnabled
                root.host.saveConfig()
              }
            }

            Button {
              visible: !!(root.host && root.host.cfgEgressFetchEnabled)
              width: parent.width
              text: root.tr("network.egressIpFetch", "Click to fetch")
              iconText: "󰑐"
              bordered: true
              foreground: root.fg
              fontFamily: root.fontFamily
              fontSize: Style.font.caption
              horizontalPadding: Style.space(10)
              verticalPadding: Style.space(6)
              onClicked: if (root.host) root.host.refreshEgressIp(true)
            }
          }

          SectionCard {
            title: root.tr("network.manualIpTitle", "Network settings").toUpperCase()
            contentSpacing: Style.space(10)

            // Interface selector
            Column {
              width: parent.width
              spacing: Style.space(5)

              FieldLabel { text: root.tr("network.configInterface", "Interface to configure") }

              Button {
                width: parent.width
                text: (root.host && root.host.configIface ? root.host.configIface : "--")
                  + (root.host && root.host.configIfaceDropdownOpen ? "  ▴" : "  ▾")
                iconText: "󰛳"
                bordered: true
                active: true
                foreground: root.fg
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                horizontalPadding: Style.space(10)
                verticalPadding: Style.space(6)
                onClicked: if (root.host) {
                  root.host.configIfaceDropdownOpen = !root.host.configIfaceDropdownOpen
                  if (root.host.configIfaceDropdownOpen) root.host.refreshConfigInterfaces()
                }
              }

              Rectangle {
                visible: !!(root.host && root.host.configIfaceDropdownOpen)
                width: parent.width
                radius: Style.cornerRadius
                color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.04)
                border.width: 1
                border.color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.1)
                implicitHeight: ifaceListCol.implicitHeight + Style.space(8)

                Column {
                  id: ifaceListCol
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.top: parent.top
                  anchors.margins: Style.space(4)
                  spacing: Style.space(3)

                  Repeater {
                    model: root.host ? root.host.configInterfaces : []
                    delegate: Button {
                      required property var modelData
                      readonly property bool selected: !!(root.host && root.host.configIface === modelData.name)
                      width: ifaceListCol.width
                      text: modelData.name + (modelData.state ? " (" + modelData.state + ")" : "")
                      iconText: "󰛳"
                      bordered: true
                      active: selected
                      foreground: root.fg
                      fontFamily: root.fontFamily
                      fontSize: Style.font.caption
                      horizontalPadding: Style.space(10)
                      verticalPadding: Style.space(4)
                      onClicked: if (root.host) {
                        root.host.configIface = modelData.name
                        root.host.configIfaceDropdownOpen = false
                      }
                    }
                  }
                }
              }
            }

            CardDivider {}

            // IP Mode segmented choice
            RowLayout {
              width: parent.width
              spacing: Style.space(6)

              Button {
                Layout.fillWidth: true
                text: root.tr("network.modeDhcp", "Automatic (DHCP)")
                iconText: "󰁪"
                bordered: true
                active: !!(root.host && root.host.ipMode === "dhcp")
                foreground: root.fg
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                horizontalPadding: Style.space(10)
                verticalPadding: Style.space(6)
                onClicked: if (root.host) root.host.ipMode = "dhcp"
              }
              Button {
                Layout.fillWidth: true
                text: root.tr("network.modeManual", "Manual")
                iconText: "󰏫"
                bordered: true
                active: !!(root.host && root.host.ipMode === "manual")
                foreground: root.fg
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                horizontalPadding: Style.space(10)
                verticalPadding: Style.space(6)
                onClicked: if (root.host) root.host.ipMode = "manual"
              }
            }

            // Manual IP paired 2-column form
            GridLayout {
              visible: !!(root.host && root.host.ipMode === "manual")
              width: parent.width
              columns: 2
              columnSpacing: Style.space(8)
              rowSpacing: Style.space(8)

              Column {
                Layout.fillWidth: true
                Layout.preferredWidth: 2
                spacing: Style.space(4)
                FieldLabel { text: root.tr("network.manualIpAddress", "IP address") }
                TextField {
                  id: ipField
                  width: parent.width
                  placeholderText: "192.168.1.10"
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  foreground: root.fg
                  horizontalPadding: Style.spacing.controlGap
                  verticalPadding: Style.spacing.controlPaddingY
                  text: root.host ? root.host.manualIpAddress : ""
                  onTextChanged: if (root.host && text !== root.host.manualIpAddress) root.host.manualIpAddress = text
                }
              }

              Column {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                spacing: Style.space(4)
                FieldLabel { text: root.tr("network.manualPrefix", "Prefix (CIDR)") }
                TextField {
                  id: prefixField
                  width: parent.width
                  placeholderText: "24"
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  foreground: root.fg
                  horizontalPadding: Style.spacing.controlGap
                  verticalPadding: Style.spacing.controlPaddingY
                  text: root.host ? root.host.manualPrefix : "24"
                  onTextChanged: if (root.host && text !== root.host.manualPrefix) root.host.manualPrefix = text
                }
              }

              Column {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                spacing: Style.space(4)
                FieldLabel { text: root.tr("network.manualGateway", "Gateway") }
                TextField {
                  id: gwField
                  width: parent.width
                  placeholderText: "192.168.1.1"
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  foreground: root.fg
                  horizontalPadding: Style.spacing.controlGap
                  verticalPadding: Style.spacing.controlPaddingY
                  text: root.host ? root.host.manualGateway : ""
                  onTextChanged: if (root.host && text !== root.host.manualGateway) root.host.manualGateway = text
                }
              }

              Column {
                Layout.fillWidth: true
                Layout.preferredWidth: 1
                spacing: Style.space(4)
                FieldLabel { text: root.tr("network.manualDns", "DNS (optional)") }
                TextField {
                  id: dnsField
                  width: parent.width
                  placeholderText: "1.1.1.1,8.8.8.8"
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  foreground: root.fg
                  horizontalPadding: Style.spacing.controlGap
                  verticalPadding: Style.spacing.controlPaddingY
                  text: root.host ? root.host.manualDns : ""
                  onTextChanged: if (root.host && text !== root.host.manualDns) root.host.manualDns = text
                }
              }
            }

            NoticeCard {
              visible: !!(root.host && root.host.manualIpError !== "")
              width: parent.width
              iconText: "󰀪"
              tone: root.urgent
              text: root.host ? root.host.manualIpError : ""
            }

            RowLayout {
              width: parent.width
              spacing: Style.space(8)

              Text {
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: root.tr("network.applyTarget", "Target interface: %1")
                  .arg(root.host ? (root.host.configIface || root.host.effectiveInterface || "--") : "--")
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                elide: Text.ElideRight
              }

              Button {
                text: (root.host && root.host.ipMode === "dhcp")
                  ? root.tr("network.applyDhcp", "Apply automatic (DHCP)")
                  : root.tr("network.manualIpApply", "Apply")
                iconText: "󰄬"
                bordered: true
                active: true
                foreground: root.fg
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                horizontalPadding: Style.space(12)
                verticalPadding: Style.space(6)
                onClicked: if (root.host) root.host.requestApplyNetworkMode()
              }
            }

            // Confirmation card
            Rectangle {
              visible: !!(root.host && root.host.confirmApplyOpen)
              width: parent.width
              radius: Style.cornerRadius
              color: Qt.rgba(root.warnTone.r, root.warnTone.g, root.warnTone.b, 0.1)
              border.width: 1
              border.color: Qt.rgba(root.warnTone.r, root.warnTone.g, root.warnTone.b, 0.3)
              implicitHeight: confirmApplyCol.implicitHeight + Style.space(20)

              Column {
                id: confirmApplyCol
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.top: parent.top
                anchors.margins: Style.space(10)
                spacing: Style.space(6)

                RowLayout {
                  width: parent.width
                  spacing: Style.space(6)

                  Text {
                    textFormat: Text.PlainText
                    text: "󰀦"
                    color: root.warnTone
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                  }
                  Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: root.tr("network.confirmApplyTitle", "Confirm network change")
                    color: root.fg
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.bold: true
                    wrapMode: Text.WordWrap
                  }
                }

                Text {
                  width: parent.width
                  textFormat: Text.PlainText
                  text: root.tr("network.confirmApplyBody", "Apply to connection \"%1\" (interface %2)?")
                    .arg(root.host ? (root.host.pendingApplyConnection || "--") : "--")
                    .arg(root.host ? (root.host.pendingApplyIface || "--") : "--")
                  color: root.fg
                  opacity: 0.85
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  wrapMode: Text.WordWrap
                }

                Row {
                  spacing: Style.space(6)
                  topPadding: Style.space(2)

                  Button {
                    text: root.tr("network.confirmApply", "Confirm apply")
                    iconText: "󰄬"
                    bordered: true
                    active: true
                    foreground: root.fg
                    fontFamily: root.fontFamily
                    fontSize: Style.font.caption
                    horizontalPadding: Style.space(10)
                    verticalPadding: Style.space(4)
                    onClicked: if (root.host) root.host.applyNetworkModeConfirmed()
                  }
                  Button {
                    text: root.tr("common.cancel", "Cancel")
                    bordered: true
                    foreground: root.fg
                    fontFamily: root.fontFamily
                    fontSize: Style.font.caption
                    horizontalPadding: Style.space(10)
                    verticalPadding: Style.space(4)
                    onClicked: if (root.host) root.host.confirmApplyOpen = false
                  }
                }
              }
            }
          }
        }

        // ==================== TAB 3: CUSTOM DNS =============================
        Column {
          visible: root.activeTab === "customdns"
          width: parent.width
          spacing: Style.space(10)

          SectionCard {
            title: root.dnsEditId !== ""
              ? root.tr("network.dnsEditProfileTitle", "EDIT CUSTOM DNS")
              : root.tr("network.dnsAddProfileTitle", "ADD CUSTOM DNS")
            contentSpacing: Style.space(8)

            Column {
              width: parent.width
              spacing: Style.space(4)

              FieldLabel { text: root.tr("network.dnsProfileName", "Name") }
              TextField {
                id: dnsNameField
                width: parent.width
                placeholderText: root.tr("network.dnsProfileNamePlaceholder", "e.g. AdGuard, Quad9, Work DNS")
                maximumLength: 40
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                foreground: root.fg
                horizontalPadding: Style.spacing.controlGap
                verticalPadding: Style.spacing.controlPaddingY
                text: root.dnsNameInput
                onTextChanged: {
                  if (text !== root.dnsNameInput) root.dnsNameInput = text
                  if (root.dnsFormError !== "") root.dnsFormError = ""
                }
                onAccepted: root.submitCustomDnsForm()
              }
            }

            Row {
              width: parent.width
              spacing: Style.space(8)

              Column {
                width: Math.floor((parent.width - parent.spacing) / 2)
                spacing: Style.space(4)
                FieldLabel { text: root.tr("network.dns1Label", "DNS 1") }
                TextField {
                  id: dns1Field
                  width: parent.width
                  placeholderText: "1.1.1.1"
                  maximumLength: 15
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  foreground: root.fg
                  horizontalPadding: Style.spacing.controlGap
                  verticalPadding: Style.spacing.controlPaddingY
                  text: root.dns1Input
                  onTextChanged: {
                    if (text !== root.dns1Input) root.dns1Input = text
                    if (root.dnsFormError !== "") root.dnsFormError = ""
                  }
                  onAccepted: root.submitCustomDnsForm()
                }
              }

              Column {
                width: parent.width - parent.spacing - Math.floor((parent.width - parent.spacing) / 2)
                spacing: Style.space(4)
                FieldLabel { text: root.tr("network.dns2Label", "DNS 2 (optional)") }
                TextField {
                  id: dns2Field
                  width: parent.width
                  placeholderText: "1.0.0.1"
                  maximumLength: 15
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.bodySmall
                  foreground: root.fg
                  horizontalPadding: Style.spacing.controlGap
                  verticalPadding: Style.spacing.controlPaddingY
                  text: root.dns2Input
                  onTextChanged: {
                    if (text !== root.dns2Input) root.dns2Input = text
                    if (root.dnsFormError !== "") root.dnsFormError = ""
                  }
                  onAccepted: root.submitCustomDnsForm()
                }
              }
            }

            NoticeCard {
              visible: root.dnsFormError !== ""
              width: parent.width
              iconText: "󰀪"
              tone: root.urgent
              text: root.dnsFormError
            }

            RowLayout {
              width: parent.width
              spacing: Style.space(6)

              Button {
                Layout.fillWidth: true
                text: root.dnsEditId !== ""
                  ? root.tr("network.dnsSaveProfile", "Save DNS")
                  : root.tr("network.dnsAddProfile", "Add DNS")
                iconText: root.dnsEditId !== "" ? "󰄬" : "󰐕"
                bordered: true
                active: true
                foreground: root.fg
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                horizontalPadding: Style.space(12)
                verticalPadding: Style.space(6)
                onClicked: root.submitCustomDnsForm()
              }

              Button {
                visible: root.dnsEditId !== ""
                text: root.tr("common.cancel", "Cancel")
                bordered: true
                foreground: root.fg
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                horizontalPadding: Style.space(10)
                verticalPadding: Style.space(6)
                onClicked: root.resetCustomDnsForm()
              }
            }
          }

          SectionCard {
            title: root.tr("network.dnsSavedProfilesTitle", "SAVED DNS PROFILES")
            contentSpacing: Style.space(4)

            Text {
              visible: !root.host || (root.host.customDnsProfiles || []).length === 0
              width: parent.width
              textFormat: Text.PlainText
              text: root.tr("network.dnsNoProfiles", "No custom DNS profiles saved yet. Add one above to pick it directly from Custom DNS in the main panel.")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }

            Repeater {
              model: root.host ? root.host.customDnsProfiles : []
              Column {
                id: dnsProfileRow
                required property var modelData
                required property int index
                readonly property bool confirming: root.confirmingDeleteDnsId === modelData.id
                width: parent ? parent.width : 0
                spacing: Style.space(2)

                CardDivider { visible: dnsProfileRow.index > 0 }

                Rectangle {
                  visible: dnsProfileRow.confirming
                  width: parent.width
                  radius: Style.cornerRadius
                  color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.1)
                  border.width: 1
                  border.color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.28)
                  implicitHeight: dnsDelRow.implicitHeight + Style.space(12)

                  RowLayout {
                    id: dnsDelRow
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.margins: Style.space(6)
                    spacing: Style.space(6)

                    Text {
                      Layout.fillWidth: true
                      textFormat: Text.PlainText
                      text: root.tr("network.trRemovePrompt", "Remove \"%1\"?").arg(dnsProfileRow.modelData.name || "")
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
                        if (root.dnsEditId === dnsProfileRow.modelData.id) root.resetCustomDnsForm()
                        root.confirmingDeleteDnsId = ""
                        if (root.host) root.host.deleteCustomDnsProfile(dnsProfileRow.modelData.id)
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
                      onClicked: root.confirmingDeleteDnsId = ""
                    }
                  }
                }

                RowLayout {
                  visible: !dnsProfileRow.confirming
                  width: parent.width
                  spacing: Style.space(8)

                  Rectangle {
                    Layout.fillWidth: true
                    implicitHeight: dnsInfoRow.implicitHeight + Style.space(10)
                    radius: Math.max(2, Style.cornerRadius - 2)
                    color: dnsRowHover.hovered ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.05) : "transparent"
                    Behavior on color { ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }

                    HoverHandler { id: dnsRowHover; cursorShape: Qt.PointingHandCursor }
                    MouseArea {
                      anchors.fill: parent
                      onClicked: root.editCustomDnsProfile(dnsProfileRow.modelData)
                    }

                    RowLayout {
                      id: dnsInfoRow
                      anchors.left: parent.left
                      anchors.right: parent.right
                      anchors.verticalCenter: parent.verticalCenter
                      anchors.leftMargin: Style.space(6)
                      anchors.rightMargin: Style.space(6)
                      spacing: Style.space(8)

                      Text {
                        textFormat: Text.PlainText
                        text: "󰖟"
                        color: root.accent
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.subtitle
                      }

                      Column {
                        Layout.fillWidth: true
                        spacing: Style.space(1)

                        Text {
                          width: parent.width
                          textFormat: Text.PlainText
                          text: dnsProfileRow.modelData.name || ""
                          color: root.fg
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.bodySmall
                          font.bold: true
                          elide: Text.ElideRight
                        }

                        Text {
                          width: parent.width
                          textFormat: Text.PlainText
                          text: root.host ? root.host.formatCustomDnsServers(dnsProfileRow.modelData) : ""
                          color: root.dim
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                          elide: Text.ElideRight
                        }
                      }

                      Text {
                        textFormat: Text.PlainText
                        text: "󰏫"
                        color: dnsRowHover.hovered ? root.fg : root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                    }
                  }

                  Rectangle {
                    width: Style.space(26)
                    height: Style.space(26)
                    radius: Math.max(2, Style.cornerRadius - 2)
                    color: dnsRmHover.hovered ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.14) : "transparent"
                    Behavior on color { ColorAnimation { duration: Style.duration(120); easing.type: Easing.OutCubic } }

                    Text {
                      anchors.centerIn: parent
                      textFormat: Text.PlainText
                      text: "󰅖"
                      color: dnsRmHover.hovered ? root.urgent : root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                    }

                    HoverHandler { id: dnsRmHover; cursorShape: Qt.PointingHandCursor }
                    MouseArea {
                      anchors.fill: parent
                      onClicked: root.confirmingDeleteDnsId = dnsProfileRow.modelData.id
                    }
                  }
                }
              }
            }
          }
        }

        // ==================== TAB 3: VENDOR > SPEED TEST ====================
        Column {
          visible: root.activeTab === "vendor" && root.activeVendorTab === "speedtest"
          width: parent.width
          spacing: Style.space(10)

          NoticeCard {
            visible: root.missingSpeedDeps !== ""
            width: parent.width
            iconText: "󰀪"
            tone: root.urgent
            text: root.tr("network.missingDeps", "Missing optional dependencies: %1").arg(root.missingSpeedDeps)
          }

          SectionCard {
            title: root.tr("network.settingsSectionPrivacy", "METADATA & PRIVACY")

            SettingToggleRow {
              iconText: "󰇧"
              label: root.tr("network.speedtestCollectPublicIp", "Collect public IP")
              checked: !!(root.host && root.host.cfgSpeedtestPublicIp)
              onToggled: if (root.host) { root.host.cfgSpeedtestPublicIp = !root.host.cfgSpeedtestPublicIp; root.host.saveConfig() }
            }
            CardDivider {}
            SettingToggleRow {
              iconText: "󰍎"
              label: root.tr("network.speedtestCollectProvider", "Collect provider/location metadata")
              checked: !!(root.host && root.host.cfgSpeedtestProvider)
              onToggled: if (root.host) { root.host.cfgSpeedtestProvider = !root.host.cfgSpeedtestProvider; root.host.saveConfig() }
            }
            CardDivider {}
            SettingToggleRow {
              iconText: "󰒍"
              label: root.tr("network.speedtestCollectAsn", "Collect ASN/prefixes (BGP lookup)")
              checked: !!(root.host && root.host.cfgSpeedtestAsn)
              onToggled: if (root.host) { root.host.cfgSpeedtestAsn = !root.host.cfgSpeedtestAsn; root.host.saveConfig() }
            }
          }

          NoticeCard {
            visible: !!(root.host && (root.host.cfgSpeedtestPublicIp || root.host.cfgSpeedtestProvider || root.host.cfgSpeedtestAsn))
            width: parent.width
            iconText: "󰀦"
            tone: root.warnTone
            text: root.tr("network.externalLookupWarning", "Uses external services when enabled.")
          }

          SectionCard {
            title: root.tr("network.settingsSectionHistory", "HISTORY")

            SettingToggleRow {
              iconText: "󰋚"
              label: root.tr("network.speedtestSaveHistoryLabel", "Save speed test history")
              checked: !!(root.host && root.host.cfgSpeedtestSaveHistory)
              onToggled: if (root.host) { root.host.cfgSpeedtestSaveHistory = !root.host.cfgSpeedtestSaveHistory; root.host.saveConfig() }
            }

            Rectangle {
              visible: !!(root.host && root.host.confirmClearSpeedHistory)
              width: parent.width
              radius: Style.cornerRadius
              color: Qt.rgba(root.warnTone.r, root.warnTone.g, root.warnTone.b, 0.1)
              border.width: 1
              border.color: Qt.rgba(root.warnTone.r, root.warnTone.g, root.warnTone.b, 0.3)
              implicitHeight: clearHistRow.implicitHeight + Style.space(16)

              RowLayout {
                id: clearHistRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.margins: Style.space(8)
                spacing: Style.space(8)

                Text {
                  Layout.fillWidth: true
                  textFormat: Text.PlainText
                  text: root.tr("network.clearHistoryPrompt", "Clear existing speed test history?")
                  color: root.fg
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  wrapMode: Text.WordWrap
                }
                Button {
                  text: root.tr("network.clearNow", "Clear now")
                  bordered: true
                  active: true
                  foreground: root.fg
                  fontFamily: root.fontFamily
                  fontSize: Style.font.caption
                  horizontalPadding: Style.space(10)
                  verticalPadding: Style.space(4)
                  onClicked: if (root.host) root.host.clearSpeedTestHistory()
                }
                Button {
                  text: root.tr("common.cancel", "Cancel")
                  bordered: true
                  foreground: root.fg
                  fontFamily: root.fontFamily
                  fontSize: Style.font.caption
                  horizontalPadding: Style.space(10)
                  verticalPadding: Style.space(4)
                  onClicked: if (root.host) root.host.confirmClearSpeedHistory = false
                }
              }
            }
          }
        }

        // ==================== TAB 3: VENDOR > QUALITY =======================
        Column {
          visible: root.activeTab === "vendor" && root.activeVendorTab === "quality"
          width: parent.width
          spacing: Style.space(10)

          SectionCard {
            title: root.tr("network.settingsSectionMonitoring", "QUALITY MONITORING")

            SettingToggleRow {
              iconText: "󰋼"
              label: root.tr("network.qualityMonitoringEnable", "Enable quality monitoring")
              checked: !!(root.host && root.host.qCfgMonitoringEnabled)
              onToggled: if (root.host) root.host.setQualitySetting("qualityMonitoringEnabled", !root.host.qCfgMonitoringEnabled)
            }
            CardDivider {}
            SettingToggleRow {
              iconText: "󰓅"
              label: root.tr("network.qualityAutoSpeed", "Measure speed automatically")
              checked: !!(root.host && root.host.qCfgContentSpeed)
              onToggled: if (root.host) root.host.setQualitySetting("contentSpeed", !root.host.qCfgContentSpeed)
            }
            CardDivider {}
            SettingToggleRow {
              iconText: "󰂚"
              label: root.tr("network.qualityNotifyOutages", "Notify outages")
              checked: !!(root.host && root.host.qCfgNotifyOutage)
              onToggled: if (root.host) root.host.setQualitySetting("notifyOutage", !root.host.qCfgNotifyOutage)
            }
            CardDivider {}
            SettingToggleRow {
              iconText: "󰚰"
              label: root.tr("network.qualityUpdateCheck", "Check Nexthop updates")
              checked: !!(root.host && root.host.qCfgUpdateCheck)
              onToggled: if (root.host) root.host.setQualitySetting("updateCheck", !root.host.qCfgUpdateCheck)
            }
          }

          NoticeCard {
            width: parent.width
            iconText: "󰋽"
            tone: root.accent
            text: root.tr("network.qualitySettingsHint", "Monitoring is disabled by default. When enabled, the local Nexthop daemon (vendored) runs to measure latency/quality.")
          }
        }

        // ==================== TAB 3: VENDOR > TRACEROUTE ====================
        TracerouteSettingsTab {
          id: trSettingsTab
          visible: root.activeTab === "vendor" && root.activeVendorTab === "traceroute"
          width: parent.width
          bar: root.bar
          strings: root.strings
          host: root.host
          pathService: root.pathService
          onScrollToTopRequested: bodyFlick.contentY = 0
        }
      }
    }
  }

  // ---- Local styled building blocks ----------------------------------------
  component SectionCard: Rectangle {
    id: card
    property string title: ""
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
      spacing: Style.space(8)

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

      Column {
        id: cardBody
        width: parent.width
        spacing: card.contentSpacing
      }
    }
  }

  component CardDivider: Rectangle {
    width: parent ? parent.width : 0
    height: 1
    color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.07)
  }

  component FieldLabel: Text {
    width: parent ? parent.width : 0
    textFormat: Text.PlainText
    color: root.dim
    font.family: root.fontFamily
    font.pixelSize: Style.font.caption
    font.bold: true
    elide: Text.ElideRight
  }

  component NoticeCard: Rectangle {
    id: notice
    property string iconText: "󰋽"
    property color tone: root.accent
    property string text: ""

    radius: Style.cornerRadius
    color: Qt.rgba(tone.r, tone.g, tone.b, 0.1)
    border.width: 1
    border.color: Qt.rgba(tone.r, tone.g, tone.b, 0.25)
    implicitHeight: noticeRow.implicitHeight + Style.space(16)

    RowLayout {
      id: noticeRow
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.margins: Style.space(8)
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
  }

  component SettingToggleRow: Rectangle {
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

    HoverHandler {
      id: rowHover
      cursorShape: Qt.PointingHandCursor
    }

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
}
