import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import Quickshell.Networking
import qs.Ui
import qs.Commons
import qs.Commons as Commons
import "Model.js" as Model

Panel {
  id: root
  moduleName: "fbnmtz.network-plus"
  ipcTarget: "fbnmtz.network-plus"
  // manageIpc: false so this panel can own the single IpcHandler the target
  // permits — needed for the toggleNetwork method below.
  manageIpc: false

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // Centralized close so callers can't forget to drop the passphrase prompt.
  function close() {
    root.controller.hide()
    cancelPasswordPrompt()
  }

  function cancelPasswordPrompt() {
    passwordSsid = ""
    passwordText = ""
    identityText = ""
  }

  // Live connection details from `ip` / /sys / iw.
  property var info: ({})  // { iface, type, ip, prefix, gateway, mac, speed, duplex, ssid, signal, freq, bitrate, rx_bytes, tx_bytes, router_ping_ms, internet_ping_ms }
  property var selectedInterfaceInfo: ({})
  readonly property var displayInfo: (selectedInterface && selectedInterface !== (info.iface || "") && selectedInterfaceInfo.iface === selectedInterface) ? selectedInterfaceInfo : info
  readonly property bool viewingActiveInterface: !selectedInterface || selectedInterface === (info.iface || "")

  // Throughput tracking. Rates are computed as deltas between successive
  // `details.sh` samples (~3s apart via detailsPoll); ping probes are only
  // requested while ping/loss is visible. We hold "prev" alongside a
  // timestamp so the first sample after open or after an interface switch
  // doesn't manufacture a spike.
  property real prevRxBytes: 0
  property real prevTxBytes: 0
  property real prevSampleTime: 0
  property string prevIface: ""
  property real downloadRate: 0  // bytes/sec
  property real uploadRate: 0    // bytes/sec
  property string pingIface: ""
  property var routerPingSamples: []
  property var internetPingSamples: []
  property real routerPingLatency: -1
  property real internetPingLatency: -1
  property int internetPingPacketLoss: 0
  readonly property int pingHistoryWindow: 24
  readonly property int pingAverageWindow: 5
  readonly property bool hasInternetPing: Model.internetPingReadable(internetPingSamples, connectivity)
  // Every stat row stays mounted whether or not there is data behind it, so a
  // sample arriving late never reflows the grid. This says whether the numbers
  // are real yet or the row should read "--".
  readonly property bool hasTransferStats: info.rx_bytes !== undefined
  property int connectionPhraseIndex: 0
  readonly property var connectionPhrases: [
    strings.t("network.phrase1"),
    strings.t("network.phrase2"),
    strings.t("network.phrase3"),
    strings.t("network.phrase4"),
    strings.t("network.phrase5"),
    strings.t("network.phrase6"),
    strings.t("network.phrase7")
  ]
  readonly property string connectionPhrase: connectionPhrases[connectionPhraseIndex % connectionPhrases.length]

  // Speed test state and history.
  property bool speedTestRunning: false
  property bool speedTestExpectedStop: false
  property bool speedTestPendingRun: false
  property string speedTestPhase: ""        // "down" | "up" | ""
  property string speedTestStderr: ""
  property string speedTestDownloadMbps: ""
  property string speedTestUploadMbps: ""
  property string speedTestError: ""
  property string speedTestConnection: ""
  property string speedTestServerHost: "speed.omarchy.org"
  property string speedTestServerIp: ""
  property string speedTestPublicIp: ""
  property string speedTestProvider: ""
  property string speedTestAsn: ""
  property string speedTestAsnPrefixes: ""
  property string speedTestCity: ""
  property string speedTestCountry: ""
  property string speedTestWifiStandard: ""
  property string speedTestWifiBand: ""
  property string speedTestLinkSpeed: ""
  property bool speedTestOverlayOpen: false
  property var speedTestHistory: []
  property bool speedTestHistoryExpanded: false
  property var speedTestDownloadSamples: []
  property var speedTestUploadSamples: []
  property double speedTestStartedAt: 0
  readonly property int speedTestHistoryLimit: 20
  readonly property string speedTestHistoryPath: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/omarchy/network-plus-speedtest.json"
  readonly property real speedTestDownloadValue: toSpeedTestMbps(speedTestDownloadMbps)
  readonly property real speedTestUploadValue: toSpeedTestMbps(speedTestUploadMbps)
  readonly property string speedTestLastResult: speedTestHistory.length > 0 ? formatSpeedTestRecord(speedTestHistory[0]) : ""

  function toSpeedTestMbps(raw) {
    var value = parseFloat(raw)
    return isFinite(value) && value > 0 ? value : 0
  }

  readonly property bool networkManagerAvailable: Networking.backend === NetworkBackendType.NetworkManager
  readonly property var networkDevices: Networking.devices ? Networking.devices.values : []
  readonly property string pluginDir: String(Qt.resolvedUrl(".")).replace(/^file:\/\//, "")
  function scriptPath(name) { return pluginDir + "/scripts/" + name }
  property var extraInterfaces: []
  readonly property var availableInterfaces: {
    var list = []
    var seen = {}
    var devs = networkDevices || []
    for (var i = 0; i < devs.length; i++) {
      var d = devs[i]
      if (!d || !d.name) continue
      var name = String(d.name)
      if (name === "lo" || seen[name]) continue
      if (name.indexOf("p2p-dev-") === 0) continue
      if (!d.connected) continue
      seen[name] = true
      list.push({ name: name, type: d.type, connected: !!d.connected })
    }
    var extras = extraInterfaces || []
    for (var j = 0; j < extras.length; j++) {
      var e = extras[j]
      if (!e || !e.name || seen[e.name]) continue
      seen[e.name] = true
      list.push(e)
    }
    return list
  }
  readonly property string effectiveInterface: selectedInterface || info.iface || ""
  onSelectedInterfaceChanged: handleSelectedInterfaceChanged()
  onEffectiveInterfaceChanged: {
    if (cfgShowDns) refreshDnsServers()
    root.egressIp = ""
    root.egressIpFetchedAt = 0
    if (cfgEgressFetchEnabled && cfgShowEgressIp) refreshEgressIp(false)
  }
  readonly property var wifiDevice: findDevice(DeviceType.Wifi)
  readonly property var wifiNetworkObjects: wifiDevice && wifiDevice.networks ? wifiDevice.networks.values : []
  // Bound here rather than in a row, so it also sees networks with no delegate:
  // scrolled out of view, or the panel closed.
  readonly property string wifiStateKey: Model.wifiStateKey(wifiNetworkObjects)
  readonly property var connectedWifiNetwork: findConnectedWifiNetwork()
  property var wifiNetworks: []
  property var hiddenSsids: []
  readonly property string hiddenSsidsPath: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/omarchy/network-plus/hidden-ssids.json"
  property bool hiddenNetworksExpanded: false
  property int hiddenCount: 0
  property string selectedInterface: ""
  property bool scanning: false
  property bool wifiStationAvailable: false
  property string dnsProvider: ""
  property string pendingDnsProvider: ""
  property var dnsServerList: []
  property string egressIp: ""
  property string pendingDnsServersIface: ""
  property bool customDnsEditing: false
  property string customDnsText: ""
  property string customDnsError: ""
  property double egressIpFetchedAt: 0

  property bool configOpen: false
  property string configTab: "visibility"
  onConfigOpenChanged: {
    if (configOpen) {
      configIfaceDropdownOpen = false
      if (!configIface) configIface = effectiveInterface || ""
      refreshConfigInterfaces()
      refreshDeps()
      if (!manualIpAddress && displayInfo.ip) manualIpAddress = String(displayInfo.ip)
      if (!manualPrefix && displayInfo.prefix) manualPrefix = String(displayInfo.prefix)
      if (!manualGateway && displayInfo.gateway) manualGateway = String(displayInfo.gateway)
      if (!manualDns && dnsServerList.length > 0) manualDns = dnsServerList.join(",")
    }
  }
  readonly property string configPath: (Quickshell.env("XDG_STATE_HOME") || (Quickshell.env("HOME") + "/.local/state")) + "/omarchy/network-plus/config.json"
  property bool cfgShowPing: true
  property bool cfgShowRates: true
  property bool cfgShowTransfer: true
  property bool cfgShowIp: true
  property bool cfgShowNetmask: true
  property bool cfgShowGateway: true
  property bool cfgShowInterface: true
  property bool cfgShowMac: true
  property bool cfgShowDns: true
  property bool cfgShowEgressIp: true
  property bool cfgSpeedtestPublicIp: false
  property bool cfgSpeedtestProvider: false
  property bool cfgSpeedtestAsn: false
  property bool cfgSpeedtestSaveHistory: true
  property bool confirmClearSpeedHistory: false
  onCfgSpeedtestSaveHistoryChanged: {
    if (!cfgSpeedtestSaveHistory && (speedTestHistory || []).length > 0) confirmClearSpeedHistory = true
    if (cfgSpeedtestSaveHistory) confirmClearSpeedHistory = false
  }
  // Opting out must also drop identifiers already collected in this session:
  // otherwise the next record keeps persisting them.
  onCfgSpeedtestPublicIpChanged: if (!cfgSpeedtestPublicIp) speedTestPublicIp = ""
  onCfgSpeedtestProviderChanged: if (!cfgSpeedtestProvider) {
    speedTestProvider = ""
    speedTestCity = ""
    speedTestCountry = ""
  }
  onCfgSpeedtestAsnChanged: if (!cfgSpeedtestAsn) {
    speedTestAsn = ""
    speedTestAsnPrefixes = ""
  }
  onCfgShowDnsChanged: if (cfgShowDns) refreshDnsServers()
  property bool cfgEgressFetchEnabled: false

  // Quality monitoring (embedded Nexthop) - privacy-first defaults.
  property bool qualityOpen: false
  property bool tracerouteOpen: false
  readonly property bool subViewOpen: qualityOpen || tracerouteOpen
  property bool qCfgMonitoringEnabled: false
  property bool qCfgMeteredCare: true
  property bool qCfgContentSpeed: false
  property bool qCfgNotifyOutage: true
  property bool qCfgUpdateCheck: false
  property string qCfgInternetAnchor: "1.1.1.1"
  property int qCfgProbeIntervalMs: 500
  property int qCfgContentSpeedIntervalMin: 60
  property string qCfgPeakEngine: "Auto"
  property int qCfgPlanDownMbps: 0
  property int qCfgPlanUpMbps: 0
  property int qCfgHistoryDays: 7
  property int qCfgThroughputWindowS: 3
  readonly property var qualityConfig: ({
    qualityMonitoringEnabled: qCfgMonitoringEnabled,
    meteredCare: qCfgMeteredCare,
    contentSpeed: qCfgContentSpeed,
    notifyOutage: qCfgNotifyOutage,
    updateCheck: qCfgUpdateCheck,
    internetAnchor: qCfgInternetAnchor,
    probeIntervalMs: qCfgProbeIntervalMs,
    contentSpeedIntervalMin: qCfgContentSpeedIntervalMin,
    peakEngine: qCfgPeakEngine,
    planDownMbps: qCfgPlanDownMbps,
    planUpMbps: qCfgPlanUpMbps,
    historyDays: qCfgHistoryDays,
    throughputWindowS: qCfgThroughputWindowS
  })
  // Egress lookup runs only from an explicit click ("Fetch now"). Enabling
  // the toggle or restoring config must not contact an external service.
  onCfgShowEgressIpChanged: if (!cfgShowEgressIp) {
    egressIp = ""
    egressIpFetchedAt = 0
  }
  onCfgEgressFetchEnabledChanged: {
    if (!cfgEgressFetchEnabled) {
      egressIp = ""
      egressIpFetchedAt = 0
    } else {
      refreshEgressIp(false)
    }
  }
  property string manualIpAddress: ""
  property string manualPrefix: "24"
  property string manualGateway: ""
  property string manualDns: ""
  property string manualIpError: ""
  property string ipMode: "dhcp"
  property string configIface: ""
  property var configInterfaces: []
  property bool configIfaceDropdownOpen: false
  property var depStatus: ({})
  property bool confirmApplyOpen: false
  property string pendingApplyMode: ""
  property string pendingApplyIface: ""
  property string pendingApplyConnection: ""
  // Wi-Fi band state from `omarchy-network-band`. `bandCurrent` is the band
  // the radio is actually on; `bandSelected` is the pinned choice ("auto" when
  // nothing is pinned), and the two differ whenever Auto is in effect.
  property string bandCurrent: ""
  property string bandSelected: "auto"
  property var bandAvailable: []
  property string pendingBand: ""

  // Per-row in-flight state. `actionSsid` flips on for the row whose action
  // is currently running so it can render "Connecting…" / "Disconnecting…" /
  // "Forgetting…". `passwordSsid` is the row currently expanded into
  // password-entry mode; we keep it open across refresh cycles so a slow scan
  // doesn't collapse the input the user is typing into. Rows must gate
  // comparisons on the matching `*Kind`/`*Reason` being non-empty so a
  // hidden-SSID row (ssid == "") doesn't collide with the "" defaults.
  property string actionSsid: ""
  property string actionKind: ""  // "connect" | "disconnect" | "forget"
  property string failureSsid: ""
  property string failureReason: ""
  property string failureKind: ""  // the actionKind that failed
  property string passwordSsid: ""
  property string passwordText: ""
  property string identityText: ""

  // ConnectionFailReason values as a plain object, so Model.js helpers stay
  // pure JS and Node-testable.
  readonly property var connectionFailReasons: ({
    NoSecrets: ConnectionFailReason.NoSecrets,
    WifiAuthTimeout: ConnectionFailReason.WifiAuthTimeout,
    WifiNetworkLost: ConnectionFailReason.WifiNetworkLost,
    WifiClientDisconnected: ConnectionFailReason.WifiClientDisconnected,
    WifiClientFailed: ConnectionFailReason.WifiClientFailed
  })

  // True while any wifi action is mid-flight. Rows
  // disable themselves on this so clicks on the other rows don't silently
  // no-op against runNetworkAction's serialized guard.
  readonly property bool busy: actionKind !== ""
  // Connecting to one network while another is up drops the first before the
  // second comes in, and in between the panel would fall back to its
  // disconnected layout: stats, band row and header gone, then back. Through
  // the switch the hero names where it is going and the sections hold their
  // place, reading "--" until the new link reports. A failed connect ends
  // the action, so the panel still settles on the truth.
  property bool switchingNetwork: false
  // The hero buttons that were showing when the switch began keep their
  // place, disabled, so the name beside them doesn't reflow twice.
  property bool switchHeldQr: false
  property bool switchHeldSpeed: false
  onActionKindChanged: if (actionKind !== "connect") switchingNetwork = false

  // Index into `wifiNetworks` for keyboard navigation. -1 = no selection.
  property int selectedIndex: -1
  // The network under the cursor when the rows were last rebuilt, so the
  // cursor follows it when a state change re-sorts the list.
  // null rather than "", which is a hidden network's SSID.
  property var cursorSsid: null
  property bool wifiActionFocused: false
  property bool cursorActive: false

  // Keyboard focus zone for the panel. j/k crosses row boundaries:
  // header actions ⇄ portal ⇄ band ⇄ DNS row ⇄ Wi-Fi networks. h/l move
  // within header actions, band pills, or DNS providers.
  property string focusSection: "dns"  // "header" | "portal" | "band" | "dns" | "wifi"
  property int headerIndex: 0
  readonly property bool canDisconnect: !!connectedWifiNetwork
  readonly property bool headerHasDisconnect: false
  readonly property bool canShareWifi: info.type === "wifi" && canShareNetwork(connectedWifiNetwork)
  // The hero switch is the Wi-Fi radio, so it only exists when there is a
  // radio to switch. On a wired box it would otherwise sit there reading
  // "off" beside a perfectly live Ethernet connection.
  readonly property bool canToggleWifi: networkManagerAvailable && wifiStationAvailable
  readonly property int qrHeaderIndex: canShareWifi ? 0 : -1
  readonly property int speedHeaderIndex: canRunSpeedTest ? (canShareWifi ? 1 : 0) : -1
  readonly property int toggleHeaderIndex: canToggleWifi ? (canShareWifi ? 1 : 0) + (canRunSpeedTest ? 1 : 0) : -1
  readonly property int headerActionCount: (canShareWifi ? 1 : 0) + (canRunSpeedTest ? 1 : 0) + (canToggleWifi ? 1 : 0)
  readonly property bool qrHeaderHasCursor: cursorActive && focusSection === "header" && headerIndex === qrHeaderIndex
  readonly property bool speedHeaderHasCursor: cursorActive && focusSection === "header" && headerIndex === speedHeaderIndex
  readonly property bool toggleHeaderHasCursor: cursorActive && focusSection === "header" && headerIndex === toggleHeaderIndex
  readonly property string toggleHint: Networking.wifiEnabled ? strings.t("network.turnWifiOff") : strings.t("network.turnWifiOn")
  // China offers Alibaba's resolver in place of Cloudflare's and Google's
  // (docs/regions.md); the region comes with the DNS reading.
  property string region: "global"
  readonly property var dnsProviders: region === "cn" ? ["DHCP", "AliDNS", "Custom"] : ["DHCP", "Cloudflare", "Google", "Custom"]
  property int dnsIndex: 0
  // ["2.4", "5", ...], or empty when there is nothing to choose between.
  // Wi-Fi only: on Ethernet the band of a secondary radio is not what the
  // panel is describing.
  // `bandBusy` keeps the section mounted across the reconnect a band change
  // causes: `kind` stops being "wifi" for a second or two in the middle of it,
  // and without this the whole segment would vanish and rebuild itself.
  // Worth showing when there is a real choice, or when a pin is in force even
  // though only one band answers right now -- otherwise the Automatic switch
  // vanishes and the pin becomes unclearable from the panel.
  readonly property bool canSelectBand: (kind === "wifi" || bandBusy || switchingNetwork)
    && (bandAvailable.length > 1 || bandPinned)
  // While a change is in flight, show the state that was asked for rather than
  // the one still in force, so the row answers the click immediately instead of
  // after the reconnect. actionProc puts it back if the change failed.
  readonly property string bandEffective: pendingBand !== "" ? pendingBand : bandSelected
  readonly property bool bandPinned: bandEffective !== "auto"
  // Under Automatic there is nothing to pick, so the pills collapse away and
  // the header states the live band instead.
  readonly property bool bandPillsVisible: canSelectBand && bandPinned
  readonly property string bandSectionTitle: Model.bandSectionTitle(bandEffective, bandCurrent, Commons.I18n.t, Commons.I18n.formatNumber)
  readonly property bool bandBusy: pendingBand !== ""
  // The DNS pills show a choice the moment it's made, and fall back if it fails.
  readonly property string dnsEffective: pendingDnsProvider !== "" ? pendingDnsProvider : dnsProvider
  // The speed test needs an interface to test, so its hero action only
  // appears once there is one.
  readonly property bool canRunSpeedTest: !!info.iface
  property int bandIndex: 0
  // The band section has up to two cursor rows: the Automatic switch on the
  // header line, then the pills. Same shape as wifiActionFocused.
  property bool bandAutoFocused: true

  onHeaderActionCountChanged: clampHeaderIndex()

  // Availability shifts as scans land, so the option list can shrink out from
  // under the cursor. Clamp the index and evacuate the section before it
  // disappears, or the panel is left highlighting nothing.
  onBandAvailableChanged: {
    if (bandIndex > bandAvailable.length - 1) bandIndex = Math.max(0, bandAvailable.length - 1)
  }

  onCanSelectBandChanged: {
    if (!canSelectBand && focusSection === "band") {
      focusSection = "dns"
      bandAutoFocused = true
    }
  }

  // Collapsing the pills out from under the cursor would leave it pointing at
  // nothing, so send it up to the switch that is still on screen.
  onBandPillsVisibleChanged: {
    if (!bandPillsVisible) bandAutoFocused = true
  }

  function clampHeaderIndex() {
    var max = Math.max(0, headerActionCount - 1)
    if (headerIndex > max) headerIndex = max
    if (headerIndex < 0) headerIndex = 0
  }

  function selectHeaderByDelta(delta) {
    headerIndex = Math.max(0, Math.min(headerActionCount - 1, headerIndex + delta))
  }

  function toggleNetwork() {
    if (!networkManagerAvailable) return
    Quickshell.execDetached([root.scriptPath("toggle-wifi.sh"), Networking.wifiEnabled ? "off" : "on"])
  }

  ShellIpc {
    target: "fbnmtz.network-plus"

    function open() { root.open() }
    function close() { root.close() }
    function show() { root.open() }
    function hide() { root.close() }
    function toggle() { root.toggle() }
    function toggleNetwork() { root.toggleNetwork() }
    // Compat routes for configs that summon the centered cards through the
    // network target; both cards are their own plugins now.
    function showQr() { root.summonWifiQr(true) }
    function speedTest() { root.summonSpeedTest() }
    function openCaptivePortal() { root.openCaptivePortal() }
    function checkConnectivity() { root.checkConnectivity() }
  }

  function activateHeader() {
    if (headerIndex === qrHeaderIndex) summonWifiQr()
    else if (headerIndex === speedHeaderIndex) summonSpeedTest()
    else if (headerIndex === toggleHeaderIndex) toggleNetwork()
  }

  function setHeaderCursor(index) {
    cursorActive = true
    focusSection = "header"
    headerIndex = index
  }

  function selectDnsByDelta(delta) {
    dnsIndex = Math.max(0, Math.min(dnsProviders.length - 1, dnsIndex + delta))
  }

  function activateDns() {
    if (dnsIndex < 0 || dnsIndex >= dnsProviders.length) return
    setDns(dnsProviders[dnsIndex])
  }

  function selectBandByDelta(delta) {
    bandIndex = Math.max(0, Math.min(bandAvailable.length - 1, bandIndex + delta))
  }

  function activateBand() {
    if (bandAutoFocused) {
      toggleBandAuto()
      return
    }
    if (bandIndex < 0 || bandIndex >= bandAvailable.length) return
    setBand(bandAvailable[bandIndex])
  }

  // Switching Automatic off has to commit to something, so it pins whatever
  // band the radio already landed on -- the reading the pills are showing.
  function toggleBandAuto() {
    if (bandSelected !== "auto") {
      setBand("auto")
      return
    }
    if (bandCurrent === "") return
    setBand(bandCurrent)
  }

  // Park the cursor on the pinned band, so opening the panel highlights the
  // pill the user would expect. Under Automatic there are no pills, so the
  // cursor belongs on the switch.
  function syncBandIndex() {
    var idx = bandAvailable.indexOf(bandSelected)
    bandIndex = idx >= 0 ? idx : 0
    bandAutoFocused = !bandPillsVisible
  }

  function bandLabel(band) {
    return Model.bandLabel(band, Commons.I18n.t, Commons.I18n.formatNumber)
  }

  function bandTooltip(band) {
    return Model.bandTooltip(band, Commons.I18n.t, Commons.I18n.formatNumber)
  }

  // Single cursor model: exactly one highlighted spot across the whole
  // panel, located via `focusSection` + (`headerIndex` | `dnsIndex` |
  // `selectedIndex`). Mouse hover and keyboard nav both mutate this state
  // at the root; items never read containsMouse for visuals. See
  // CursorSurface for the shared chrome shared by rows and pills.
  readonly property color hoverFill: bar ? Style.hoverFillFor(bar.foreground, Commons.Color.accent) : "transparent"
  readonly property color selectedFill: bar ? Style.selectedFillFor(bar.foreground, Commons.Color.accent) : "transparent"

  // scannerEnabled lives on the shared WifiDevice, which has no reference
  // counting, and a bar widget is instantiated once per monitor. Tracking the
  // device this instance turned scanning on for keeps the release correct when
  // the panel closes, the device is replaced, or the widget is destroyed —
  // without a closed instance ever claiming the scanner.
  property var scannerDevice: null

  function setScannerEnabled(enabled) {
    var nextDevice = opened ? wifiDevice : null

    if (scannerDevice && scannerDevice !== nextDevice)
      scannerDevice.scannerEnabled = false

    scannerDevice = nextDevice

    if (scannerDevice && scannerDevice.scannerEnabled !== enabled)
      scannerDevice.scannerEnabled = enabled
  }

  function otherPanelOpen() {
    if (!bar || typeof bar.moduleWidgets !== "function") return false
    var peers = bar.moduleWidgets(moduleName)
    for (var i = 0; i < peers.length; i++)
      if (peers[i] && peers[i] !== root && peers[i].opened === true) return true
    return false
  }

  function releaseScanner() {
    if (!scannerDevice) return
    if (otherPanelOpen()) scannerDevice = null
    else setScannerEnabled(false)
  }

  Component.onDestruction: {
    if (scannerDevice && !otherPanelOpen()) scannerDevice.scannerEnabled = false
  }

  // KeyboardPanel primes layer-shell focus whenever the panel opens. That's
  // what makes the SUPER+CTRL+W keybind land here with navigation ready.
  onOpenedChanged: {
    if (opened) {
      refresh(!(wifiDevice && wifiDevice.scannerEnabled))
      selectedIndex = wifiNetworks.length > 0 ? 0 : -1
      wifiActionFocused = false
      focusSection = hasCaptivePortal ? "portal" : (wifiNetworks.length > 0 ? "wifi" : "dns")
      var idx = dnsProviders.indexOf(dnsProvider)
      dnsIndex = idx >= 0 ? idx : 0
      syncBandIndex()
      cursorActive = hasCaptivePortal
      if (cfgEgressFetchEnabled && cfgShowEgressIp) refreshEgressIp(false)
    } else {
      // Drop a restart armed by this open: without it a close/reopen inside
      // the 100ms window reuses the running timer and re-enables the scanner
      // almost immediately, undoing the deferral #6605 restored.
      scanRestart.stop()
      // Reset throughput tracking so the next open doesn't compute a fake
      // rate from a sample taken minutes ago.
      prevSampleTime = 0
      downloadRate = 0
      uploadRate = 0
      pingIface = ""
      routerPingSamples = []
      internetPingSamples = []
      routerPingLatency = -1
      internetPingLatency = -1
      internetPingPacketLoss = 0
      // Quickshell's WifiDevice.scannerEnabled write is synchronous on D-Bus
      // (~80-100ms), so wait for KeyboardPanel's close fade to finish
      // (panel.onVisibleChanged) before releasing it; release now only if the
      // panel is already hidden.
      if (!panel.visible) releaseScanner()
    }
  }

  // When the passphrase prompt closes (Esc / Cancel / success) restore
  // focus to the keyCatcher so j/k/Enter resume working without a click.
  // The KeyboardPanel's focusTarget covers initial popup-open; this handles
  // the inline-editor case where focus was handed off to a child.
  onPasswordSsidChanged: {
    if (passwordSsid === "" && opened) {
      passwordText = ""
      Qt.callLater(function() { if (panel.loadedContent) panel.loadedContent.forceActiveFocus() })
    }
  }

  // Keep selectedIndex valid as scans refresh the network list.
  // If the list empties (station gone, e.g. wifi off), bounce the cursor
  // back to the DNS row so the panel doesn't end up with no cursor at all.
  onWifiNetworksChanged: {
    if (wifiNetworks.length === 0) {
      selectedIndex = -1
      wifiActionFocused = false
      if (focusSection === "wifi") focusSection = "dns"
    } else if (passwordSsid !== "") {
      var passwordIndex = wifiIndexForSsid(passwordSsid)
      if (passwordIndex >= 0) {
        selectedIndex = passwordIndex
        focusSection = "wifi"
      }
    } else if (cursorSsid !== null && wifiIndexForSsid(cursorSsid) >= 0) {
      selectedIndex = wifiIndexForSsid(cursorSsid)
    } else if (selectedIndex >= wifiNetworks.length) {
      selectedIndex = wifiNetworks.length - 1
    } else if (selectedIndex < 0 && opened) {
      selectedIndex = 0
    }

    if (selectedIndex < 0 || selectedIndex >= wifiNetworks.length || !canForgetNetwork(wifiNetworks[selectedIndex])) {
      wifiActionFocused = false
    }
  }

  onWifiDeviceChanged: {
    setScannerEnabled(true)
    syncWifiNetworks()
    resetActiveApSignal()
  }

  onWifiNetworkObjectsChanged: syncWifiNetworks()
  onWifiStateKeyChanged: Qt.callLater(rebuildWifiRows)

  function selectByDelta(delta) {
    if (wifiNetworks.length === 0) { selectedIndex = -1; return }
    if (selectedIndex < 0) selectedIndex = delta > 0 ? 0 : wifiNetworks.length - 1
    else selectedIndex = Math.max(0, Math.min(wifiNetworks.length - 1, selectedIndex + delta))
    wifiActionFocused = false
  }

  function canForgetNetwork(net) {
    return Model.canForgetNetwork(net)
  }

  function canShareNetwork(net) {
    if (!net || !net.connected) return false
    return net.security !== WifiSecurityType.Wpa2Eap && net.security !== WifiSecurityType.WpaEap
  }

  function selectWifiActionByDelta(delta) {
    if (selectedIndex < 0 || selectedIndex >= wifiNetworks.length) return
    if (!canForgetNetwork(wifiNetworks[selectedIndex])) {
      wifiActionFocused = false
      return
    }
    if (delta > 0) wifiActionFocused = true
    else if (delta < 0) wifiActionFocused = false
  }

  // Enter/Space on the highlighted row. Mirrors row-click semantics:
  // connected → disconnect, credentials-required/unknown → prompt,
  // passwordless/known → connect.
  function activateSelected() {
    if (busy || selectedIndex < 0 || selectedIndex >= wifiNetworks.length) return
    var net = wifiNetworks[selectedIndex]
    if (!net) return
    if (wifiActionFocused && canForgetNetwork(net)) { forget(net); return }
    // Only act on a row that still resolves. disconnect() falls back to
    // connectedWifiNetwork when handed null, so a row left stale by scan churn
    // would otherwise tear down whatever is connected now instead.
    if (net.connected) { disconnectRow(net.ssid); return }
    if (requiresCredentials(net.security) && !net.known) { openPasswordPrompt(net.ssid); return }
    connectDirectly(net.ssid)
  }

  // Bar pill state, derived from the native NetworkManager service so the
  // icon reflects connection changes without polling. Wired is preferred
  // when both are up, matching the default-route device.
  readonly property var wiredDevice: findDevice(DeviceType.Wired)
  readonly property string kind: {
    if (wiredDevice && wiredDevice.connected) return "ethernet"
    if (connectedWifiNetwork) return "wifi"
    // NetworkManager can leave the active profile out of the device's
    // AvailableConnections, and Quickshell only builds known networks from
    // that list. An OWE transition-mode network does this between scans: the
    // in-use access point carries the hidden "_owetm_" SSID, so the profile
    // for the open SSID looks out of range even while it is connected. Trust
    // the device's own state then instead of flickering to disconnected.
    if (wifiDevice && wifiDevice.connected) return "wifi"
    return "disconnected"
  }
  readonly property int signalStrength: kind === "wifi"
    ? Model.connectedSignalStrength(connectedWifiNetwork ? connectedWifiNetwork.signalStrength : 0, activeApSignal)
    : -1
  // Filled by activeApSignalPoll from nmcli while the connected network has no
  // strength of its own to report.
  property int activeApSignal: -1
  readonly property bool needsActiveApSignal: kind === "wifi"
    && !(connectedWifiNetwork && connectedWifiNetwork.signalStrength > 0)
  // Bumped whenever the cached reading stops describing the current link, so
  // an nmcli read still in flight from before cannot write a stale strength.
  property int activeApSignalGeneration: 0
  property int activeApSignalRequest: -1
  onKindChanged: if (kind !== "wifi") resetActiveApSignal()

  // Switching Wi-Fi networks always passes through a non-"wifi" kind (both the
  // device and the old network drop out of the connected state while the new
  // profile activates), so this also covers a change of network.
  function resetActiveApSignal() {
    activeApSignal = -1
    activeApSignalGeneration++
  }

  function pollActiveApSignal() {
    if (activeApSignalProc.running) return
    activeApSignalRequest = activeApSignalGeneration
    activeApSignalProc.command = [root.scriptPath("active-ap-signal.sh"), root.wifiDevice ? String(root.wifiDevice.name || "") : ""]
    activeApSignalProc.running = true
  }

  function finishActiveApSignal(raw) {
    if (activeApSignalRequest !== activeApSignalGeneration) {
      // The link changed mid-read and the restarted poll skipped while this
      // one was running; read again now instead of a full interval later.
      if (needsActiveApSignal) activeApSignalPoll.restart()
      return
    }
    activeApSignal = Model.parseActiveApSignal(raw)
  }

  function copyToClipboard(value) {
    if (!value || !root.bar || clipboardProc.running) return
    clipboardProc.payload = String(value)
    clipboardProc.stdinEnabled = true
    clipboardProc.command = [root.scriptPath("copy-clipboard.sh")]
    clipboardProc.running = true
  }

  // NetworkManager performs the HTTP probe (including unexpected page bodies,
  // not just redirects). Consume its native notifications rather than running
  // a second curl loop or mistaking an ordinary timeout for a captive portal.
  readonly property bool connectivityChecksEnabled: networkManagerAvailable
    && Networking.canCheckConnectivity && Networking.connectivityCheckEnabled
  readonly property string connectivity: Model.connectivityState(kind, Networking.connectivity, {
    Portal: NetworkConnectivity.Portal, Limited: NetworkConnectivity.Limited,
    Full: NetworkConnectivity.Full, None: NetworkConnectivity.None
  }, connectivityChecksEnabled, limitedSettled)
  // A network switch passes through Limited for a fraction of a second while
  // NetworkManager's first probe is in flight. Wait that out rather than flash
  // the outage warning on every connect.
  readonly property bool nativeLimited: Networking.connectivity === NetworkConnectivity.Limited
  property bool limitedSettled: false
  onNativeLimitedChanged: if (!nativeLimited) limitedSettled = false
  Timer {
    id: limitedSettle
    interval: 3000
    running: root.nativeLimited
    onTriggered: root.limitedSettled = true
  }
  readonly property bool hasCaptivePortal: connectivity === "portal"
  readonly property bool restricted: hasCaptivePortal || connectivity === "limited"
  readonly property string icon: Model.connectionIcon(kind, signalStrength, connectivity)
  // Keyed on the device rather than the SSID: on an OWE transition-mode
  // network the listed network comes and goes with every scan while the link
  // stays up, and a real network switch already passes through "disconnected".
  readonly property string connectionKey: kind === "wifi" && wifiDevice
    ? kind + ":" + wifiDevice.name
    : (kind === "ethernet" && wiredDevice ? kind + ":" + wiredDevice.name : "")

  onConnectionKeyChanged: Qt.callLater(checkConnectivity)
  onConnectivityChecksEnabledChanged: Qt.callLater(checkConnectivity)
  onHasCaptivePortalChanged: {
    if (hasCaptivePortal && opened && passwordSsid === "") {
      focusSection = "portal"
      cursorActive = true
    } else if (!hasCaptivePortal && focusSection === "portal") {
      focusSection = headerActionCount > 0 ? "header" : "dns"
      headerIndex = 0
    }
  }
  onRestrictedChanged: {
    connectionPhraseSwap.stop()
    if (panel.loadedContent) panel.loadedContent.heroMeta.opacity = 1.0
  }

  function checkConnectivity() {
    if (connectivityChecksEnabled && kind !== "disconnected") Networking.checkConnectivity()
  }

  function openCaptivePortal() {
    if (!hasCaptivePortal) return
    // Explicit user action only. argv (not a shell string), and a fixed HTTP
    // URL: let the browser handle the redirect without trusting portal input.
    // The command pauses a Tailscale exit node and re-checks quickly until the
    // sign-in completes.
    Quickshell.execDetached([root.scriptPath("open-captive-portal.sh"), Model.captivePortalUrl])
    close()
  }

  // Keep checking while login is needed, even with the panel closed in favour
  // of the browser. Normal connected operation relies on NM's own schedule.
  Timer {
    id: connectivityPoll
    interval: 10000
    repeat: true
    running: root.restricted && root.connectivityChecksEnabled
    onTriggered: root.checkConnectivity()
  }

  // The share card is its own panel plugin (omarchy.wifiqr) so a replacement
  // design can take it over; summon() routes to whichever implementation is
  // enabled. The panel's own button pins the interface it is showing. The
  // IPC route forces self-detection instead: details polling stops while the
  // panel is closed, so its cached interface can be stale.
  function summonWifiQr(forceDetect) {
    controller.hide()
    cancelPasswordPrompt()
    var payload = {}
    if (!forceDetect && info.type === "wifi" && info.iface) {
      payload.iface = info.iface
      if (info.ssid) payload.ssid = info.ssid
    }
    bar.shell.summon("omarchy.wifiqr", JSON.stringify(payload))
  }

  function refresh(scanWifi) {
    checkConnectivity()
    if (scanWifi === undefined) scanWifi = false
    if (!detailsProc.running) detailsProc.running = true
    refreshExtraInterfaces()
    if (cfgShowDns) refreshDnsServers()
    if (!dnsProc.running) {
      dnsProc.command = [root.scriptPath("dns-status.sh")]
      dnsProc.running = true
    }
    if (!bandProc.running) {
      bandProc.command = [root.scriptPath("network-band.sh")]
      bandProc.running = true
    }
    // A closed panel has no nearby-network list to fill, and bare refresh()
    // reaches here from action completion, timeouts and construction.
    if (opened && wifiDevice) {
      if (scanWifi) {
        scanning = true
        setScannerEnabled(false)
        scanRestart.start()
      } else {
        setScannerEnabled(true)
      }
    }
    syncWifiNetworks()
  }

  function refreshExtraInterfaces() {
    if (extraInterfacesProc.running) return
    extraInterfacesProc.running = true
  }

  function refreshDnsServers() {
    if (!cfgShowDns) { dnsServerList = []; pendingDnsServersIface = ""; return }
    var iface = effectiveInterface || ""
    if (!iface) {
      dnsServerList = []
      pendingDnsServersIface = ""
      return
    }
    if (dnsServersProc.running) {
      pendingDnsServersIface = iface
      return
    }
    pendingDnsServersIface = ""
    dnsServersProc.ifaceArg = iface
    dnsServersProc.command = [root.scriptPath("dns-servers.sh"), iface]
    dnsServersProc.running = true
  }

  function refreshEgressIp(force) {
    if (!cfgShowEgressIp) return
    // When disabled, only explicit user click (force) is allowed.
    if (!cfgEgressFetchEnabled && !force) return
    if (egressIpProc.running) return
    var now = Date.now()
    if (!force && egressIpFetchedAt > 0 && (now - egressIpFetchedAt) < 120000 && egressIp !== "") return
    egressIpProc.command = ["bash", scriptPath("egress-ip.sh"), root.effectiveInterface]
    egressIpProc.running = true
  }

  function refreshConfigInterfaces() {
    if (configInterfacesProc.running) return
    configInterfacesProc.running = true
  }

  function refreshDeps() {
    if (depsProc.running) return
    depsProc.running = true
  }

  function depMissing(name) {
    return depStatus && depStatus[name] === false
  }

  function isValidIpv4(addr) {
    var m = /^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(String(addr || "").trim())
    if (!m) return false
    for (var i = 1; i <= 4; i++) {
      var n = parseInt(m[i], 10)
      if (n < 0 || n > 255) return false
    }
    return true
  }

  function validateCustomDnsInput(raw) {
    var parts = String(raw || "").trim().split(/[,\s]+/).filter(function(s) { return s.length > 0 })
    if (parts.length === 0) return { ok: false, servers: [], error: "empty" }
    for (var i = 0; i < parts.length; i++) {
      if (!isValidIpv4(parts[i])) return { ok: false, servers: [], error: "invalid:" + parts[i] }
    }
    return { ok: true, servers: parts, error: "" }
  }

  function openCustomDnsEditor() {
    customDnsError = ""
    customDnsText = ""
    customDnsEditing = true
  }

  function cancelCustomDnsEditor() {
    customDnsEditing = false
    customDnsError = ""
    customDnsText = ""
  }

  function submitCustomDns() {
    var v = validateCustomDnsInput(customDnsText)
    if (!v.ok) {
      customDnsError = v.error === "empty"
        ? strings.t("network.dnsCustomEmpty")
        : strings.t("network.dnsCustomInvalid").arg(v.error.replace("invalid:", ""))
      return
    }
    if (actionProc.running) return
    customDnsError = ""
    var servers = v.servers.join(",")
    root.pendingDnsProvider = "Custom"
    actionProc.command = [root.scriptPath("set-custom-dns.sh"), servers]
    actionProc.running = true
  }

  function isValidIpv4List(raw) {
    var parts = String(raw || "").trim().split(/[,\s]+/).filter(function(s) { return s.length > 0 })
    if (parts.length === 0) return false
    for (var i = 0; i < parts.length; i++) {
      if (!isValidIpv4(parts[i])) return false
    }
    return true
  }

  function normalizeIpv4List(raw) {
    return String(raw || "").trim().split(/[,\s]+/).filter(function(s) { return s.length > 0 }).join(",")
  }

  function ipv4ToInt(ip) {
    var p = String(ip || "").trim().split(".")
    if (p.length !== 4) return null
    var n = 0
    for (var i = 0; i < 4; i++) {
      var v = parseInt(p[i], 10)
      if (!isFinite(v) || v < 0 || v > 255) return null
      n = ((n * 256) + v) >>> 0
    }
    return n >>> 0
  }

  function prefixToMask(prefix) {
    var p = parseInt(prefix, 10)
    if (!isFinite(p) || p < 0 || p > 32) return null
    if (p === 0) return 0
    return (0xFFFFFFFF << (32 - p)) >>> 0
  }

  function sameSubnet(ip, gateway, prefix) {
    var a = ipv4ToInt(ip)
    var b = ipv4ToInt(gateway)
    var m = prefixToMask(prefix)
    if (a === null || b === null || m === null) return false
    return ((a & m) >>> 0) === ((b & m) >>> 0)
  }

  function validateManualNetwork(ip, prefix, gateway, dns) {
    if (!isValidIpv4(ip)) return strings.t("network.manualIpInvalid")
    var p = parseInt(prefix, 10)
    if (!isFinite(p) || p < 1 || p > 32) return strings.t("network.manualIpInvalid")
    if (gateway && !isValidIpv4(gateway)) return strings.t("network.manualIpInvalid")
    if (gateway && !sameSubnet(ip, gateway, p)) return strings.t("network.gatewaySubnetInvalid")
    if (dns && !isValidIpv4List(dns)) return strings.t("network.manualIpInvalid")
    return ""
  }

  function requestApplyNetworkMode() {
    var iface = configIface || effectiveInterface || ""
    manualIpError = ""
    confirmApplyOpen = false
    if (!iface) { manualIpError = strings.t("network.manualIpInvalid"); return }
    if (configInterfaces.length > 0) {
      var okIface = false
      for (var i = 0; i < configInterfaces.length; i++) if (configInterfaces[i].name === iface) { okIface = true; break }
      if (!okIface) { manualIpError = strings.t("network.manualIpInvalid"); return }
    }

    if (ipMode === "manual") {
      var ip = String(manualIpAddress || "").trim()
      var prefix = String(manualPrefix || "").trim()
      var gateway = String(manualGateway || "").trim()
      var dns = String(manualDns || "").trim()
      var err = validateManualNetwork(ip, prefix, gateway, dns)
      if (err) { manualIpError = err; return }
    }

    if (connectionNameProc.running) return
    connectionNameProc.iface = iface
    connectionNameProc.mode = ipMode
    connectionNameProc.command = [root.scriptPath("connection-for-interface.sh"), iface]
    connectionNameProc.running = true
  }

  function applyNetworkModeConfirmed() {
    var iface = pendingApplyIface || configIface || effectiveInterface || ""
    var mode = pendingApplyMode || ipMode
    manualIpError = ""
    confirmApplyOpen = false
    if (!iface) { manualIpError = strings.t("network.manualIpInvalid"); return }

    if (mode === "dhcp") {
      manualIpProc.command = [root.scriptPath("set-ip-mode.sh"), "dhcp", iface, "", "", "", ""]
      manualIpProc.running = true
      return
    }

    var ip = String(manualIpAddress || "").trim()
    var prefix = String(manualPrefix || "").trim()
    var gateway = String(manualGateway || "").trim()
    var dns = String(manualDns || "").trim()
    var err = validateManualNetwork(ip, prefix, gateway, dns)
    if (err) { manualIpError = err; return }
    var p = parseInt(prefix, 10)

    manualIpProc.command = [root.scriptPath("set-ip-mode.sh"), "manual", iface, ip, String(p), gateway, dns ? normalizeIpv4List(dns) : ""]
    manualIpProc.running = true
  }

  function updateExtraInterfaces(raw) {
    var lines = String(raw || "").trim().split(/\r?\n/)
    var list = []
    for (var i = 0; i < lines.length; i++) {
      var parts = lines[i].split(":")
      if (parts.length < 2) continue
      var name = (parts[0] || "").trim()
      var type = (parts[1] || "").trim().toLowerCase()
      var state = (parts[2] || "").trim().toLowerCase()
      var up = parts.length >= 4 ? (parts[3] || "").trim() === "1" : (state === "connected" || state === "100" || state.indexOf("connected") === 0)
      if (!name || name === "lo") continue
      if (name.indexOf("p2p-dev-") === 0 || type.indexOf("wifi-p2p") !== -1) continue
      if (!up) continue
      var dtype = DeviceType.Ethernet
      if (type.indexOf("wifi") !== -1 || type.indexOf("wireless") !== -1) dtype = DeviceType.Wifi
      else if (type.indexOf("ethernet") !== -1) dtype = DeviceType.Ethernet
      else dtype = DeviceType.Unknown
      list.push({ name: name, type: dtype, connected: state === "connected" || state === "100" || state.indexOf("connected") === 0 })
    }
    extraInterfaces = list
  }

  function formatHeaderSpeed(mbps) {
    return Model.formatHeaderSpeed(mbps, Commons.I18n.formatNumber)
  }

  function formatHeaderFreq(mhz) {
    return Model.formatHeaderFreq(mhz, Commons.I18n.formatNumber)
  }

  function headerDetail() {
    return Model.headerDetail(info, Commons.I18n.formatNumber)
  }

  function updateDetails(raw) {
    var next = Model.parseKeyValue(raw)

    // A band change tears the link down and brings it back, and the status
    // command reports nothing at all while there is no route. Publishing that
    // would blank every stat and unmount the whole section mid-toggle, so the
    // last good sample stands until the reconnect settles. A real disconnect is
    // still reported, because nothing is in flight then.
    if (bandBusy && !next.iface) return

    info = next
    updateThroughput(next)
    updatePingLatency(next)
    if (selectedInterface && selectedInterface !== (next.iface || "")) fetchSelectedInterfaceInfo()
  }

  function handleSelectedInterfaceChanged() {
    if (!selectedInterface || selectedInterface === (info.iface || "")) {
      selectedInterfaceInfo = {}
      return
    }
    fetchSelectedInterfaceInfo()
  }

  function fetchSelectedInterfaceInfo() {
    if (!selectedInterface || selectedInterfaceProc.running) return
    selectedInterfaceProc.command = [root.scriptPath("interface-details.sh"), selectedInterface]
    selectedInterfaceProc.running = false
    selectedInterfaceProc.running = true
  }

  function updateSelectedInterfaceDetails(raw) {
    selectedInterfaceInfo = Model.parseKeyValue(raw)
  }

  function updateThroughput(next) {
    var state = Model.throughputState({
      prevIface: prevIface,
      prevRxBytes: prevRxBytes,
      prevTxBytes: prevTxBytes,
      prevSampleTime: prevSampleTime,
      downloadRate: downloadRate,
      uploadRate: uploadRate
    }, next, Date.now() / 1000)

    prevIface = state.prevIface
    prevRxBytes = state.prevRxBytes
    prevTxBytes = state.prevTxBytes
    prevSampleTime = state.prevSampleTime
    downloadRate = state.downloadRate
    uploadRate = state.uploadRate
  }

  function updatePingLatency(next) {
    var state = Model.pingLatencyState({
      pingIface: pingIface,
      routerPingSamples: routerPingSamples,
      internetPingSamples: internetPingSamples
    }, next, pingHistoryWindow, pingAverageWindow)

    pingIface = state.pingIface
    routerPingSamples = state.routerPingSamples
    internetPingSamples = state.internetPingSamples
    routerPingLatency = state.routerPingLatency
    internetPingLatency = state.internetPingLatency
    internetPingPacketLoss = state.internetPingPacketLoss
  }

  function formatBytes(bytes) {
    return Model.formatBytes(bytes, Commons.I18n.formatNumber)
  }

  function formatRate(bytesPerSec) {
    return Model.formatRate(bytesPerSec, Commons.I18n.formatNumber)
  }

  function formatPingLatency(ms) {
    return Model.formatPingLatency(ms, hasInternetPing, Commons.I18n.t, Commons.I18n.formatNumber)
  }

  function formatPacketLoss(percent) {
    return Model.formatPacketLoss(percent, hasInternetPing, Commons.I18n.formatNumber)
  }

  // Prefer a connected device: a machine can expose several NICs of the
  // same type (e.g. an idle onboard port alongside the active adapter),
  // and the first-enumerated one may be carrierless.
  function findDevice(type) {
    var devices = networkDevices || []
    var fallback = null
    for (var i = 0; i < devices.length; i++) {
      var device = devices[i]
      if (!device || device.type !== type) continue
      if (device.connected) return device
      if (!fallback) fallback = device
    }
    return fallback
  }

  function findConnectedWifiNetwork() {
    var networks = wifiNetworkObjects || []
    for (var i = 0; i < networks.length; i++) {
      if (networks[i] && networks[i].connected) return networks[i]
    }
    return null
  }

  function isSsidHidden(ssid) {
    var name = String(ssid || "")
    if (!name) return false
    return (hiddenSsids || []).indexOf(name) !== -1
  }

  function hideSsid(ssid) {
    var name = String(ssid || "")
    if (!name || isSsidHidden(name)) return
    hiddenSsids = (hiddenSsids || []).concat([name])
    saveHiddenSsids()
    rebuildWifiRows()
  }

  function unhideSsid(ssid) {
    var name = String(ssid || "")
    hiddenSsids = (hiddenSsids || []).filter(function(s) { return s !== name })
    saveHiddenSsids()
    rebuildWifiRows()
  }

  function saveHiddenSsids() {
    hiddenSsidsSaveProc.payload = JSON.stringify(hiddenSsids || [])
    hiddenSsidsSaveProc.stdinEnabled = true
    hiddenSsidsSaveProc.command = [root.scriptPath("write-state-file.sh"), hiddenSsidsPath]
    hiddenSsidsSaveProc.running = true
  }

  function loadHiddenSsids() {
    hiddenSsidsFile.reload()
  }

  function configObject() {
    return {
      showPing: cfgShowPing,
      showRates: cfgShowRates,
      showTransfer: cfgShowTransfer,
      showIp: cfgShowIp,
      showNetmask: cfgShowNetmask,
      showGateway: cfgShowGateway,
      showInterface: cfgShowInterface,
      showMac: cfgShowMac,
      showDns: cfgShowDns,
      showEgressIp: cfgShowEgressIp,
      egressFetchEnabled: cfgEgressFetchEnabled,
      speedtestPublicIp: cfgSpeedtestPublicIp,
      speedtestProvider: cfgSpeedtestProvider,
      speedtestAsn: cfgSpeedtestAsn,
      speedtestSaveHistory: cfgSpeedtestSaveHistory,
      qualityMonitoringEnabled: qCfgMonitoringEnabled,
      meteredCare: qCfgMeteredCare,
      contentSpeed: qCfgContentSpeed,
      notifyOutage: qCfgNotifyOutage,
      updateCheck: qCfgUpdateCheck,
      internetAnchor: qCfgInternetAnchor,
      probeIntervalMs: qCfgProbeIntervalMs,
      contentSpeedIntervalMin: qCfgContentSpeedIntervalMin,
      peakEngine: qCfgPeakEngine,
      planDownMbps: qCfgPlanDownMbps,
      planUpMbps: qCfgPlanUpMbps,
      historyDays: qCfgHistoryDays,
      throughputWindowS: qCfgThroughputWindowS
    }
  }

  function applyConfig(obj) {
    var c = obj || {}
    if (typeof c.showPing === "boolean") cfgShowPing = c.showPing
    if (typeof c.showRates === "boolean") cfgShowRates = c.showRates
    if (typeof c.showTransfer === "boolean") cfgShowTransfer = c.showTransfer
    if (typeof c.showIp === "boolean") cfgShowIp = c.showIp
    if (typeof c.showNetmask === "boolean") cfgShowNetmask = c.showNetmask
    if (typeof c.showGateway === "boolean") cfgShowGateway = c.showGateway
    if (typeof c.showInterface === "boolean") cfgShowInterface = c.showInterface
    if (typeof c.showMac === "boolean") cfgShowMac = c.showMac
    if (typeof c.showDns === "boolean") cfgShowDns = c.showDns
    if (typeof c.showEgressIp === "boolean") cfgShowEgressIp = c.showEgressIp
    if (typeof c.egressFetchEnabled === "boolean") cfgEgressFetchEnabled = c.egressFetchEnabled
    if (typeof c.speedtestPublicIp === "boolean") cfgSpeedtestPublicIp = c.speedtestPublicIp
    if (typeof c.speedtestProvider === "boolean") cfgSpeedtestProvider = c.speedtestProvider
    if (typeof c.speedtestAsn === "boolean") cfgSpeedtestAsn = c.speedtestAsn
    if (typeof c.speedtestSaveHistory === "boolean") cfgSpeedtestSaveHistory = c.speedtestSaveHistory

    // Quality monitoring (privacy-first defaults when missing).
    if (typeof c.qualityMonitoringEnabled === "boolean") qCfgMonitoringEnabled = c.qualityMonitoringEnabled
    if (typeof c.meteredCare === "boolean") qCfgMeteredCare = c.meteredCare
    if (typeof c.contentSpeed === "boolean") qCfgContentSpeed = c.contentSpeed
    if (typeof c.notifyOutage === "boolean") qCfgNotifyOutage = c.notifyOutage
    if (typeof c.updateCheck === "boolean") qCfgUpdateCheck = c.updateCheck
    if (typeof c.internetAnchor === "string" && c.internetAnchor.length > 0) qCfgInternetAnchor = c.internetAnchor
    if (typeof c.probeIntervalMs === "number") qCfgProbeIntervalMs = Math.max(250, Math.min(5000, Math.round(c.probeIntervalMs)))
    if (typeof c.contentSpeedIntervalMin === "number") qCfgContentSpeedIntervalMin = Math.max(15, Math.min(1440, Math.round(c.contentSpeedIntervalMin)))
    if (typeof c.peakEngine === "string" && c.peakEngine.length > 0) qCfgPeakEngine = c.peakEngine
    if (typeof c.planDownMbps === "number") qCfgPlanDownMbps = Math.max(0, Math.round(c.planDownMbps))
    if (typeof c.planUpMbps === "number") qCfgPlanUpMbps = Math.max(0, Math.round(c.planUpMbps))
    if (typeof c.historyDays === "number") qCfgHistoryDays = Math.max(1, Math.min(90, Math.round(c.historyDays)))
    if (typeof c.throughputWindowS === "number") qCfgThroughputWindowS = Math.max(1, Math.min(60, Math.round(c.throughputWindowS)))
  }

  function setQualitySetting(key, value) {
    if (key === "qualityMonitoringEnabled") qCfgMonitoringEnabled = !!value
    else if (key === "meteredCare") qCfgMeteredCare = !!value
    else if (key === "contentSpeed") qCfgContentSpeed = !!value
    else if (key === "notifyOutage") qCfgNotifyOutage = !!value
    else if (key === "updateCheck") qCfgUpdateCheck = !!value
    else if (key === "internetAnchor") qCfgInternetAnchor = String(value || "1.1.1.1")
    else if (key === "probeIntervalMs") qCfgProbeIntervalMs = Math.max(250, Math.min(5000, Math.round(Number(value) || 500)))
    else if (key === "contentSpeedIntervalMin") qCfgContentSpeedIntervalMin = Math.max(15, Math.min(1440, Math.round(Number(value) || 60)))
    else if (key === "peakEngine") qCfgPeakEngine = String(value || "Auto")
    else if (key === "planDownMbps") qCfgPlanDownMbps = Math.max(0, Math.round(Number(value) || 0))
    else if (key === "planUpMbps") qCfgPlanUpMbps = Math.max(0, Math.round(Number(value) || 0))
    else if (key === "historyDays") qCfgHistoryDays = Math.max(1, Math.min(90, Math.round(Number(value) || 7)))
    else if (key === "throughputWindowS") qCfgThroughputWindowS = Math.max(1, Math.min(60, Math.round(Number(value) || 3)))
    saveConfig()
  }

  function saveConfig() {
    configSaveProc.payload = JSON.stringify(configObject())
    configSaveProc.stdinEnabled = true
    configSaveProc.command = [root.scriptPath("write-state-file.sh"), configPath]
    configSaveProc.running = true
  }

  function loadConfig() {
    configFile.reload()
  }

  function syncWifiNetworks() {
    rebuildWifiRows()
    wifiStationAvailable = !!wifiDevice
    scanning = false
  }

  function rebuildWifiRows() {
    var visible = []
    var hidden = []
    var networks = wifiNetworkObjects || []

    for (var i = 0; i < networks.length; i++) {
      var network = networks[i]
      if (!network) continue
      checkActionCompletion(network)
      var row = Model.wifiRow(network)
      if (!row) continue
      if (isSsidHidden(row.ssid)) {
        row.hidden = true
        hidden.push(row)
      } else {
        row.hidden = false
        visible.push(row)
      }
    }
    visible = Model.sortWifiRows(visible, passwordSsid !== "" ? wifiNetworks : null)
    hidden = Model.sortWifiRows(hidden, null)
    hiddenCount = hidden.length
    var nets = hiddenNetworksExpanded ? visible.concat(hidden) : visible
    // A new model rebuilds every delegate, which takes focus from a passphrase
    // being typed, so identical rows are left in place.
    if (JSON.stringify(nets) === JSON.stringify(wifiNetworks)) return
    var selected = wifiNetworks[selectedIndex]
    cursorSsid = selected ? selected.ssid : null
    wifiNetworks = nets
  }

  function wifiSectionTitle(index) {
    var net = wifiNetworks[index]
    if (net && net.hidden) return ""
    return Model.wifiSectionTitle(wifiNetworks, index, Commons.I18n.t)
  }

  function wifiIconFor(strength) {
    return Model.wifiIconFor(strength)
  }

  // The provider on the first line, the region on the second.
  function updateDns(raw) {
    var lines = String(raw || "").trim().split("\n")
    dnsProvider = lines[0].trim() || "DHCP"
    region = (lines[1] || "").trim() || "global"
  }

  function updateBand(raw) {
    var status = Model.parseBandStatus(raw)

    // Mid-reconnect there is no connected station, so the command reports
    // nothing. Publishing that would empty the option list and unmount the
    // section on every toggle -- same guard as updateDetails.
    if ((bandBusy || switchingNetwork) && status.available.length === 0) return

    bandCurrent = status.band
    bandSelected = status.selected
    bandAvailable = status.available
  }

  // Pinning a band reassociates, but the panel deliberately stays open: the
  // reconnect is the thing you want to watch, and the details rows above
  // report it as it happens.
  function setBand(band) {
    if (!band || actionProc.running) return

    root.pendingBand = band
    actionProc.command = [root.scriptPath("set-network-band.sh"), band]
    actionProc.running = true
  }

  function summonSpeedTest() {
    speedTestConnection = currentConnectionName()
    if (!speedTestRunning && speedTestHistory.length > 0 && !speedTestDownloadMbps && !speedTestUploadMbps) {
      var last = speedTestHistory[0]
      speedTestDownloadMbps = String(last.downloadMbps || "")
      speedTestUploadMbps = String(last.uploadMbps || "")
    }
    speedTestOverlayOpen = true
    resolveSpeedTestServerIp()
    resolveSpeedTestPublicIp()
    resolveSpeedTestWifiInfo()
  }

  function currentConnectionName() {
    if (info.type === "wifi") return info.ssid || "Wi-Fi"
    if (info.type === "ethernet") return strings.t("network.ethernet")
    return info.iface || ""
  }

  function closeSpeedTest() {
    speedTestOverlayOpen = false
    speedTestPendingRun = false
    speedTestPhaseTimer.stop()
    speedTestPhase = ""
    speedTestRunning = false
    if (speedTestProc.running) {
      speedTestExpectedStop = true
      speedTestProc.running = false
    }
  }

  function updateSpeedTestLine(line) {
    var value = parseFloat(line)
    if (!isFinite(value) || value < 0) return
    var sample = { t: Date.now(), mbps: value }
    if (speedTestPhase === "down") {
      speedTestDownloadMbps = String(value)
      speedTestDownloadSamples = (speedTestDownloadSamples || []).concat([sample])
    } else if (speedTestPhase === "up") {
      speedTestUploadMbps = String(value)
      speedTestUploadSamples = (speedTestUploadSamples || []).concat([sample])
    }
  }

  function runSpeedTest() {
    if (speedTestProc.running) {
      if (speedTestExpectedStop) speedTestPendingRun = true
      return
    }
    speedTestError = ""
    speedTestDownloadMbps = ""
    speedTestUploadMbps = ""
    speedTestDownloadSamples = []
    speedTestUploadSamples = []
    speedTestStartedAt = Date.now()
    speedTestRunning = true
    resolveSpeedTestWifiInfo()
    startSpeedTestPhase("down")
  }

  function startSpeedTestPhase(nextPhase) {
    speedTestExpectedStop = false
    speedTestPhase = nextPhase
    speedTestStderr = ""
    speedTestProc.command = [root.scriptPath("speedtest-run.sh"), nextPhase]
    speedTestProc.running = true
    speedTestPhaseTimer.restart()
  }

  function stopSpeedTestPhase() {
    speedTestPhaseTimer.stop()
    speedTestError = strings.t("speedtest.failed")
    speedTestPhase = ""
    speedTestRunning = false
    if (speedTestProc.running) {
      speedTestExpectedStop = true
      speedTestProc.running = false
      return
    }
    finishSpeedTestPhase()
  }

  function finishSpeedTestPhase() {
    if (speedTestPhase === "down") {
      startSpeedTestPhase("up")
      return
    }

    var down = parseFloat(speedTestDownloadMbps)
    var up = parseFloat(speedTestUploadMbps)
    var hadResult = isFinite(down) && down >= 0 && isFinite(up) && up >= 0 && !speedTestError

    speedTestPhase = ""
    speedTestRunning = false
    speedTestExpectedStop = false

    if (hadResult) recordSpeedTestResult(down, up)
  }

  function speedTestSamplesToMbps(samples) {
    return (samples || []).map(function(s) { return Number(s.mbps || 0) }).filter(function(v) { return isFinite(v) && v >= 0 })
  }

  function speedTestAvg(values) {
    if (!values || values.length === 0) return -1
    var sum = 0
    for (var i = 0; i < values.length; i++) sum += values[i]
    return sum / values.length
  }

  function speedTestPeak(values) {
    if (!values || values.length === 0) return -1
    var max = values[0]
    for (var i = 1; i < values.length; i++) if (values[i] > max) max = values[i]
    return max
  }

  function recordSpeedTestResult(downloadMbps, uploadMbps) {
    var downSamples = speedTestSamplesToMbps(speedTestDownloadSamples).slice(-60)
    var upSamples = speedTestSamplesToMbps(speedTestUploadSamples).slice(-60)
    var durationSec = speedTestStartedAt > 0 ? Math.max(0, Math.round((Date.now() - speedTestStartedAt) / 1000)) : -1
    var record = {
      timestamp: new Date().toISOString(),
      downloadMbps: downloadMbps,
      uploadMbps: uploadMbps,
      downloadSamples: downSamples,
      uploadSamples: upSamples,
      downloadPeakMbps: speedTestPeak(downSamples),
      uploadPeakMbps: speedTestPeak(upSamples),
      downloadAvgMbps: speedTestAvg(downSamples),
      uploadAvgMbps: speedTestAvg(upSamples),
      durationSec: durationSec,
      serverHost: speedTestServerHost || "speed.omarchy.org",
      serverIp: speedTestServerIp || "",
      publicIp: cfgSpeedtestPublicIp ? (speedTestPublicIp || "") : "",
      localIp: info.ip || "",
      provider: cfgSpeedtestProvider ? (speedTestProvider || "") : "",
      asn: cfgSpeedtestAsn ? (speedTestAsn || "") : "",
      asnPrefixes: cfgSpeedtestAsn ? (speedTestAsnPrefixes || "") : "",
      city: cfgSpeedtestProvider ? (speedTestCity || "") : "",
      country: cfgSpeedtestProvider ? (speedTestCountry || "") : "",
      pingMs: hasInternetPing ? internetPingLatency : -1,
      packetLoss: hasInternetPing ? internetPingPacketLoss : -1,
      connection: speedTestConnection || currentConnectionName(),
      interface: info.iface || "",
      networkType: info.type || "",
      wifiSignal: info.signal !== undefined ? info.signal : -1,
      wifiFreq: info.freq || "",
      wifiStandard: speedTestWifiStandard || "",
      wifiBand: speedTestWifiBand || "",
      linkSpeed: speedTestLinkSpeed || info.speed || ""
    }
    var next = [record].concat(speedTestHistory || [])
    if (next.length > speedTestHistoryLimit) next = next.slice(0, speedTestHistoryLimit)
    speedTestHistory = next
    saveSpeedTestHistory()
  }

  function formatSpeedTestMbps(value) {
    var n = parseFloat(value)
    if (!isFinite(n) || n < 0) return "--"
    return Commons.I18n.formatNumber(n, n >= 100 ? 0 : 1) + " Mbps"
  }

  function formatSpeedTestRecord(record) {
    if (!record) return ""
    return formatSpeedTestMbps(record.downloadMbps) + " ↓ / " + formatSpeedTestMbps(record.uploadMbps) + " ↑"
  }

  function speedTestOverlayHistory() {
    return (speedTestHistory || []).map(function(record) {
      var ping = parseFloat(record.pingMs)
      var loss = parseFloat(record.packetLoss)
      var hasPing = isFinite(ping) && ping >= 0
      var hasLoss = isFinite(loss) && loss >= 0
      var downSamples = Array.isArray(record.downloadSamples) ? record.downloadSamples : []
      var upSamples = Array.isArray(record.uploadSamples) ? record.uploadSamples : []
      var downPeak = parseFloat(record.downloadPeakMbps)
      var upPeak = parseFloat(record.uploadPeakMbps)
      var downAvg = parseFloat(record.downloadAvgMbps)
      var upAvg = parseFloat(record.uploadAvgMbps)
      var duration = parseInt(record.durationSec, 10)
      return {
        timestamp: record.timestamp || "",
        time: formatSpeedTestTime(record.timestamp),
        download: formatSpeedTestMbps(record.downloadMbps),
        upload: formatSpeedTestMbps(record.uploadMbps),
        downloadValue: parseFloat(record.downloadMbps) || 0,
        uploadValue: parseFloat(record.uploadMbps) || 0,
        ping: hasPing ? Commons.I18n.formatNumber(ping, 0) + " ms" : "",
        packetLoss: hasLoss ? Commons.I18n.formatNumber(loss, 0) + "%" : "",
        publicIp: record.publicIp || "",
        localIp: record.localIp || "",
        server: record.serverIp || record.serverHost || "",
        connection: record.connection || "",
        interfaceName: record.interface || "",
        networkType: record.networkType || "",
        wifiSignal: record.wifiSignal !== undefined ? record.wifiSignal : -1,
        wifiFreq: record.wifiFreq || "",
        downloadSamples: downSamples,
        uploadSamples: upSamples,
        downloadPeak: isFinite(downPeak) && downPeak >= 0 ? formatSpeedTestMbps(downPeak) : "",
        uploadPeak: isFinite(upPeak) && upPeak >= 0 ? formatSpeedTestMbps(upPeak) : "",
        downloadAvg: isFinite(downAvg) && downAvg >= 0 ? formatSpeedTestMbps(downAvg) : "",
        uploadAvg: isFinite(upAvg) && upAvg >= 0 ? formatSpeedTestMbps(upAvg) : "",
        duration: isFinite(duration) && duration > 0 ? (duration + "s") : "",
        provider: record.provider || "",
        asn: record.asn || "",
        city: record.city || "",
        country: record.country || "",
        wifiStandard: record.wifiStandard || "",
        wifiBand: record.wifiBand || "",
        linkSpeed: record.linkSpeed || "",
        asnPrefixes: record.asnPrefixes || ""
      }
    })
  }

  function formatSpeedTestTime(iso) {
    var d = new Date(iso)
    if (isNaN(d.getTime())) return ""
    return d.toLocaleString(Qt.locale(Commons.I18n.formatLocale), "yyyy-MM-dd HH:mm")
  }

  function loadSpeedTestHistory() {
    speedTestHistoryFile.reload()
  }

  function persistSpeedTestHistory() {
    speedTestSaveProc.payload = JSON.stringify(speedTestHistory || [])
    speedTestSaveProc.stdinEnabled = true
    speedTestSaveProc.command = [root.scriptPath("write-state-file.sh"), speedTestHistoryPath]
    speedTestSaveProc.running = true
  }

  function saveSpeedTestHistory() {
    if (!cfgSpeedtestSaveHistory) return
    persistSpeedTestHistory()
  }

  function clearSpeedTestHistory() {
    speedTestHistory = []
    confirmClearSpeedHistory = false
    persistSpeedTestHistory()
  }

  function removeSpeedTestRecord(timestamp) {
    var ts = String(timestamp || "")
    speedTestHistory = (speedTestHistory || []).filter(function(r) { return String(r.timestamp || "") !== ts })
    // Persist even when automatic history saving is off: the user asked to
    // delete an existing record and it must not reappear after a reload.
    persistSpeedTestHistory()
  }

  function resolveSpeedTestServerIp() {
    speedTestIpProc.running = false
    speedTestIpProc.running = true
  }

  function resolveSpeedTestPublicIp() {
    if (!cfgSpeedtestPublicIp && !cfgSpeedtestProvider && !cfgSpeedtestAsn) return
    // Drop the previous lookup before fetching so a failed request cannot
    // leave stale identifiers to be written into the next record.
    if (cfgSpeedtestPublicIp) speedTestPublicIp = ""
    if (cfgSpeedtestProvider) {
      speedTestProvider = ""
      speedTestCity = ""
      speedTestCountry = ""
    }
    if (cfgSpeedtestAsn) {
      speedTestAsn = ""
      speedTestAsnPrefixes = ""
    }
    // ipinfo's JSON carries ASN/org, so an ASN-only request still needs the
    // full response rather than the plain-IP endpoint.
    var mode = (cfgSpeedtestProvider || cfgSpeedtestAsn) ? "full" : "ip"
    speedTestPublicIpProc.command = [root.scriptPath("speedtest-public-ip.sh"), mode]
    speedTestPublicIpProc.running = false
    speedTestPublicIpProc.running = true
  }

  function resolveSpeedTestWifiInfo() {
    speedTestWifiStandard = ""
    speedTestWifiBand = ""
    speedTestLinkSpeed = ""
    var iface = info.iface || ""
    if (!iface || info.type !== "wifi") return
    speedTestWifiInfoProc.command = [root.scriptPath("speedtest-wifi-info.sh"), iface]
    speedTestWifiInfoProc.running = false
    speedTestWifiInfoProc.running = true
  }

  function resolveSpeedTestAsnPrefixes(asnNumber) {
    var asn = String(asnNumber || "").replace(/^AS/i, "").replace(/[^0-9]/g, "").trim()
    if (!root.cfgSpeedtestAsn || !asn) {
      speedTestAsnPrefixes = ""
      return
    }
    speedTestAsnPrefixesProc.command = [root.scriptPath("speedtest-asn-prefixes.sh"), asn]
    speedTestAsnPrefixesProc.running = false
    speedTestAsnPrefixesProc.running = true
  }

  function setDns(provider) {
    if (!root.bar || !provider) return

    if (provider === "Custom") {
      if (actionProc.running) return
      openCustomDnsEditor()
      return
    }

    if (actionProc.running) return

    // The panel stays open, so the choice can be seen taking hold and another
    // tried without reopening it.
    customDnsEditing = false
    customDnsError = ""
    root.pendingDnsProvider = provider
    actionProc.command = [root.scriptPath("set-dns.sh"), provider]
    actionProc.running = true
  }

  function requiresCredentials(security) {
    return Model.requiresCredentials(security, WifiSecurityType.Open, WifiSecurityType.Owe)
  }

  function openPasswordPrompt(ssid) {
    if (passwordSsid !== ssid) {
      passwordText = ""
      identityText = ""
    }
    passwordSsid = ssid
  }

  function networkForSsid(ssid) {
    var networks = wifiNetworkObjects || []
    for (var i = 0; i < networks.length; i++) {
      if (networks[i] && networks[i].name === ssid) return networks[i]
    }
    return null
  }

  function wifiIndexForSsid(ssid) {
    for (var i = 0; i < wifiNetworks.length; i++) {
      if (wifiNetworks[i] && wifiNetworks[i].ssid === ssid) return i
    }
    return -1
  }

  function runNetworkAction(kind, network, callback) {
    if (actionKind !== "" || wifiAction.running || !network) return
    var ssid = network.name || ""
    actionSsid = ssid
    switchingNetwork = kind === "connect" && root.kind !== "disconnected"
    switchHeldQr = switchingNetwork && canShareWifi
    switchHeldSpeed = switchingNetwork && canRunSpeedTest
    actionKind = kind
    failureSsid = ""
    failureReason = ""
    // Already in the asked-for state: no-op without spawning the CLI.
    checkActionCompletion(network)
    if (actionKind === "") return
    callback(network)
    // Safety net: if neither NM nor the CLI settles the action, clear the busy
    // state so the row doesn't get stuck on "Connecting…" / "Disconnecting…" forever.
    actionTimeout.restart()
  }

  function clearNetworkAction() {
    actionTimeout.stop()
    actionCancelFallback.stop()
    wifiActionFailDelay.stop()
    wifiAction.timedOut = false
    if (actionKind === "connect" && passwordSsid === actionSsid) passwordSsid = ""
    failureSsid = ""
    failureReason = ""
    actionSsid = ""
    actionKind = ""
    refresh()
  }

  function failNetworkAction(network, reason) {
    if (!network || actionKind === "" || actionSsid !== (network.name || "")) return
    actionTimeout.stop()
    actionCancelFallback.stop()
    wifiActionFailDelay.stop()
    wifiAction.timedOut = false
    failureSsid = actionSsid
    failureKind = actionKind
    failureReason = networkFailureReason(reason, requiresCredentials(network.security))
    actionSsid = ""
    actionKind = ""
    refresh()
  }

  function networkFailureReason(reason, needsCredentials) {
    return Model.networkFailureReason(reason, needsCredentials, connectionFailReasons, Commons.I18n.t)
  }

  function shouldRepromptPassphrase(reason, needsCredentials) {
    return Model.shouldRepromptPassphrase(reason, needsCredentials, connectionFailReasons)
  }

  function checkActionCompletion(network) {
    if (!network) return
    var settled = network.connected && !network.stateChanging
    // A prompt only opens for a network that is not connected, so once it is
    // there is nothing left to ask, whether or not its error is still showing.
    if (settled && passwordSsid !== "" && passwordSsid === (network.name || "")) passwordSsid = ""
    // NetworkManager can connect a network on its own after a panel connect to
    // it failed; only a failed connect, since a timed-out disconnect stays connected.
    if (settled && failureKind === "connect" && failureReason !== "" && failureSsid === (network.name || "")) {
      failureSsid = ""
      failureReason = ""
    }
    if (actionKind === "" || actionSsid !== (network.name || "")) return
    if (actionKind === "connect" && network.connected) clearNetworkAction()
    else if (actionKind === "disconnect" && !network.connected && !network.stateChanging) clearNetworkAction()
    else if (actionKind === "forget" && !network.known && !network.stateChanging) clearNetworkAction()
  }

  function runWifiCli(ssid, command, secret) {
    wifiAction.targetSsid = ssid
    wifiAction.sendSecret = secret !== undefined
    wifiAction.secret = secret !== undefined ? secret : ""
    wifiAction.timedOut = false
    wifiAction.command = command
    wifiAction.running = true
  }

  function wifiConnectCommand(ssid, extraArgs) {
    var cmd = [root.scriptPath("wifi.sh"), "connect"]
    if (extraArgs) {
      for (var i = 0; i < extraArgs.length; i++) cmd.push(extraArgs[i])
    }
    if (wifiDevice && wifiDevice.name) {
      cmd.push("--interface")
      cmd.push(wifiDevice.name)
    }
    cmd.push("--")
    cmd.push(ssid)
    return cmd
  }

  function connectDirectly(ssid) {
    runNetworkAction("connect", networkForSsid(ssid), function(network) {
      runWifiCli(network.name || ssid, wifiConnectCommand(network.name || ssid))
    })
  }

  function connectWithPassphrase(ssid, passphrase) {
    runNetworkAction("connect", networkForSsid(ssid), function(network) {
      runWifiCli(network.name || ssid, wifiConnectCommand(network.name || ssid, ["--password-stdin"]), passphrase)
    })
  }

  function connectEnterprise(ssid, identity, passphrase) {
    runNetworkAction("connect", networkForSsid(ssid), function(network) {
      runWifiCli(
        network.name || ssid,
        wifiConnectCommand(network.name || ssid, ["--identity", identity, "--password-stdin"]),
        passphrase
      )
    })
  }

  // Runs Wi-Fi connect/disconnect/forget actions through `omarchy-network-wifi`.
  // Passphrases travel over stdin, never argv.
  Process {
    id: wifiAction
    property string targetSsid: ""
    property string secret: ""
    property bool sendSecret: false
    property bool timedOut: false
    stdinEnabled: true
    stderr: StdioCollector { id: wifiActionStderr; waitForEnd: true }
    onStarted: {
      if (sendSecret) write(secret + "\n")
      secret = ""
      sendSecret = false
    }
    onExited: function(exitCode) {
      var ssid = targetSsid
      var wasTimedOut = timedOut
      var errText = String(wifiActionStderr.text || "").trim()
      targetSsid = ""
      secret = ""
      sendSecret = false
      timedOut = false
      if (wasTimedOut) {
        actionCancelFallback.stop()
        root.finishActionTimeout()
        return
      }
      if (exitCode !== 0 && root.actionKind !== "" && root.actionSsid === ssid) {
        // Give NetworkManager's own connectionFailed signal a short head start
        // so specific reasons (Wrong password, reprompt) win over a generic fallback.
        wifiActionFailDelay.failedSsid = ssid
        wifiActionFailDelay.failedReason = errText.indexOf("Secrets were required") >= 0
          ? root.connectionFailReasons.NoSecrets
          : -1
        wifiActionFailDelay.restart()
      }
    }
  }

  Timer {
    id: wifiActionFailDelay
    property string failedSsid: ""
    property int failedReason: -1
    interval: 750
    repeat: false
    onTriggered: {
      if (root.actionKind === "" || root.actionSsid !== failedSsid) return
      var net = root.networkForSsid(failedSsid)
      var reason = failedReason
      if (net) {
        var ours = root.actionKind === "connect"
        root.failNetworkAction(net, reason)
        if (ours && root.shouldRepromptPassphrase(reason, root.requiresCredentials(net.security)))
          root.openPasswordPrompt(failedSsid)
      } else {
        actionTimeout.stop()
        root.failureSsid = failedSsid
        root.failureKind = root.actionKind
        root.failureReason = root.networkFailureReason(reason, false)
        root.actionSsid = ""
        root.actionKind = ""
        root.refresh()
      }
    }
  }

  function disconnect(network) {
    runNetworkAction("disconnect", network || connectedWifiNetwork, function(net) {
      var cmd = wifiDevice && wifiDevice.name
        ? [root.scriptPath("wifi.sh"), "disconnect", "--", wifiDevice.name]
        : [root.scriptPath("wifi.sh"), "disconnect"]
      runWifiCli(net.name || "", cmd)
    })
  }

  // Disconnect from a row's SSID. Rows are primitive snapshots that can outlive
  // their WifiNetwork, and disconnect()'s null fallback targets whatever is
  // connected now, so a stale row must do nothing rather than hit an unrelated
  // network. Callers that mean "drop the current connection" call disconnect().
  function disconnectRow(ssid) {
    var network = networkForSsid(ssid)
    if (network) disconnect(network)
  }

  function forget(net) {
    runNetworkAction("forget", net ? networkForSsid(net.ssid) : null, function(network) {
      runWifiCli(network.name || "", [root.scriptPath("wifi.sh"), "forget", "--ssid", "--", network.name])
    })
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Component.onCompleted: {
    secureStateProc.running = true
    refresh()
    loadSpeedTestHistory()
    loadHiddenSsids()
    loadConfig()
  }

  // Pulls everything we want about the active route's interface in one shot.
  Process {
    id: detailsProc
    command: [root.scriptPath("details.sh"), root.cfgShowPing ? "ping" : ""]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.updateDetails(text)
    }
  }

  Process {
    id: selectedInterfaceProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.updateSelectedInterfaceDetails(text)
    }
  }

  Process {
    id: extraInterfacesProc
    command: [root.scriptPath("interfaces.sh")]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.updateExtraInterfaces(text)
    }
  }

  Process {
    id: configInterfacesProc
    command: [root.scriptPath("config-interfaces.sh")]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var lines = String(text || "").trim().split(/\r?\n/)
        var list = []
        for (var i = 0; i < lines.length; i++) {
          var parts = lines[i].split(":")
          if (parts.length < 2) continue
          var name = (parts[0] || "").trim()
          var type = (parts[1] || "").trim()
          var state = (parts.slice(2).join(":") || "").trim()
          if (!name) continue
          list.push({ name: name, type: type, state: state })
        }
        root.configInterfaces = list
        var found = false
        for (var k = 0; k < list.length; k++) { if (list[k].name === root.configIface) { found = true; break } }
        if ((!root.configIface || !found) && list.length > 0) {
          var prefer = root.effectiveInterface || ""
          var prefFound = false
          for (var m = 0; m < list.length; m++) { if (list[m].name === prefer) { prefFound = true; break } }
          root.configIface = prefFound ? prefer : list[0].name
        }
      }
    }
  }

  Process {
    id: depsProc
    command: [root.scriptPath("check-deps.sh")]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var lines = String(text || "").trim().split(/\r?\n/)
        var st = {}
        for (var i = 0; i < lines.length; i++) {
          var p = lines[i].split("\t")
          if (p.length >= 2) st[p[0].trim()] = p[1].trim() === "1"
        }
        root.depStatus = st
      }
    }
  }

  Process {
    id: connectionNameProc
    property string iface: ""
    property string mode: ""
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.pendingApplyConnection = String(text || "").trim()
        root.pendingApplyIface = connectionNameProc.iface
        root.pendingApplyMode = connectionNameProc.mode
        root.confirmApplyOpen = true
      }
    }
  }

  // Reads the in-use access point's strength without triggering a scan, for
  // the connected network that has none of its own (see signalStrength).
  Process {
    id: activeApSignalProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.finishActiveApSignal(text)
    }
  }

  Timer {
    id: activeApSignalPoll
    interval: 5000
    repeat: true
    triggeredOnStart: true
    running: root.needsActiveApSignal
    onTriggered: root.pollActiveApSignal()
  }

  Timer {
    id: scanRestart
    interval: 100
    repeat: false
    onTriggered: {
      if (root.opened && root.wifiDevice) {
        root.setScannerEnabled(true)
        scanDone.start()
      }
    }
  }

  Timer {
    id: scanDone
    interval: 1500
    repeat: false
    onTriggered: root.syncWifiNetworks()
  }

  Timer {
    id: dnsRefreshTimer
    interval: 1500
    repeat: false
    onTriggered: {
      if (root.cfgShowDns) root.refreshDnsServers()
      if (!dnsProc.running) {
        dnsProc.command = [root.scriptPath("dns-status.sh")]
        dnsProc.running = true
      }
    }
  }

  Process {
    id: dnsProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.updateDns(text)
    }
  }

  Process {
    id: dnsServersProc
    property string ifaceArg: ""
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var lines = String(text || "").trim().split(/\r?\n/)
        var out = []
        for (var i = 0; i < lines.length; i++) {
          var ip = String(lines[i] || "").trim()
          if (root.isValidIpv4(ip) && out.indexOf(ip) === -1) out.push(ip)
          if (out.length >= 4) break
        }
        // Only apply if still relevant; pending refresh handles iface changes.
        root.dnsServerList = out.slice(0, 2)
        if (root.pendingDnsServersIface !== "") {
          root.pendingDnsServersIface = ""
          root.refreshDnsServers()
        }
      }
    }
  }

  Process {
    id: egressIpProc
    command: [root.scriptPath("egress-ip.sh")]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var ip = String(text || "").trim().split(/\s+/)[0] || ""
        if (root.isValidIpv4(ip)) {
          root.egressIp = ip
          root.egressIpFetchedAt = Date.now()
        }
      }
    }
  }

  Process {
    id: bandProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.updateBand(text)
    }
  }

  // Slower than detailsPoll on purpose: this shells out to nmcli several times,
  // and band availability only moves when a scan turns up a new BSSID.
  Timer {
    id: bandPoll
    interval: 4000
    repeat: true
    running: root.opened
    onTriggered: {
      if (bandProc.running) return
      bandProc.command = [root.scriptPath("network-band.sh")]
      bandProc.running = true
    }
  }

  // Action runner for DNS provider and Wi-Fi band changes.
  Process {
    id: actionProc
    stdout: StdioCollector { id: actionStdout; waitForEnd: true }
    stderr: StdioCollector { id: actionStderr; waitForEnd: true }
    onExited: function(exitCode) {
      if (root.pendingDnsProvider !== "") {
        if (exitCode === 0) {
          root.dnsProvider = root.pendingDnsProvider
          if (root.pendingDnsProvider === "Custom") {
            root.customDnsEditing = false
            root.customDnsText = ""
            root.customDnsError = ""
          }
          if (root.cfgShowDns) root.refreshDnsServers()
          dnsRefreshTimer.restart()
        } else if (root.pendingDnsProvider === "Custom") {
          root.customDnsError = strings.t("network.dnsCustomApplyFailed")
        }
        root.pendingDnsProvider = ""
      }
      if (root.pendingBand !== "") {
        // A refused or reverted pin leaves bandSelected alone, so the pills
        // keep showing what is actually in force rather than what was asked.
        if (exitCode === 0) root.bandSelected = root.pendingBand
        root.pendingBand = ""
        // The panel stayed open through the reconnect, so pull fresh state now
        // instead of leaving stale readings until the next poll tick.
        root.refresh()
      }
    }
  }

  Process {
    id: manualIpProc
    stdout: StdioCollector { waitForEnd: true }
    stderr: StdioCollector { waitForEnd: true }
    onExited: function(exitCode) {
      if (exitCode === 0) {
        root.manualIpError = ""
        root.refresh()
      } else {
        var errText = String(manualIpProc.stderr.text || "").trim()
        if (errText.indexOf("profile-apply-failed-restore-failed") !== -1) {
          root.manualIpError = strings.t("network.manualIpRestoreFailed")
        } else if (errText.indexOf("profile-apply-failed-restored-not-activated") !== -1) {
          root.manualIpError = strings.t("network.manualIpRestoredNotActivated")
        } else {
          root.manualIpError = strings.t("network.manualIpApplyFailed")
        }
      }
    }
  }

  // Poll details while the panel is open so the IP/route header catches up
  // as soon as NetworkManager finishes activating a connection.
  Timer {
    id: detailsPoll
    interval: 3000
    repeat: true
    running: root.opened
    onTriggered: if (!detailsProc.running) detailsProc.running = true
  }

  Timer {
    id: connectionPhraseTimer
    interval: 2800
    running: root.opened && !root.restricted && (root.info.type === "ethernet" || (root.info.type === "wifi" && root.canDisconnect))
    repeat: true
    onTriggered: connectionPhraseSwap.restart()
  }

  SequentialAnimation {
    id: connectionPhraseSwap
    PropertyAnimation {
      target: panel.loadedContent ? panel.loadedContent.heroMeta : null; property: "opacity"
      to: 0.0; duration: Style.duration(150); easing.type: Easing.OutCubic
    }
    ScriptAction {
      script: root.connectionPhraseIndex = (root.connectionPhraseIndex + 1) % root.connectionPhrases.length
    }
    PropertyAnimation {
      target: panel.loadedContent ? panel.loadedContent.heroMeta : null; property: "opacity"
      to: 1.0; duration: Style.duration(200); easing.type: Easing.OutCubic
    }
  }

  Connections {
    target: root
    function onInfoChanged() {
      if (!(root.info.type === "ethernet" || (root.info.type === "wifi" && root.canDisconnect))) {
        connectionPhraseSwap.stop()
        if (panel.loadedContent) panel.loadedContent.heroMeta.opacity = 1.0
      }
    }
  }

  function finishActionTimeout() {
    if (!root.actionKind) return
    var reason
    if (root.actionKind === "connect") reason = strings.t("network.timedOutConnecting")
    else if (root.actionKind === "disconnect") reason = strings.t("network.timedOutDisconnecting")
    else reason = strings.t("network.timedOutForgetting")
    root.failureSsid = root.actionSsid
    root.failureKind = root.actionKind
    root.failureReason = reason
    root.actionSsid = ""
    root.actionKind = ""
    root.refresh()
  }

  Timer {
    id: actionTimeout
    // Must outlast both NetworkManager's 25s supplicant timeout and
    // omarchy-network-wifi's 28s nmcli wait + cleanup so the CLI settles and
    // rolls back on its own; if this fires while wifiAction is still running,
    // signal SIGTERM and wait for cleanup to exit before releasing the action.
    interval: 35000
    repeat: false
    onTriggered: {
      if (!root.actionKind) return
      wifiActionFailDelay.stop()
      if (wifiAction.running) {
        wifiAction.timedOut = true
        wifiAction.signal(15)
        actionCancelFallback.restart()
        return
      }
      root.finishActionTimeout()
    }
  }

  Timer {
    id: actionCancelFallback
    interval: 8000
    repeat: false
    onTriggered: {
      wifiAction.timedOut = false
      wifiAction.running = false
      root.finishActionTimeout()
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.icon
    active: root.restricted
    tooltipText: root.hasCaptivePortal ? strings.t("network.signInToNetwork")
      : (root.restricted ? strings.t("network.limitedAccess") : "")

    onPressed: function(b) {
      if (root.opened) root.close()
      // open() is enough: onOpenedChanged runs refresh(true), which defers the
      // PHY scan past the first frame. The bare refresh() that used to follow
      // took the no-scan branch and set scannerEnabled synchronously, undoing
      // that deferral and stalling the open on NetworkManager's AP flood.
      else root.open()
    }
  }

  // Keyboard-driven popup anchored to the bar widget icon. The shared
  // KeyboardPanel handles the layer-shell PanelWindow scaffolding
  // (focus priming on open, screen binding, anchored-to-icon positioning,
  // outside-click via an overlay MouseArea + Region mask that lets the bar
  // remain clickable, fade animation, popout coordination). What stays
  // here is the wifi-specific UI inside.
  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    onVisibleChanged: if (!visible && !root.opened) root.releaseScanner()
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(
      root.tracerouteOpen && tracerouteLoader.item && tracerouteLoader.item.devWidth > 0
        ? tracerouteLoader.item.devWidth
        : Style.space(root.subViewOpen ? 640 : 480))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    // Catches all unhandled keys for keyboard navigation. AfterItem priority
    // lets the passphrase TextField (a child via focus chain) get its keys
    // first; only events the focused subtree ignores bubble back here.
    content: PanelKeyCatcher {
      id: keyCatcher
      property alias heroMeta: heroMeta
      implicitHeight: column.implicitHeight
      anchors.fill: parent
      // Freeze the cursor model while an inline text input is active;
      // the TextField inside owns input until Esc/Enter/Cancel.
      blocked: root.passwordSsid !== "" || (root.tracerouteOpen && !!tracerouteLoader.item && tracerouteLoader.item.inputActive)

      onMoveRequested: function(dx, dy) {
        if (root.tracerouteOpen) {
          if (tracerouteLoader.item) tracerouteLoader.item.handleMove(dx, dy)
          return
        }
        if (root.qualityOpen) return
        if (!root.cursorActive) {
          root.cursorActive = true
          if (dy >= 0) return
        }
        if (dy !== 0) {
          // Hidden sections drop out of the keyboard chain entirely.
          if (root.focusSection === "header") {
            if (dy > 0) {
              if (root.hasCaptivePortal) {
                root.focusSection = "portal"
              } else if (root.canSelectBand) {
                root.focusSection = "band"
                root.bandAutoFocused = true
              } else {
                root.focusSection = "dns"
              }
            }
          } else if (root.focusSection === "portal") {
            if (dy < 0 && root.headerActionCount > 0) {
              root.focusSection = "header"
              root.headerIndex = 0
            } else if (dy > 0) {
              root.focusSection = root.canSelectBand ? "band" : "dns"
              root.bandAutoFocused = true
            }
          } else if (root.focusSection === "band") {
            // Automatic on the header line, then the pills -- which collapse
            // away under Automatic, leaving a single row to walk.
            if (dy < 0) {
              if (!root.bandAutoFocused) {
                root.bandAutoFocused = true
              } else if (root.hasCaptivePortal) {
                root.focusSection = "portal"
              } else if (root.headerActionCount > 0) {
                root.focusSection = "header"
                root.headerIndex = 0
              }
            } else if (root.bandAutoFocused && root.bandPillsVisible) {
              root.bandAutoFocused = false
            } else {
              root.focusSection = "dns"
            }
          } else if (root.focusSection === "dns") {
            // k from DNS moves up into the band section when it's on screen,
            // then the disconnect button; otherwise stays put. j drops into the
            // wifi list if there's anywhere to land.
            if (dy < 0) {
              if (root.canSelectBand) {
                root.focusSection = "band"
                root.bandAutoFocused = !root.bandPillsVisible
              } else if (root.hasCaptivePortal) {
                root.focusSection = "portal"
              } else if (root.headerActionCount > 0) {
                root.focusSection = "header"
                root.headerIndex = 0
              }
            } else if (root.wifiNetworks.length > 0) {
              root.focusSection = "wifi"
              if (root.selectedIndex < 0) root.selectedIndex = 0
            }
          } else {  // wifi
            // k from the top row escapes back up to the DNS row rather than
            // wrapping around to the bottom of the list.
            if (dy < 0 && root.selectedIndex <= 0) {
              root.focusSection = "dns"
              root.wifiActionFocused = false
            }
            else root.selectByDelta(dy)
          }
        }
        if (dx !== 0) {
          if (root.focusSection === "header") root.selectHeaderByDelta(dx)
          else if (root.focusSection === "band") { if (!root.bandAutoFocused) root.selectBandByDelta(dx) }
          else if (root.focusSection === "dns") root.selectDnsByDelta(dx)
          else if (root.focusSection === "wifi") root.selectWifiActionByDelta(dx)
        }
      }
      onActivateRequested: {
        if (root.tracerouteOpen) {
          if (tracerouteLoader.item) tracerouteLoader.item.handleActivate()
          return
        }
        if (root.qualityOpen) return
        if (root.cursorActive) {
          if (root.focusSection === "header") root.activateHeader()
          else if (root.focusSection === "portal") root.openCaptivePortal()
          else if (root.focusSection === "band") root.activateBand()
          else if (root.focusSection === "dns") root.activateDns()
          else root.activateSelected()
        }
      }
      onCloseRequested: {
        if (root.tracerouteOpen) {
          if (tracerouteLoader.item) tracerouteLoader.item.goBack()
          else root.tracerouteOpen = false
          return
        }
        if (root.qualityOpen) {
          root.qualityOpen = false
          return
        }
        root.close()
      }
      onTabRequested: function(direction) {
        if (root.tracerouteOpen) {
          if (tracerouteLoader.item) tracerouteLoader.item.moveFocus(direction)
          return
        }
        if (root.qualityOpen) return
        root.switchPanel(direction)
      }
      onTextKey: function(t) {
        if (root.tracerouteOpen) {
          if (tracerouteLoader.item) tracerouteLoader.item.handleTextKey(t)
          return
        }
        if (root.qualityOpen) return
        if (t === "r" || t === "R") root.refresh()
        else if (t === "w" || t === "W") root.toggleNetwork()
      }

    Column {
      id: column
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      spacing: Style.space(12)

      // ---------- Hero: network icon · SSID + state · actions ----------
      Item {
        visible: !root.subViewOpen
        width: parent.width
        implicitHeight: Math.max(heroIcon.implicitHeight, heroLabels.implicitHeight, heroActions.implicitHeight)

        // Status only — the switch owns toggling, mouse and keyboard alike.
        Text {
          id: heroIcon
          textFormat: Text.PlainText
          text: root.icon
          color: root.restricted ? root.bar.urgent : root.bar.foreground
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.display
          opacity: root.networkManagerAvailable ? 1.0 : 0.5
          anchors.left: parent.left
          anchors.verticalCenter: parent.verticalCenter
        }

        // Sharing belongs to the connected-network hero rather than the scan
        // result row. The radio switch remains beside it as the other hero action.
        RowLayout {
          id: heroActions
          spacing: Style.space(8)
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter

          PanelActionButton {
            id: qrAction
            visible: root.canShareWifi || (root.switchingNetwork && root.switchHeldQr)
            enabled: root.canShareWifi
            iconText: "󰐲"
            tooltipText: strings.t("network.showQrCode")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.subtitle * 1.5
            hasCursor: root.qrHeaderHasCursor
            Layout.alignment: Qt.AlignVCenter
            onHovered: function(on) { if (on) root.setHeaderCursor(root.qrHeaderIndex) }
            onClicked: root.summonWifiQr()
          }

          PanelActionButton {
            id: speedAction
            visible: root.canRunSpeedTest || (root.switchingNetwork && root.switchHeldSpeed)
            enabled: root.canRunSpeedTest
            iconText: "󰓅"
            tooltipText: strings.t("network.runSpeedTest")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.subtitle * 1.5
            hasCursor: root.speedHeaderHasCursor
            Layout.alignment: Qt.AlignVCenter
            onHovered: function(on) { if (on) root.setHeaderCursor(root.speedHeaderIndex) }
            onClicked: root.summonSpeedTest()
          }

          PanelActionButton {
            id: qualityAction
            iconText: "󰋼"
            tooltipText: strings.t("network.qualityTooltip")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.subtitle * 1.5
            Layout.alignment: Qt.AlignVCenter
            onClicked: {
              root.qualityOpen = !root.qualityOpen
              if (root.qualityOpen) {
                root.configOpen = false
                root.tracerouteOpen = false
              }
            }
          }

          PanelActionButton {
            id: tracerouteAction
            iconText: "󰇘"
            tooltipText: strings.t("network.tracerouteTooltip")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.subtitle * 1.5
            Layout.alignment: Qt.AlignVCenter
            onClicked: {
              root.tracerouteOpen = !root.tracerouteOpen
              if (root.tracerouteOpen) {
                root.configOpen = false
                root.qualityOpen = false
              }
            }
          }

          PanelActionButton {
            id: configAction
            iconText: "󰒓"
            tooltipText: strings.t("network.settings")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.subtitle * 1.5
            Layout.alignment: Qt.AlignVCenter
            onClicked: {
              root.configOpen = !root.configOpen
              if (root.configOpen) {
                root.qualityOpen = false
                root.tracerouteOpen = false
              }
            }
          }

          ToggleSwitch {
            id: powerSwitch
            visible: root.canToggleWifi
            checked: Networking.wifiEnabled
            hasCursor: root.toggleHeaderHasCursor
            foreground: root.bar.foreground
            Layout.alignment: Qt.AlignVCenter
            onHovered: function(on) { if (on) root.setHeaderCursor(root.toggleHeaderIndex) }
            onToggled: root.toggleNetwork()

            PanelToolTip {
              visible: powerSwitch.containsMouse
              text: root.toggleHint
              fontFamily: root.bar.fontFamily
            }
          }
        }

        Column {
          id: heroLabels
          anchors.left: heroIcon.right
          anchors.leftMargin: Style.heroTitleInset(heroIcon.width)
          anchors.right: parent.right
          anchors.rightMargin: heroActions.width > 0 ? heroActions.width + Style.space(12) : 0
          anchors.verticalCenter: parent.verticalCenter
          spacing: Style.space(2)

          // Link detail rides inline after the name — "Ethernet (2.5gbit)" —
          // rather than in a pill, which crowded the on/off switch.
          Text {
            id: heroSsid
            textFormat: Text.PlainText
            width: parent.width

            readonly property string title: {
              if (root.switchingNetwork) return root.actionSsid || strings.t("network.hidden")
              // The HTTP restriction does not undo association. Show the live
              // SSID even before route/details polling has returned anything.
              if (root.kind === "wifi" && root.connectedWifiNetwork) return root.connectedWifiNetwork.name || "Wi-Fi"
              if (root.info.type === "wifi") return root.info.ssid || "Wi-Fi"
              if (root.info.type === "ethernet") return strings.t("network.ethernet")
              return root.info.iface || (root.kind === "disconnected" ? strings.t("network.disconnected") : strings.t("network.noConnection"))
            }
            readonly property string detail: root.switchingNetwork ? "" : root.headerDetail()

            text: heroSsid.detail !== "" ? heroSsid.title + " (" + heroSsid.detail + ")" : heroSsid.title
            color: root.bar.foreground
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.title
            font.bold: true
            elide: Text.ElideRight
          }

          Text {
            id: heroMeta
            textFormat: Text.PlainText
            width: parent.width
            text: {
              // The sign-in button right below already says what a portal needs.
              if (root.switchingNetwork) return strings.t("network.connecting").toUpperCase()
              if (root.hasCaptivePortal) return ""
              if (root.restricted) return strings.t("network.limitedAccessHeader")
              if (root.info.type === "wifi") {
                if (root.canDisconnect) return root.connectionPhrase.toUpperCase()
                if (root.kind === "disconnected") return strings.t("network.notConnected")
                return ""
              }
              if (root.info.type === "ethernet") return root.connectionPhrase.toUpperCase()
              if (root.kind === "disconnected") return strings.t("network.notConnected")
              return ""
            }
            visible: text !== ""
            color: root.restricted ? root.bar.urgent : Qt.darker(root.bar.foreground, 1.4)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
            font.letterSpacing: 1.2
            elide: Text.ElideRight
          }
        }

      }

      Loader {
        id: qualityLoader
        width: parent.width
        height: item ? item.implicitHeight : 0
        active: root.qualityOpen
        visible: active
        source: active ? Qt.resolvedUrl("vendor/nexthop/NexthopView.qml") : ""
        onLoaded: {
          item.width = Qt.binding(function() { return qualityLoader.width })
          item.bar = root.bar
          item.strings = strings
          item.pluginDir = root.pluginDir
          item.qualityConfig = Qt.binding(function() { return root.qualityConfig })
          item.qualitySettingRequested.connect(root.setQualitySetting)
          item.closeRequested.connect(function() { root.qualityOpen = false })
        }
      }

      Loader {
        id: tracerouteLoader
        width: parent.width
        height: item ? item.implicitHeight : 0
        active: root.tracerouteOpen
        visible: active
        source: active ? Qt.resolvedUrl("vendor/traceroute/TracerouteView.qml") : ""
        onLoaded: {
          item.width = Qt.binding(function() { return tracerouteLoader.width })
          item.bar = root.bar
          item.strings = strings
          item.hostPanel = panel
          item.pathService = Qt.binding(function() {
            var svc = root.bar && root.bar.shell ? root.bar.shell.serviceFor("fbnmtz.network-plus") : null
            return svc ? svc.tracerouteService : null
          })
          item.closeRequested.connect(function() { root.tracerouteOpen = false })
          item.restoreFocusRequested.connect(function() { keyCatcher.forceActiveFocus() })
        }
      }

      Item {
        id: ifaceSelector
        width: parent.width
        visible: !root.subViewOpen && root.availableInterfaces.length > 1 && !root.configOpen
        implicitHeight: useDropdown ? ifaceDropdown.implicitHeight : ifaceButtonsRow.implicitHeight

        readonly property bool useDropdown: ifaceButtonsRow.implicitWidth > width && width > 0

        function iconFor(name, type) {
          var n = String(name || "").toLowerCase()
          if (n.indexOf("tailscale") !== -1 || n.indexOf("ts") === 0) return "󰖂"
          if (n.indexOf("tun") !== -1 || n.indexOf("wg") !== -1 || n.indexOf("vpn") !== -1) return "󰦝"
          if (type === DeviceType.Wifi) return "󰤨"
          if (type === DeviceType.Ethernet) return "󰈀"
          return "󰛳"
        }

        Row {
          id: ifaceButtonsRow
          anchors.horizontalCenter: parent.horizontalCenter
          spacing: Style.space(6)
          opacity: ifaceSelector.useDropdown ? 0 : 1
          enabled: !ifaceSelector.useDropdown

          Repeater {
            model: root.availableInterfaces
            delegate: Button {
              required property var modelData
              readonly property bool selected: root.effectiveInterface === modelData.name
              text: modelData.name
              iconText: ifaceSelector.iconFor(modelData.name, modelData.type)
              bordered: true
              active: selected
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.caption
              horizontalPadding: Style.space(10)
              verticalPadding: Style.space(4)
              onClicked: root.selectedInterface = modelData.name
            }
          }
        }

        Column {
          id: ifaceDropdown
          anchors.left: parent.left
          anchors.right: parent.right
          visible: ifaceSelector.useDropdown
          spacing: Style.space(4)

          property bool expanded: false

          Button {
            width: parent.width
            readonly property var currentIface: {
              var list = root.availableInterfaces || []
              for (var i = 0; i < list.length; i++) {
                if (list[i].name === root.effectiveInterface) return list[i]
              }
              return list.length > 0 ? list[0] : ({ name: root.effectiveInterface || "", type: DeviceType.Unknown })
            }
            text: (currentIface.name || "") + (ifaceDropdown.expanded ? "  ▴" : "  ▾")
            iconText: ifaceSelector.iconFor(currentIface.name, currentIface.type)
            bordered: true
            active: true
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.caption
            horizontalPadding: Style.space(10)
            verticalPadding: Style.space(6)
            onClicked: ifaceDropdown.expanded = !ifaceDropdown.expanded
          }

          Column {
            width: parent.width
            visible: ifaceDropdown.expanded
            spacing: Style.space(2)

            Repeater {
              model: root.availableInterfaces
              delegate: Button {
                required property var modelData
                readonly property bool selected: root.effectiveInterface === modelData.name
                width: ifaceDropdown.width
                text: modelData.name
                iconText: ifaceSelector.iconFor(modelData.name, modelData.type)
                bordered: true
                active: selected
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.caption
                horizontalPadding: Style.space(10)
                verticalPadding: Style.space(4)
                onClicked: {
                  root.selectedInterface = modelData.name
                  ifaceDropdown.expanded = false
                }
              }
            }
          }
        }
      }

      PanelSeparator {
        visible: root.configOpen && !root.subViewOpen
        foreground: root.bar.foreground
      }

      Column {
        visible: root.configOpen && !root.subViewOpen
        width: parent.width
        spacing: Style.space(8)

        PanelSectionHeader {
          text: strings.t("network.settings")
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
        }

        Text {
          visible: root.depMissing("nmcli") || root.depMissing("ip") || root.depMissing("jq")
          textFormat: Text.PlainText
          text: strings.t("network.baseDepsMissing").arg([root.depMissing("nmcli") ? "nmcli" : "", root.depMissing("ip") ? "ip" : "", root.depMissing("jq") ? "jq" : ""].filter(function(x){return !!x}).join(", "))
          color: root.bar.urgent
          opacity: 0.9
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.caption
          wrapMode: Text.Wrap
          width: parent.width
        }

        RowLayout {
          width: parent.width
          spacing: Style.space(6)

          Button {
            text: strings.t("network.visibleInfo")
            bordered: true
            active: root.configTab === "visibility"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.caption
            horizontalPadding: Style.space(10)
            verticalPadding: Style.space(4)
            onClicked: root.configTab = "visibility"
          }
          Button {
            text: strings.t("network.networkConfig")
            bordered: true
            active: root.configTab === "network"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.caption
            horizontalPadding: Style.space(10)
            verticalPadding: Style.space(4)
            onClicked: root.configTab = "network"
          }
          Button {
            text: strings.t("network.speedTestPrivacy")
            bordered: true
            active: root.configTab === "speedtest"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.caption
            horizontalPadding: Style.space(10)
            verticalPadding: Style.space(4)
            onClicked: root.configTab = "speedtest"
          }
          Button {
            text: strings.t("network.quality")
            bordered: true
            active: root.configTab === "quality"
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.caption
            horizontalPadding: Style.space(10)
            verticalPadding: Style.space(4)
            onClicked: root.configTab = "quality"
          }

          Item { Layout.fillWidth: true }

          PanelActionButton {
            iconText: "󰅖"
            tooltipText: strings.t("network.closeConfig")
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.subtitle
            Layout.alignment: Qt.AlignVCenter
            onClicked: root.configOpen = false
          }
        }

        Column {
          visible: root.configTab === "visibility"
          width: parent.width
          spacing: Style.space(6)

          ConfigToggleRow { label: strings.t("network.ping") + " / " + strings.t("network.packetLoss"); checked: root.cfgShowPing; onToggled: { root.cfgShowPing = !root.cfgShowPing; root.saveConfig() } }
          ConfigToggleRow { label: strings.t("network.receiving") + " / " + strings.t("network.sending"); checked: root.cfgShowRates; onToggled: { root.cfgShowRates = !root.cfgShowRates; root.saveConfig() } }
          ConfigToggleRow { label: strings.t("network.downloaded") + " / " + strings.t("network.uploaded"); checked: root.cfgShowTransfer; onToggled: { root.cfgShowTransfer = !root.cfgShowTransfer; root.saveConfig() } }
          ConfigToggleRow { label: strings.t("network.ipAddress") + " / " + strings.t("network.netmask"); checked: root.cfgShowIp; onToggled: { root.cfgShowIp = !root.cfgShowIp; root.cfgShowNetmask = root.cfgShowIp; root.saveConfig() } }
          ConfigToggleRow { label: strings.t("network.gateway"); checked: root.cfgShowGateway; onToggled: { root.cfgShowGateway = !root.cfgShowGateway; root.saveConfig() } }
          ConfigToggleRow { label: strings.t("network.interface") + " / " + strings.t("network.macAddress"); checked: root.cfgShowInterface; onToggled: { root.cfgShowInterface = !root.cfgShowInterface; root.cfgShowMac = root.cfgShowInterface; root.saveConfig() } }
          ConfigToggleRow { label: strings.t("network.dns"); checked: root.cfgShowDns; onToggled: { root.cfgShowDns = !root.cfgShowDns; root.saveConfig() } }
          ConfigToggleRow { label: strings.t("network.egressIp"); checked: root.cfgShowEgressIp; onToggled: { root.cfgShowEgressIp = !root.cfgShowEgressIp; root.saveConfig() } }
        }

        Column {
          visible: root.configTab === "network"
          width: parent.width
          spacing: Style.space(10)

          

          PanelSeparator { foreground: root.bar.foreground }

          ConfigToggleRow {
            label: strings.t("network.publicIpLookup")
            checked: root.cfgEgressFetchEnabled
            onToggled: { root.cfgEgressFetchEnabled = !root.cfgEgressFetchEnabled; root.saveConfig() }
          }

          Button {
            visible: root.cfgEgressFetchEnabled
            width: parent.width
            text: strings.t("network.egressIpFetch")
            bordered: true
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.caption
            horizontalPadding: Style.space(10)
            verticalPadding: Style.space(4)
            onClicked: root.refreshEgressIp(true)
          }

          PanelSeparator { foreground: root.bar.foreground }

          Text {
            textFormat: Text.PlainText
            text: strings.t("network.configInterface")
            color: root.bar.foreground
            opacity: 0.75
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          Button {
            width: parent.width
            text: (root.configIface || "--") + (root.configIfaceDropdownOpen ? "  ▴" : "  ▾")
            iconText: "󰛳"
            bordered: true
            active: true
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.caption
            horizontalPadding: Style.space(10)
            verticalPadding: Style.space(6)
            onClicked: {
              root.configIfaceDropdownOpen = !root.configIfaceDropdownOpen
              if (root.configIfaceDropdownOpen) root.refreshConfigInterfaces()
            }
          }

          Column {
            width: parent.width
            visible: root.configIfaceDropdownOpen
            spacing: Style.space(2)

            Repeater {
              model: root.configInterfaces
              delegate: Button {
                required property var modelData
                readonly property bool selected: root.configIface === modelData.name
                width: parent ? parent.width : 0
                text: modelData.name + (modelData.state ? " (" + modelData.state + ")" : "")
                iconText: "󰛳"
                bordered: true
                active: selected
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.caption
                horizontalPadding: Style.space(10)
                verticalPadding: Style.space(4)
                onClicked: {
                  root.configIface = modelData.name
                  root.configIfaceDropdownOpen = false
                }
              }
            }
          }
          
          Text {
            textFormat: Text.PlainText
            text: strings.t("network.manualIpTitle")
            color: root.bar.foreground
            opacity: 0.75
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          RowLayout {
            width: parent.width
            spacing: Style.space(6)

            Button {
              Layout.fillWidth: true
              text: strings.t("network.modeDhcp")
              bordered: true
              active: root.ipMode === "dhcp"
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.caption
              horizontalPadding: Style.space(10)
              verticalPadding: Style.space(4)
              onClicked: root.ipMode = "dhcp"
            }
            Button {
              Layout.fillWidth: true
              text: strings.t("network.modeManual")
              bordered: true
              active: root.ipMode === "manual"
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.caption
              horizontalPadding: Style.space(10)
              verticalPadding: Style.space(4)
              onClicked: root.ipMode = "manual"
            }
          }

          GridLayout {
            visible: root.ipMode === "manual"
            width: parent.width
            columns: 2
            columnSpacing: Style.space(8)
            rowSpacing: Style.space(6)

            InfoLabel { text: strings.t("network.manualIpAddress") }
            TextField {
              Layout.fillWidth: true
              placeholderText: "192.168.1.10"
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              foreground: root.bar.foreground
              horizontalPadding: Style.spacing.controlGap
              verticalPadding: Style.spacing.controlPaddingY
              text: root.manualIpAddress
              onTextChanged: if (text !== root.manualIpAddress) root.manualIpAddress = text
            }

            InfoLabel { text: strings.t("network.manualPrefix") }
            TextField {
              Layout.fillWidth: true
              placeholderText: "24"
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              foreground: root.bar.foreground
              horizontalPadding: Style.spacing.controlGap
              verticalPadding: Style.spacing.controlPaddingY
              text: root.manualPrefix
              onTextChanged: if (text !== root.manualPrefix) root.manualPrefix = text
            }

            InfoLabel { text: strings.t("network.manualGateway") }
            TextField {
              Layout.fillWidth: true
              placeholderText: "192.168.1.1"
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              foreground: root.bar.foreground
              horizontalPadding: Style.spacing.controlGap
              verticalPadding: Style.spacing.controlPaddingY
              text: root.manualGateway
              onTextChanged: if (text !== root.manualGateway) root.manualGateway = text
            }

            InfoLabel { text: strings.t("network.manualDns") }
            TextField {
              Layout.fillWidth: true
              placeholderText: "1.1.1.1,8.8.8.8"
              font.family: Style.font.family
              font.pixelSize: Style.font.body
              foreground: root.bar.foreground
              horizontalPadding: Style.spacing.controlGap
              verticalPadding: Style.spacing.controlPaddingY
              text: root.manualDns
              onTextChanged: if (text !== root.manualDns) root.manualDns = text
            }
          }

          Text {
            visible: root.manualIpError !== ""
            text: root.manualIpError
            textFormat: Text.PlainText
            color: root.bar.urgent
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
            width: parent.width
          }

          Text {
            textFormat: Text.PlainText
            text: strings.t("network.applyTarget").arg(root.configIface || root.effectiveInterface || "--")
            color: root.bar.foreground
            opacity: 0.7
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
            width: parent.width
          }

          Button {
            width: parent.width
            text: root.ipMode === "dhcp" ? strings.t("network.applyDhcp") : strings.t("network.manualIpApply")
            bordered: true
            active: true
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            fontSize: Style.font.caption
            horizontalPadding: Style.space(10)
            verticalPadding: Style.space(6)
            onClicked: root.requestApplyNetworkMode()
          }

          Column {
            visible: root.confirmApplyOpen
            width: parent.width
            spacing: Style.space(6)

            Text {
              textFormat: Text.PlainText
              text: strings.t("network.confirmApplyTitle")
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              wrapMode: Text.Wrap
              width: parent.width
            }
            Text {
              textFormat: Text.PlainText
              text: strings.t("network.confirmApplyBody").arg(root.pendingApplyConnection || "--").arg(root.pendingApplyIface || "--")
              color: root.bar.foreground
              opacity: 0.85
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
              width: parent.width
            }
            Row {
              width: parent.width
              spacing: Style.space(6)
              Button {
                text: strings.t("network.confirmApply")
                bordered: true
                active: true
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.caption
                horizontalPadding: Style.space(10)
                verticalPadding: Style.space(4)
                onClicked: root.applyNetworkModeConfirmed()
              }
              Button {
                text: strings.t("common.cancel")
                bordered: true
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                fontSize: Style.font.caption
                horizontalPadding: Style.space(10)
                verticalPadding: Style.space(4)
                onClicked: root.confirmApplyOpen = false
              }
            }
          }
        }

        Column {
          visible: root.configTab === "speedtest"
          width: parent.width
          spacing: Style.space(6)

          Text {
            visible: root.depMissing("curl") || root.depMissing("python3")
            textFormat: Text.PlainText
            text: strings.t("network.missingDeps").arg([root.depMissing("curl") ? "curl" : "", root.depMissing("python3") ? "python3" : ""].filter(function(x){return !!x}).join(", "))
            color: root.bar.urgent
            opacity: 0.9
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
            width: parent.width
          }

          ConfigToggleRow { label: strings.t("network.speedtestCollectPublicIp"); checked: root.cfgSpeedtestPublicIp; onToggled: { root.cfgSpeedtestPublicIp = !root.cfgSpeedtestPublicIp; root.saveConfig() } }
          ConfigToggleRow { label: strings.t("network.speedtestCollectProvider"); checked: root.cfgSpeedtestProvider; onToggled: { root.cfgSpeedtestProvider = !root.cfgSpeedtestProvider; root.saveConfig() } }
          ConfigToggleRow { label: strings.t("network.speedtestCollectAsn"); checked: root.cfgSpeedtestAsn; onToggled: { root.cfgSpeedtestAsn = !root.cfgSpeedtestAsn; root.saveConfig() } }

          Text {
            visible: root.cfgSpeedtestPublicIp || root.cfgSpeedtestProvider || root.cfgSpeedtestAsn
            textFormat: Text.PlainText
            text: strings.t("network.externalLookupWarning")
            color: root.bar.urgent
            opacity: 0.9
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
            width: parent.width
          }

          ConfigToggleRow { label: strings.t("network.speedtestSaveHistoryLabel"); checked: root.cfgSpeedtestSaveHistory; onToggled: { root.cfgSpeedtestSaveHistory = !root.cfgSpeedtestSaveHistory; root.saveConfig() } }

          Row {
            visible: root.confirmClearSpeedHistory
            width: parent.width
            spacing: Style.space(8)

            Text {
              Layout.fillWidth: true
              width: parent.width * 0.6
              textFormat: Text.PlainText
              text: strings.t("network.clearHistoryPrompt")
              color: root.bar.foreground
              font.family: root.bar.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.Wrap
            }
            Button {
              text: strings.t("network.clearNow")
              bordered: true
              active: true
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.caption
              horizontalPadding: Style.space(10)
              verticalPadding: Style.space(4)
              onClicked: root.clearSpeedTestHistory()
            }
            Button {
              text: strings.t("common.cancel")
              bordered: true
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.caption
              horizontalPadding: Style.space(10)
              verticalPadding: Style.space(4)
              onClicked: root.confirmClearSpeedHistory = false
            }
          }
        }

        Column {
          visible: root.configTab === "quality"
          width: parent.width
          spacing: Style.space(8)

          ConfigToggleRow {
            label: strings.t("network.qualityMonitoringEnable")
            checked: root.qCfgMonitoringEnabled
            onToggled: { root.setQualitySetting("qualityMonitoringEnabled", !root.qCfgMonitoringEnabled) }
          }

          ConfigToggleRow {
            label: strings.t("network.qualityAutoSpeed")
            checked: root.qCfgContentSpeed
            onToggled: { root.setQualitySetting("contentSpeed", !root.qCfgContentSpeed) }
          }

          ConfigToggleRow {
            label: strings.t("network.qualityNotifyOutages")
            checked: root.qCfgNotifyOutage
            onToggled: { root.setQualitySetting("notifyOutage", !root.qCfgNotifyOutage) }
          }

          ConfigToggleRow {
            label: strings.t("network.qualityUpdateCheck")
            checked: root.qCfgUpdateCheck
            onToggled: { root.setQualitySetting("updateCheck", !root.qCfgUpdateCheck) }
          }

          Text {
            textFormat: Text.PlainText
            width: parent.width
            wrapMode: Text.WordWrap
            text: strings.t("network.qualitySettingsHint")
            color: root.bar.foreground
            opacity: 0.6
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
      }

      Button {
        id: portalAction
        visible: !root.subViewOpen && root.hasCaptivePortal && !root.configOpen
        width: parent.width
        text: strings.t("network.openCaptivePortal")
        iconText: "󰏌"
        foreground: root.bar.urgent
        accent: root.bar.urgent
        fontFamily: root.bar.fontFamily
        verticalPadding: Style.space(10)
        bordered: true
        active: true
        hasCursor: root.cursorActive && root.focusSection === "portal"
        onHovered: function(on) {
          if (!on) return
          root.cursorActive = true
          root.focusSection = "portal"
        }
        onClicked: root.openCaptivePortal()
      }

      // Connection details: transfer metrics first, then IP/Gateway.
      Column {
        // Held while connected but before the details poll has answered
        // (just opened, or a switch that has just landed) as well as through
        // a switch, so the grid never drops out for a beat and comes back.
        visible: !root.subViewOpen && !root.configOpen && (!!root.displayInfo.iface || !!root.info.iface || root.kind !== "disconnected" || root.switchingNetwork)
        width: parent.width
        spacing: Style.spacing.labelGap

        GridLayout {
          width: parent.width
          columns: 4
          columnSpacing: Style.space(20)
          rowSpacing: Style.spacing.labelGap

          // Always mounted: these two used to appear a beat after the panel
          // opened, once the first probe returned, shoving everything below
          // them down. They now hold their place and read "--" until there is
          // a sample, and while the internet is out of reach.
          InfoLabel { visible: root.cfgShowPing; text: strings.t("network.ping") }
          DetailValue {
            visible: root.cfgShowPing
            text: root.viewingActiveInterface ? root.formatPingLatency(root.internetPingLatency) : "--"
            color: root.viewingActiveInterface && root.hasInternetPing && root.internetPingPacketLoss > 0 ? root.bar.urgent : root.bar.foreground
          }
          InfoLabel { visible: root.cfgShowPing; text: strings.t("network.packetLoss") }
          DetailValue {
            visible: root.cfgShowPing
            text: root.viewingActiveInterface ? root.formatPacketLoss(root.internetPingPacketLoss) : "--"
            color: root.viewingActiveInterface && root.hasInternetPing && root.internetPingPacketLoss > 0 ? root.bar.urgent : root.bar.foreground
          }

          InfoLabel { visible: root.cfgShowRates; text: strings.t("network.receiving") }
          DetailValue { visible: root.cfgShowRates; text: root.viewingActiveInterface && root.hasTransferStats ? root.formatRate(root.downloadRate) : "--" }
          InfoLabel { visible: root.cfgShowRates; text: strings.t("network.sending") }
          DetailValue { visible: root.cfgShowRates; text: root.viewingActiveInterface && root.hasTransferStats ? root.formatRate(root.uploadRate) : "--" }

          InfoLabel { visible: root.cfgShowTransfer; text: strings.t("network.downloaded") }
          DetailValue {
            visible: root.cfgShowTransfer
            text: {
              if (root.viewingActiveInterface && root.hasTransferStats) return root.formatBytes(parseFloat(root.info.rx_bytes || "0"))
              if (root.displayInfo.rx_bytes !== undefined) return root.formatBytes(parseFloat(root.displayInfo.rx_bytes || "0"))
              return "--"
            }
          }
          InfoLabel { visible: root.cfgShowTransfer; text: strings.t("network.uploaded") }
          DetailValue {
            visible: root.cfgShowTransfer
            text: {
              if (root.viewingActiveInterface && root.hasTransferStats) return root.formatBytes(parseFloat(root.info.tx_bytes || "0"))
              if (root.displayInfo.tx_bytes !== undefined) return root.formatBytes(parseFloat(root.displayInfo.tx_bytes || "0"))
              return "--"
            }
          }

          InfoLabel { visible: root.cfgShowInterface; text: strings.t("network.interface") }
          DetailValue {
            visible: root.cfgShowInterface
            text: root.displayInfo.iface || "--"
            copyable: !!root.displayInfo.iface
            tooltipText: strings.t("network.copyInterface")
          }
          InfoLabel { visible: root.cfgShowMac; text: strings.t("network.macAddress") }
          DetailValue {
            visible: root.cfgShowMac
            text: root.displayInfo.mac || "--"
            copyable: !!root.displayInfo.mac
            tooltipText: strings.t("network.copyMac")
          }

          InfoLabel { visible: root.cfgShowIp; text: strings.t("network.ipAddress") }
          DetailValue {
            visible: root.cfgShowIp
            text: root.displayInfo.ip || "--"
            copyable: !!root.displayInfo.ip
            tooltipText: strings.t("network.copyIp")
          }
          InfoLabel { visible: root.cfgShowNetmask; text: strings.t("network.netmask") }
          DetailValue {
            visible: root.cfgShowNetmask
            text: Model.prefixToNetmask(root.displayInfo.prefix) || "--"
            copyable: !!Model.prefixToNetmask(root.displayInfo.prefix)
            tooltipText: strings.t("network.copyToClipboard")
          }

          InfoLabel { visible: root.cfgShowDns; text: "DNS 1" }
          DetailValue {
            visible: root.cfgShowDns
            text: root.dnsServerList.length > 0 ? root.dnsServerList[0] : "--"
            copyable: root.dnsServerList.length > 0
            tooltipText: strings.t("network.copyDns")
          }

          InfoLabel { visible: root.cfgShowDns; text: "DNS 2" }
          DetailValue {
            visible: root.cfgShowDns
            text: root.dnsServerList.length > 1 ? root.dnsServerList[1] : "--"
            copyable: root.dnsServerList.length > 1
            tooltipText: strings.t("network.copyDns")
          }

          InfoLabel { visible: root.cfgShowGateway; text: strings.t("network.gateway") }
          DetailValue {
            visible: root.cfgShowGateway
            text: root.displayInfo.gateway || "--"
            copyable: !!root.displayInfo.gateway
            tooltipText: strings.t("network.copyGateway")
          }

          InfoLabel { visible: root.cfgShowEgressIp; text: strings.t("network.egressIp") }
          DetailValue {
            visible: root.cfgShowEgressIp
            text: {
              if (root.egressIp) return root.egressIp
              return egressIpProc.running ? "..." : strings.t("network.egressIpFetch")
            }
            copyable: !!root.egressIp
            actionEnabled: !root.egressIp && !egressIpProc.running
            tooltipText: root.egressIp ? strings.t("network.copyEgressIp") : strings.t("network.egressIpFetchHint")
            onActionClicked: root.refreshEgressIp(true)
          }

        }
      }

      // Column {
      //   visible: root.speedTestHistory.length > 0 || root.speedTestRunning
      //   width: parent.width
      //   spacing: Style.space(8)

      //   Item {
      //     width: parent.width
      //     implicitHeight: historyHeaderRow.implicitHeight

      //     RowLayout {
      //       id: historyHeaderRow
      //       anchors.left: parent.left
      //       anchors.right: parent.right
      //       spacing: Style.space(8)

      //       PanelSectionHeader {
      //         text: strings.t("network.speedTestHistory") + " (" + root.speedTestHistory.length + ")"
      //         foreground: root.bar.foreground
      //         fontFamily: root.bar.fontFamily
      //         Layout.fillWidth: true
      //       }

      //       Text {
      //         textFormat: Text.PlainText
      //         text: root.speedTestHistoryExpanded ? "󰅃" : "󰅀"
      //         color: root.bar.foreground
      //         opacity: 0.7
      //         font.family: root.bar.fontFamily
      //         font.pixelSize: Style.font.body
      //       }

      //       PanelActionButton {
      //         visible: root.speedTestHistoryExpanded && root.speedTestHistory.length > 0 && !root.speedTestRunning
      //         iconText: "󰆴"
      //         tooltipText: strings.t("network.speedTestClearHistory")
      //         foreground: root.bar.foreground
      //         fontFamily: root.bar.fontFamily
      //         onClicked: {
      //           root.speedTestHistory = []
      //           root.saveSpeedTestHistory()
      //         }
      //       }
      //     }

      //     MouseArea {
      //       anchors.left: parent.left
      //       anchors.right: parent.right
      //       anchors.top: parent.top
      //       anchors.bottom: parent.bottom
      //       z: -1
      //       cursorShape: Qt.PointingHandCursor
      //       onClicked: root.speedTestHistoryExpanded = !root.speedTestHistoryExpanded
      //     }
      //   }

      //   Repeater {
      //     model: root.speedTestHistoryExpanded ? root.speedTestHistory.slice(0, 5) : []

      //     delegate: Column {
      //       required property var modelData
      //       required property int index
      //       width: parent ? parent.width : 0
      //       spacing: Style.space(2)

      //       RowLayout {
      //         width: parent.width
      //         spacing: Style.space(8)

      //         Text {
      //           textFormat: Text.PlainText
      //           text: root.formatSpeedTestTime(modelData.timestamp)
      //           color: root.bar.foreground
      //           opacity: 0.6
      //           font.family: root.bar.fontFamily
      //           font.pixelSize: Style.font.caption
      //           Layout.fillWidth: true
      //           elide: Text.ElideRight
      //         }

      //         Text {
      //           textFormat: Text.PlainText
      //           text: root.formatSpeedTestMbps(modelData.downloadMbps) + " ↓  " + root.formatSpeedTestMbps(modelData.uploadMbps) + " ↑"
      //           color: root.bar.foreground
      //           font.family: root.bar.fontFamily
      //           font.pixelSize: Style.font.bodySmall
      //         }

      //         PanelActionButton {
      //           iconText: "󰆴"
      //           tooltipText: strings.t("network.speedTestDelete")
      //           foreground: root.bar.foreground
      //           fontFamily: root.bar.fontFamily
      //           onClicked: root.removeSpeedTestRecord(modelData.timestamp)
      //         }
      //       }

      //       Text {
      //         textFormat: Text.PlainText
      //         visible: !!(modelData.serverIp || modelData.serverHost || modelData.connection)
      //         text: {
      //           var parts = []
      //           if (modelData.serverIp) parts.push(modelData.serverIp)
      //           else if (modelData.serverHost) parts.push(modelData.serverHost)
      //           if (modelData.connection) parts.push(modelData.connection)
      //           return parts.join(" · ")
      //         }
      //         color: root.bar.foreground
      //         opacity: 0.5
      //         font.family: root.bar.fontFamily
      //         font.pixelSize: Style.font.caption
      //         elide: Text.ElideRight
      //         width: parent.width
      //       }
      //     }
      //   }
      // }

      // // Wi-Fi band selection. Only on Wi-Fi, and only when the network answers
      // // on more than one band -- a single-band AP has nothing to toggle.
      // PanelSeparator {
      //   visible: root.canSelectBand
      //   foreground: root.bar.foreground
      // }

      Column {
        visible: !root.subViewOpen && root.canSelectBand
        width: parent.width
        spacing: Style.space(10)

        // "Automatic" rides on the header line rather than under the pills: it
        // qualifies the whole row, and at header scale it reads as a modifier
        // instead of competing with the band choices for attention.
        Item {
          width: parent.width
          implicitHeight: Math.max(bandHeader.implicitHeight, bandAutoRow.implicitHeight)

          PanelSectionHeader {
            id: bandHeader
            text: root.bandSectionTitle
            foreground: root.bar.foreground
            fontFamily: root.bar.fontFamily
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
          }

          Row {
            id: bandAutoRow
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(6)

            PanelSectionHeader {
              id: bandAutoLabel
              text: strings.t("network.automatic")
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              anchors.verticalCenter: parent.verticalCenter
            }

            // Sized off the label rather than the theme's control height so it
            // reads as part of the header, and centred on the label's *glyphs*:
            // PanelSectionHeader carries topPadding to protect Nerd Font
            // overshoot, which pushes its text below its own box centre, so a
            // plain verticalCenter would sit the switch visibly high.
            ToggleSwitch {
              id: bandAutoSwitch
              trackHeight: Math.round(bandAutoLabel.font.pixelSize * 1.2)
              cursorPad: Style.space(3)
              anchors.verticalCenter: bandAutoLabel.verticalCenter
              anchors.verticalCenterOffset: Math.round(bandAutoLabel.topPadding / 2)
              checked: !root.bandPinned
              busy: root.bandBusy
              hasCursor: root.cursorActive && root.focusSection === "band" && root.bandAutoFocused
              foreground: root.bar.foreground
              onToggled: root.toggleBandAuto()

              onHovered: function(isHovered) {
                if (!isHovered) return
                root.cursorActive = true
                root.focusSection = "band"
                root.bandAutoFocused = true
              }

              PanelToolTip {
                visible: bandAutoSwitch.containsMouse
                text: root.bandPinned
                  ? strings.t("network.bandAutoTooltip")
                  : strings.t("network.stayOnBand").arg(root.bandLabel(root.bandCurrent))
                fontFamily: root.bar.fontFamily
              }
            }
          }
        }

        // Collapsing container: the pills animate their height so toggling
        // Automatic slides the sections below into place instead of snapping.
        // `visible` only drops at a real zero, which keeps the row rendered for
        // the whole animation and takes it out of the Column's spacing once
        // it's actually gone.
        Item {
          id: bandPillsClip
          width: parent.width
          clip: true
          visible: height > 0
          height: root.bandPillsVisible ? bandRow.implicitHeight : 0
          opacity: root.bandPillsVisible ? 1 : 0

          Behavior on height {
            NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic }
          }
          Behavior on opacity {
            NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic }
          }

          Row {
            id: bandRow
            width: parent.width
            spacing: Style.space(6)

            readonly property int count: Math.max(1, root.bandAvailable.length)
            readonly property real cellWidth: (width - spacing * (count - 1)) / count

            // Wrapper takes modelData/index from the Repeater's delegate
            // context, which doesn't bind into nested `component` declarations,
            // and passes them down explicitly -- same shape as the network
            // list delegate.
            Repeater {
              model: root.bandAvailable

              delegate: Item {
                required property var modelData
                required property int index
                width: bandRow.cellWidth
                height: bandPill.implicitHeight

                BandPill {
                  id: bandPill
                  band: modelData
                  slot: index
                  width: parent.width
                }
              }
            }
          }
        }

      }

      // DNS provider selection.
      PanelSeparator {
        visible: !root.subViewOpen && !root.configOpen
        foreground: root.bar.foreground
      }

      Column {
        visible: !root.subViewOpen && !root.configOpen
        width: parent.width
        spacing: Style.space(10)

        PanelSectionHeader {
          text: strings.t("network.dnsProvider")
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
        }

        Row {
          id: dnsRow
          width: parent.width
          spacing: Style.space(6)

          readonly property int count: root.dnsProviders.length
          readonly property real cellWidth: (width - spacing * (count - 1)) / count

          Repeater {
            model: root.dnsProviders

            DnsProviderPill {
              required property string modelData
              provider: modelData
              tooltipText: modelData === "DHCP" ? strings.t("network.dnsFromDhcp")
                : modelData === "Custom" ? strings.t("network.setCustomDns")
                : strings.t("network.setDnsTo").arg(modelData)
              width: dnsRow.cellWidth
              onClicked: root.setDns(provider)
            }
          }
        }

        Column {
          visible: root.customDnsEditing
          width: parent.width
          spacing: Style.space(6)

          TextField {
            id: customDnsField
            width: parent.width
            placeholderText: strings.t("network.dnsCustomPlaceholder")
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            foreground: root.bar.foreground
            horizontalPadding: Style.spacing.controlGap
            verticalPadding: Style.spacing.controlPaddingY
            text: root.customDnsText
            onTextChanged: if (text !== root.customDnsText) root.customDnsText = text
            onAccepted: root.submitCustomDns()
            Keys.onEscapePressed: root.cancelCustomDnsEditor()
            onVisibleChanged: if (visible) Qt.callLater(forceActiveFocus)
          }

          Text {
            visible: root.customDnsError !== ""
            text: root.customDnsError
            textFormat: Text.PlainText
            color: root.bar.urgent
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.Wrap
            width: parent.width
          }

          Row {
            width: parent.width
            spacing: Style.space(6)

            Button {
              text: strings.t("common.cancel")
              bordered: true
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.caption
              horizontalPadding: Style.space(10)
              verticalPadding: Style.space(4)
              onClicked: root.cancelCustomDnsEditor()
            }

            Button {
              text: strings.t("network.dnsCustomApply")
              bordered: true
              active: true
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              fontSize: Style.font.caption
              horizontalPadding: Style.space(10)
              verticalPadding: Style.space(4)
              onClicked: root.submitCustomDns()
            }
          }
        }
      }


      // Wi-Fi networks (only if a Wi-Fi station is available).
      PanelSeparator {
        visible: !root.subViewOpen && root.wifiStationAvailable && !root.configOpen
        foreground: root.bar.foreground
      }

      PanelSectionHeader {
        visible: !root.subViewOpen && !root.configOpen && root.wifiStationAvailable && root.scanning
        text: strings.t("network.scanningWifi")
        foreground: root.bar.foreground
        fontFamily: root.bar.fontFamily
      }

      // Scrollable network list — cap the height so a busy neighbourhood
      // doesn't push the popup off-screen. ListView (vs Repeater+Column)
      // gives us positionViewAtIndex for free, which is what keeps the
      // keyboard-selected row scrolled into view as j/k walk past the
      // visible window.
      ListView {
        id: networkList
        visible: !root.subViewOpen && root.wifiStationAvailable && !root.configOpen
        width: parent.width
        height: Math.min(contentHeight, Style.space(252))
        spacing: Style.space(4)
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        interactive: contentHeight > height

        ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }

        model: root.wifiStationAvailable ? root.wifiNetworks : []
        currentIndex: root.selectedIndex
        onCurrentIndexChanged: if (currentIndex >= 0) positionViewAtIndex(currentIndex, ListView.Contain)

        // Wrapper takes the required props from ListView's delegate context
        // (which doesn't bind into nested `component` declarations like
        // NetworkRow) and passes them down explicitly.
        delegate: Item {
          required property var modelData
          required property int index
          readonly property string sectionTitle: root.wifiSectionTitle(index)
          width: ListView.view.width
          height: delegateColumn.implicitHeight

          // Opening the passphrase prompt grows the row, which can push the
          // field below the list's clip on the bottom rows; scroll it in.
          function revealPrompt() {
            if (row.isPasswordOpen) networkList.positionViewAtIndex(index, ListView.Contain)
          }
          onHeightChanged: if (row.isPasswordOpen) Qt.callLater(revealPrompt)

          Column {
            id: delegateColumn
            width: parent.width
            spacing: Style.space(4)
            // A header that follows rows needs air above it, or it reads as
            // a caption for the row it sits under.
            topPadding: index > 0 && sectionTitle !== "" ? Style.space(8) : 0

            PanelSectionHeader {
              visible: sectionTitle !== ""
              text: sectionTitle
              foreground: root.bar.foreground
              fontFamily: root.bar.fontFamily
              height: visible ? implicitHeight : 0
            }

            NetworkRow {
              id: row
              width: parent.width
              net: modelData
              index: parent.parent.index
            }
          }
        }

        footer: Component {
          Item {
            width: networkList.width
            height: root.hiddenCount > 0 ? hiddenHeader.implicitHeight + Style.space(8) : 0
            visible: root.hiddenCount > 0

            RowLayout {
              id: hiddenHeader
              anchors.left: parent.left
              anchors.right: parent.right
              anchors.top: parent.top
              anchors.topMargin: Style.space(8)
              spacing: Style.space(8)

              PanelSectionHeader {
                text: strings.t("network.hiddenNetworks") + " (" + root.hiddenCount + ")"
                foreground: root.bar.foreground
                fontFamily: root.bar.fontFamily
                Layout.fillWidth: true
              }

              Text {
                textFormat: Text.PlainText
                text: root.hiddenNetworksExpanded ? "󰅃" : "󰅀"
                color: root.bar.foreground
                opacity: 0.7
                font.family: root.bar.fontFamily
                font.pixelSize: Style.font.body
              }
            }

            MouseArea {
              anchors.fill: hiddenHeader
              cursorShape: Qt.PointingHandCursor
              onClicked: {
                root.hiddenNetworksExpanded = !root.hiddenNetworksExpanded
                root.rebuildWifiRows()
              }
            }
          }
        }
      }
    }
    }
  }

  // One Wi-Fi band pill. `active` (fill) is the band actually in use and
  // `selected` (bold) is the pinned choice; with Automatic on nothing is
  // pinned, so only the live band lights up and the two can no longer read as
  // a contradiction. They land on the same pill once a band is pinned.
  component BandPill: Button {
    id: pill
    required property string band
    required property int slot

    text: root.bandLabel(band)
    tooltipText: root.bandTooltip(band)
    fontSize: Style.font.bodySmall
    foreground: root.bar.foreground
    fontFamily: root.bar.fontFamily
    horizontalPadding: Style.spacing.controlPaddingX
    verticalPadding: Style.spacing.controlPaddingY + Style.space(2)
    bordered: true

    active: root.bandCurrent === band
    selected: root.bandEffective === band
    hasCursor: root.cursorActive && root.focusSection === "band"
      && !root.bandAutoFocused && root.bandIndex === slot

    onClicked: root.setBand(band)

    onHovered: function(isHovered) {
      if (!isHovered) return
      root.cursorActive = true
      root.focusSection = "band"
      root.bandAutoFocused = false
      root.bandIndex = pill.slot
    }
  }

  // One DNS provider pill. The cursor + current visuals come entirely from
  // CursorSurface; this component just binds them to the panel's cursor
  // state and renders the label/tooltip/click target.
  component DnsProviderPill: Button {
    id: pill
    required property string provider
    required property int index

    text: provider === "Custom" ? strings.t("network.dnsCustom") : provider
    fontSize: Style.font.bodySmall
    foreground: root.bar.foreground
    fontFamily: root.bar.fontFamily
    horizontalPadding: Style.spacing.controlPaddingX
    verticalPadding: Style.spacing.controlPaddingY + Style.space(2)
    bordered: true

    // Map the panel's domain semantics onto Button's structural props:
    // `current DNS` is the pill's `active` fill; the keyboard cursor lights
    // up `hasCursor`.
    active: root.dnsEffective === provider
    hasCursor: root.cursorActive && root.focusSection === "dns" && root.dnsIndex === index

    onHovered: function(isHovered) {
      if (!isHovered) return
      root.cursorActive = true
      root.focusSection = "dns"
      root.dnsIndex = pill.index
    }
  }

  // A single Wi-Fi network entry. Collapses to a one-line pill normally;
  // expands inline to a passphrase prompt when the user picks a network that
  // requires credentials we do not have. Clicking a connected row
  // disconnects.
  component NetworkRow: CursorSurface {
    id: row
    required property var net
    required property int index

    readonly property bool isConnected: net && net.connected
    readonly property bool isKnown: !!(net && net.known)
    readonly property bool requiresCredentials: net ? root.requiresCredentials(net.security) : false
    readonly property bool isEnterprise: net
      ? (net.security === WifiSecurityType.Wpa2Eap || net.security === WifiSecurityType.WpaEap)
      : false
    readonly property bool canForget: root.canForgetNetwork(net)
    readonly property bool isSelected: root.focusSection === "wifi" && root.selectedIndex === index
    readonly property bool forgetFocused: isSelected && root.wifiActionFocused && canForget
    readonly property bool forgetVisible: canForget && (!requiresCredentials || forgetFocused || rightMouse.containsMouse)

    hasCursor: root.cursorActive && isSelected && !root.wifiActionFocused
    current: isConnected
    foreground: root.bar.foreground
    fill: root.hoverFill
    currentFill: root.selectedFill
    // Gate on the matching *Kind/*Reason being non-empty so a hidden-SSID
    // row (ssid == "") doesn't match the "" defaults of actionSsid etc.
    readonly property bool isBusy: root.actionKind !== "" && root.actionSsid === (net ? net.ssid : "")
    readonly property bool isFailed: root.failureReason !== "" && root.failureSsid === (net ? net.ssid : "")
    readonly property bool isPasswordOpen: root.passwordSsid !== "" && root.passwordSsid === (net ? net.ssid : "")

    function submitCredentials() {
      if (!net || root.busy || root.passwordText.length === 0) return
      if (!isEnterprise) return root.connectWithPassphrase(net.ssid, root.passwordText)
      if (root.identityText.length > 0) root.connectEnterprise(net.ssid, root.identityText, root.passwordText)
    }

    Connections {
      target: row.net ? root.networkForSsid(row.net.ssid) : null
      function onConnectionFailed(reason) {
        // Background auto-connect retries fire this too; only reprompt for
        // the connect started from this panel. Checked before
        // failNetworkAction, which clears the action state.
        var ours = root.actionKind === "connect" && root.actionSsid === (row.net.ssid || "")
        root.failNetworkAction(root.networkForSsid(row.net.ssid), reason)
        if (ours && root.shouldRepromptPassphrase(reason, row.requiresCredentials)) root.openPasswordPrompt(row.net.ssid)
      }
    }

    readonly property string statusText: {
      if (!net) return ""
      if (isPasswordOpen) return ""
      if (isBusy && root.actionKind === "connect") return strings.t("network.connecting")
      if (isBusy && root.actionKind === "disconnect") return strings.t("network.disconnecting")
      if (isBusy && root.actionKind === "forget") return strings.t("network.forgetting")
      if (isFailed) return root.failureReason || strings.t("network.failed")
      if (isConnected && root.kind === "wifi" && root.hasCaptivePortal) return strings.t("network.signInRequired")
      if (isConnected) return strings.t("network.connected")
      return ""
    }

    readonly property color statusColor: {
      if (isFailed) return root.bar.urgent
      if (isBusy) return root.bar.foreground
      if (isConnected && root.kind === "wifi" && root.hasCaptivePortal) return root.bar.urgent
      if (isConnected) return root.bar.foreground
      return Qt.darker(root.bar.foreground, 1.5)
    }

    implicitHeight: rowBody.implicitHeight + (isPasswordOpen ? passwordPanel.implicitHeight + Style.spacing.md : 0)
    // The prompt slides open and shut instead of jumping, cropped meanwhile.
    // Both ways take the same time: moving the prompt to another row shrinks
    // one while the other grows, so the list's total height holds still.
    clip: true
    Behavior on implicitHeight {
      NumberAnimation { duration: Style.duration(180); easing.type: Easing.Bezier; easing.bezierCurve: Style.easeOut }
    }

    MouseArea {
      id: rowMouse
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      height: rowBody.implicitHeight
      hoverEnabled: true
      acceptedButtons: Qt.LeftButton
      cursorShape: row.isPasswordOpen ? Qt.ArrowCursor : Qt.PointingHandCursor
      enabled: !root.busy

      // Move the cursor here when the mouse enters; mouse leaving doesn't
      // clear it (so the cursor stays where the mouse last was and
      // subsequent j/k pick up from this row).
      onContainsMouseChanged: if (containsMouse) { root.cursorActive = true; root.focusSection = "wifi"; root.selectedIndex = row.index; root.wifiActionFocused = false }

      onClicked: {
        if (!row.net) return
        // Resync cursor in case keyboard nav moved it away while the mouse
        // stayed parked on this row — the click target is unambiguously here.
        root.cursorActive = true
        root.focusSection = "wifi"
        root.selectedIndex = row.index
        root.wifiActionFocused = false
        if (row.isPasswordOpen) return
        if (row.isConnected) {
          root.disconnectRow(row.net.ssid)
          return
        }
        if (row.requiresCredentials && !row.isKnown) {
          root.openPasswordPrompt(row.net.ssid)
          return
        }
        root.connectDirectly(row.net.ssid)
      }
    }

    Item {
      id: rowBody
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      implicitHeight: Math.max(networkIcon.implicitHeight, networkInfo.implicitHeight, rightAction.implicitHeight) + Style.spacing.rowPaddingX

      Text {
        id: networkIcon
        textFormat: Text.PlainText
        text: row.net ? Model.connectionIcon("wifi", row.net.signal,
          row.isConnected && root.kind === "wifi" ? root.connectivity : "") : ""
        color: row.statusColor
        font.family: root.bar.fontFamily
        font.pixelSize: Style.font.title
        anchors.left: parent.left
        anchors.verticalCenter: parent.verticalCenter
      }

      Row {
        id: rowActions
        spacing: Style.space(4)
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter

        Item {
          id: hideAction
          visible: !!(row.net && row.net.ssid) && (rowMouse.containsMouse || row.isSelected || row.net.hidden)
          width: Style.space(22)
          height: Style.space(22)

          Text {
            textFormat: Text.PlainText
            anchors.centerIn: parent
            text: row.net && row.net.hidden ? "󰈈" : "󰈉"
            color: Qt.darker(root.bar.foreground, 1.2)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.subtitle
          }

          MouseArea {
            id: hideMouse
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton
            cursorShape: Qt.PointingHandCursor
            onClicked: {
              if (!row.net) return
              if (row.net.hidden) root.unhideSsid(row.net.ssid)
              else root.hideSsid(row.net.ssid)
            }
          }

          PanelToolTip {
            visible: hideMouse.containsMouse
            text: row.net && row.net.hidden ? strings.t("network.unhideNetwork") : strings.t("network.hideNetwork")
            fontFamily: root.bar.fontFamily
          }
        }

        Item {
          id: rightAction
          visible: row.requiresCredentials || row.canForget
          width: Style.space(22)
          height: Style.space(22)

          Text {
            id: lockIndicator
            textFormat: Text.PlainText
            visible: row.requiresCredentials || row.forgetVisible
            width: parent.width
            anchors.verticalCenter: parent.verticalCenter
            horizontalAlignment: Text.AlignHCenter
            text: row.forgetVisible ? "󰅙" : "󰌾"
            color: row.forgetVisible ? root.bar.urgent : Qt.darker(root.bar.foreground, 1.4)
            font.family: root.bar.fontFamily
            font.pixelSize: Style.font.subtitle
          }

          BorderSurface {
            anchors.fill: parent
            visible: row.forgetFocused
            color: Style.hoverFillFor(root.bar.urgent, root.bar.urgent)
            borderSpec: Border.controlSpec("hover-cursor", root.bar.urgent, root.bar.urgent)
            radius: Style.cornerRadius
            z: -1
          }

          MouseArea {
            id: rightMouse
            anchors.fill: parent
            hoverEnabled: true
            acceptedButtons: Qt.LeftButton
            enabled: row.canForget && !root.busy
            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
            onContainsMouseChanged: if (containsMouse) { root.cursorActive = true; root.focusSection = "wifi"; root.selectedIndex = row.index; root.wifiActionFocused = true }
            onClicked: if (row.net) root.forget(row.net)
          }

          PanelToolTip {
            visible: rightMouse.containsMouse || row.forgetFocused
            text: strings.t("network.forgetNetwork")
            fontFamily: root.bar.fontFamily
          }
        }
      }

      Column {
        id: networkInfo
        spacing: Style.space(1)
        anchors.left: networkIcon.right
        anchors.leftMargin: Style.space(10)
        anchors.right: rowActions.visible ? rowActions.left : parent.right
        anchors.rightMargin: rowActions.visible ? Style.space(8) : 0
        anchors.verticalCenter: parent.verticalCenter

        Text {
          textFormat: Text.PlainText
          text: row.net ? (row.net.ssid || strings.t("network.hidden")) : ""
          color: root.bar.foreground
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.body
          elide: Text.ElideRight
          width: parent.width
        }
        Text {
          textFormat: Text.PlainText
          // Signal strength is conveyed by the wifi-bars icon and the
          // right-edge glyph/buttons carry protection or forget affordances,
          // so the second line only carries action status (Connecting…,
          // Connected, Failed, etc.). Collapses to zero height when empty
          // so rows without status keep a tight one-line look.
          text: row.statusText
          visible: row.statusText !== ""
          height: visible ? implicitHeight : 0
          color: row.statusColor
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.caption
          elide: Text.ElideRight
          width: parent.width
        }
      }
    }

    Timer {
      id: failureTimer
      interval: 2000
      running: row.isFailed && row.isPasswordOpen
      onTriggered: {
        root.failureSsid = ""
        root.failureReason = ""
        pwField.forceActiveFocus()
      }
    }

    // Inline passphrase prompt — shown when we hit a protected network we
    // don't have saved credentials for, or when a connect fails because the
    // saved passphrase is wrong. Submitting (Enter or the check button) fires
    // connect; Esc cancels back to the row.
    Item {
      id: passwordPanel
      visible: opacity > 0
      opacity: row.isPasswordOpen ? 1 : 0
      Behavior on opacity {
        NumberAnimation { duration: Style.duration(row.isPasswordOpen ? 180 : 90); easing.type: Easing.OutCubic }
      }
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: rowMouse.bottom
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(10)
      anchors.topMargin: Style.space(4)
      implicitHeight: (idField.visible ? idField.implicitHeight + Style.space(4) : 0) + pwField.implicitHeight + Style.spacing.rowGap
      height: implicitHeight

      // Show-password toggle; every prompt opens masked again. Reset on
      // close, not when the fade-out ends, or reopening mid-fade stays clear.
      property bool revealed: false
      readonly property bool open: row.isPasswordOpen
      onOpenChanged: if (!open) revealed = false

      TextField {
        id: idField
        visible: row.isEnterprise && !row.isBusy && !row.isFailed
        anchors.left: parent.left
        anchors.right: pwActions.left
        anchors.top: parent.top
        anchors.rightMargin: Style.space(6)
        placeholderText: strings.t("network.identity")
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        foreground: root.bar.foreground
        horizontalPadding: Style.spacing.controlGap
        verticalPadding: Style.spacing.controlPaddingY
        enabled: !row.isBusy
        text: row.isPasswordOpen ? root.identityText : ""

        onAccepted: pwField.forceActiveFocus()
        onTextChanged: if (row.isPasswordOpen && text !== root.identityText) root.identityText = text
        Keys.onEscapePressed: root.cancelPasswordPrompt()

        onVisibleChanged: if (visible) Qt.callLater(forceActiveFocus)
        Component.onCompleted: if (visible) Qt.callLater(forceActiveFocus)
      }

      TextField {
        id: pwField
        visible: !row.isBusy && !row.isFailed
        anchors.left: parent.left
        anchors.right: pwActions.left
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Style.spacing.rowGap / 2
        anchors.rightMargin: Style.space(6)
        password: true
        revealed: passwordPanel.revealed
        placeholderText: strings.t("network.passphrase")
        font.family: Style.font.family
        font.pixelSize: Style.font.body
        foreground: root.bar.foreground
        horizontalPadding: Style.spacing.controlGap
        verticalPadding: Style.spacing.controlPaddingY
        enabled: !row.isBusy
        text: row.isPasswordOpen ? root.passwordText : ""

        onAccepted: row.submitCredentials()
        onTextChanged: if (row.isPasswordOpen && text !== root.passwordText) root.passwordText = text
        Keys.onEscapePressed: root.cancelPasswordPrompt()

        onVisibleChanged: if (visible && !row.isEnterprise) Qt.callLater(forceActiveFocus)
        Component.onCompleted: if (visible && !row.isEnterprise) Qt.callLater(forceActiveFocus)
      }

      BorderSurface {
        id: statusMsgWrapper
        visible: row.isBusy || row.isFailed
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        height: Style.spacing.controlHeight
        color: Style.normalFillFor(root.bar.foreground)
        borderSpec: Border.controlSpec("normal", root.bar.foreground, Commons.Color.accent)
        radius: Style.cornerRadius

        Text {
          textFormat: Text.PlainText
          anchors.fill: parent
          horizontalAlignment: Text.AlignHCenter
          verticalAlignment: Text.AlignVCenter
          text: row.isFailed ? strings.t("network.wrongPassword") : strings.t("network.connecting")
          color: row.isFailed ? root.bar.urgent : root.bar.foreground
          font.family: root.bar.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
      }

      // Not focus targets, so typing carries on in pwField after a click.
      Row {
        id: pwActions
        visible: !row.isBusy && !row.isFailed
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        spacing: Style.space(2)

        PanelActionButton {
          iconText: passwordPanel.revealed ? "󰈉" : "󰈈"
          tooltipText: passwordPanel.revealed ? strings.t("network.hidePassword") : strings.t("network.showPassword")
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: passwordPanel.revealed = !passwordPanel.revealed
        }

        PanelActionButton {
          enabled: row.net && pwField.text.length > 0 && (!row.isEnterprise || idField.text.length > 0)
          iconText: "󰄬"
          tooltipText: strings.t("network.connect")
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: row.submitCredentials()
        }

        PanelActionButton {
          iconText: "✕"
          fontSize: Style.font.bodySmall
          tooltipText: strings.t("common.cancel")
          foreground: root.bar.foreground
          fontFamily: root.bar.fontFamily
          onClicked: root.cancelPasswordPrompt()
        }
      }
    }
  }


  NetworkSpeedTestOverlay {
    fontFamily: Style.font.family
    layerNamespace: "omarchy-network-plus-speedtest"
    title: root.speedTestConnection
    leftLabel: strings.t("speedtest.download")
    rightLabel: strings.t("speedtest.upload")
    runAgainTooltip: Commons.I18n.t("speedtest.measureAgainVia").arg(root.speedTestServerHost)
    running: root.speedTestRunning
    leftValue: root.speedTestDownloadValue
    rightValue: root.speedTestUploadValue
    leftLive: root.speedTestRunning && root.speedTestPhase === "down"
    rightLive: root.speedTestRunning && root.speedTestPhase === "up"
    error: root.speedTestError
    open: root.speedTestOverlayOpen
    historyTitle: strings.t("network.speedTestHistory")
    noHistoryText: strings.t("network.speedTestNoHistory")
    clearHistoryText: strings.t("network.speedTestClearHistory")
    pingLabel: strings.t("network.ping")
    packetLossLabel: strings.t("network.packetLoss")
    publicIpLabel: strings.t("network.speedTestPublicIp")
    localIpLabel: strings.t("network.speedTestLocalIp")
    providerLabel: strings.t("network.speedTestProvider")
    asnLabel: strings.t("network.speedTestAsn")
    asnPrefixesLabel: strings.t("network.speedTestAsnPrefixes")
    serverLabel: strings.t("network.speedTestServer")
    backText: strings.t("network.speedTestBack")
    copyHint: strings.t("network.clickToCopy")
    deleteText: strings.t("network.speedTestDelete")
    downloadLabel: strings.t("speedtest.download")
    uploadLabel: strings.t("speedtest.upload")
    peakLabel: strings.t("network.speedTestPeak")
    avgLabel: strings.t("network.speedTestAvg")
    durationLabel: strings.t("network.speedTestDuration")
    samplesLabel: strings.t("network.speedTestSamples")
    historyItems: root.speedTestOverlayHistory()
    onCloseRequested: root.closeSpeedTest()
    onRunAgainRequested: root.runSpeedTest()
    onDeleteHistoryRequested: function(timestamp) { root.removeSpeedTestRecord(timestamp) }
    onClearHistoryRequested: root.clearSpeedTestHistory()
    onCopyRequested: function(text) { root.copyToClipboard(text) }
  }

  Process {
    id: speedTestProc
    stdout: SplitParser { onRead: function(line) { root.updateSpeedTestLine(line) } }
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.speedTestStderr = String(text || "").trim()
        if (root.speedTestError !== "" && root.speedTestStderr !== "") root.speedTestError = root.speedTestStderr
      }
    }
    onExited: function(exitCode) {
      speedTestPhaseTimer.stop()

      if (root.speedTestPendingRun) {
        root.speedTestPendingRun = false
        root.speedTestExpectedStop = false
        if (root.speedTestOverlayOpen) Qt.callLater(root.runSpeedTest)
        return
      }

      if (!root.speedTestExpectedStop && exitCode !== 0) {
        root.speedTestError = root.speedTestStderr || strings.t("speedtest.failed")
        root.speedTestPhase = ""
        root.speedTestRunning = false
        return
      }

      root.speedTestExpectedStop = false
      root.finishSpeedTestPhase()
    }
  }

  Timer {
    id: speedTestPhaseTimer
    interval: 20000
    repeat: false
    onTriggered: root.stopSpeedTestPhase()
  }

  Process {
    id: speedTestIpProc
    command: [root.scriptPath("speedtest-server-ip.sh")]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var ip = String(text || "").trim().split(/\s+/)[0] || ""
        if (root.isValidIpv4(ip)) root.speedTestServerIp = ip
      }
    }
  }

  Process {
    id: speedTestPublicIpProc
    command: [root.scriptPath("speedtest-public-ip.sh")]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (!raw) return
        var limit = function(v, n) { return String(v || "").slice(0, n) }
        try {
          var obj = JSON.parse(raw)
          var ip = limit(obj.ip, 64).trim()
          if (root.cfgSpeedtestPublicIp && (root.isValidIpv4(ip) || /^[0-9a-fA-F:.]+$/.test(ip))) root.speedTestPublicIp = ip
          if (root.cfgSpeedtestProvider && obj.city) root.speedTestCity = limit(obj.city, 64)
          if (root.cfgSpeedtestProvider && obj.country) root.speedTestCountry = limit(obj.country, 16)
          if (obj.org) {
            var org = limit(obj.org, 128)
            var m = /^AS(\d+)\s*(.*)$/.exec(org)
            if (root.cfgSpeedtestProvider) {
              root.speedTestProvider = m && m[2] ? limit(m[2], 96) : org
            }
            if (root.cfgSpeedtestAsn && m) {
              root.speedTestAsn = "AS" + m[1]
              root.speedTestAsnPrefixes = ""
              root.resolveSpeedTestAsnPrefixes(m[1])
            }
          }
          return
        } catch (e) {}
        var ip2 = raw.split(/\s+/)[0] || ""
        if (root.cfgSpeedtestPublicIp && root.isValidIpv4(ip2)) root.speedTestPublicIp = ip2
      }
    }
  }

  Process {
    id: speedTestAsnPrefixesProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var prefixes = String(text || "").trim().replace(/\s+/g, " ")
        if (prefixes) root.speedTestAsnPrefixes = prefixes
      }
    }
  }

  Process {
    id: speedTestWifiInfoProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var lines = String(text || "").replace(/\r\n/g, "\n").split("\n")
        var std = (lines[0] || "").trim()
        var band = (lines[1] || "").trim()
        var tx = (lines[2] || "").trim()
        if (std) root.speedTestWifiStandard = std
        if (band) root.speedTestWifiBand = band
        if (tx) root.speedTestLinkSpeed = tx
      }
    }
  }

  Process {
    id: speedTestSaveProc
    property string payload: ""
    stdinEnabled: true
    onStarted: {
      if (payload !== "") write(payload)
      payload = ""
      stdinEnabled = false
    }
  }

  FileView {
    id: speedTestHistoryFile
    path: root.speedTestHistoryPath
    printErrors: false
    onLoaded: {
      var raw = String(text() || "")
      if (raw.length > 262144) raw = raw.slice(0, 262144)
      var parsed = []
      try { parsed = JSON.parse(raw) } catch (e) { parsed = [] }
      if (!Array.isArray(parsed)) parsed = []
      root.speedTestHistory = parsed.slice(0, root.speedTestHistoryLimit)
    }
    onLoadFailed: root.speedTestHistory = []
  }

  Process {
    id: configSaveProc
    property string payload: ""
    stdinEnabled: true
    onStarted: {
      if (payload !== "") write(payload)
      payload = ""
      stdinEnabled = false
    }
  }

  FileView {
    id: configFile
    path: root.configPath
    printErrors: false
    onLoaded: {
      var parsed = {}
      try { parsed = JSON.parse(text()) } catch (e) { parsed = {} }
      root.applyConfig(parsed)
    }
    onLoadFailed: {}
  }

  Process {
    id: hiddenSsidsSaveProc
    property string payload: ""
    stdinEnabled: true
    onStarted: {
      if (payload !== "") write(payload)
      payload = ""
      stdinEnabled = false
    }
  }

  Process {
    id: clipboardProc
    property string payload: ""
    stdinEnabled: true
    onStarted: {
      if (payload !== "") write(payload)
      payload = ""
      stdinEnabled = false
    }
  }

  Process {
    id: secureStateProc
    command: [root.scriptPath("secure-state.sh")]
  }

  FileView {
    id: hiddenSsidsFile
    path: root.hiddenSsidsPath
    printErrors: false
    onLoaded: {
      var parsed = []
      try { parsed = JSON.parse(text()) } catch (e) { parsed = [] }
      root.hiddenSsids = Array.isArray(parsed) ? parsed.map(String) : []
      root.rebuildWifiRows()
    }
    onLoadFailed: {
      root.hiddenSsids = []
      root.rebuildWifiRows()
    }
  }

  component ConfigToggleRow: Item {
    id: toggleRow
    property string label: ""
    property bool checked: false
    signal toggled()
    width: parent ? parent.width : 0
    implicitHeight: Math.max(labelText.implicitHeight, toggleSwitch.implicitHeight)

    Text {
      id: labelText
      anchors.left: parent.left
      anchors.right: toggleSwitch.left
      anchors.rightMargin: Style.space(12)
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: toggleRow.label
      color: root.bar.foreground
      font.family: root.bar.fontFamily
      font.pixelSize: Style.font.bodySmall
      elide: Text.ElideRight
    }

    ToggleSwitch {
      id: toggleSwitch
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      checked: toggleRow.checked
      foreground: root.bar.foreground
      onToggled: toggleRow.toggled()
    }
  }

  component DetailValue: InfoValue {
    property bool copyable: false
    property string tooltipText: strings.t("network.copyToClipboard")
    property string hoverText: ""
    property bool actionEnabled: false
    signal actionClicked()

    Layout.fillWidth: true
    horizontalAlignment: Text.AlignRight

    MouseArea {
      id: valueMouse
      anchors.fill: parent
      enabled: (copyable && parent.text !== "" && parent.text !== "--") || actionEnabled
      hoverEnabled: enabled || hoverText !== ""
      cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
      onClicked: {
        if (copyable && parent.text !== "" && parent.text !== "--") root.copyToClipboard(parent.text)
        else if (actionEnabled) parent.actionClicked()
      }
    }

    PanelToolTip {
      visible: valueMouse.containsMouse && (hoverText !== "" || valueMouse.enabled)
      text: hoverText !== "" ? hoverText : tooltipText
      fontFamily: root.bar.fontFamily
    }
  }

  component InfoLabel: Text {
    textFormat: Text.PlainText
    color: root.bar.foreground
    opacity: 0.6
    font.family: root.bar.fontFamily
    font.pixelSize: Style.font.bodySmall
  }

  component InfoValue: Text {
    textFormat: Text.PlainText
    color: root.bar.foreground
    font.family: root.bar.fontFamily
    font.pixelSize: Style.font.bodySmall
  }
}
