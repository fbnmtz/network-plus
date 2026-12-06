pragma ComponentBehavior: Bound

import QtQuick
import QtQuick.Controls
import Quickshell
import qs.Commons
import qs.Ui
import "PwStates.js" as PwStates
import "PwLabels.js" as PwLabels

// The Pathwatch panel: three pages in one popout — Path List (glanceable
// triage for up to 10 paths), Path Detail (one path expanded: strip,
// segment bar, hop table, history, events), and Settings (shared
// config.json editor, applied through the daemon's --apply-config mode).
// Design history: CHANGELOG.md.
//
// The visible window is the KeyboardPanel below: qs.Ui.Panel only carries
// the open/close state — a panel implementation must instantiate its own
// KeyboardPanel (as the stock panels do) or nothing renders.
Panel {
  id: root
  moduleName: "cokeandrice.pathwatch"

  property var anchorItem: null
  property var hostWidget: null
  property var pathService: null

  // The bar identifies a panel by its bar widget, not by this nested item:
  // the popout coordinator compares against the slot's activeItem.
  readonly property var barIdentity: hostWidget || root

  // Same screen/IPC wiring other plugin panels use: the panel registers its
  // IPC target only on the main screen, so open/close routes correctly.
  readonly property var panelScreen: anchorItem && anchorItem.QsWindow.window
    ? anchorItem.QsWindow.window.screen : null
  readonly property var mainScreen: {
    var best = null
    var screens = Quickshell.screens
    for (var i = 0; i < screens.length; i++) {
      if (!best || screens[i].width * screens[i].height > best.width * best.height)
        best = screens[i]
    }
    return best
  }
  ipcTarget: panelScreen && panelScreen === mainScreen ? moduleName : ""

  readonly property bool ready: !!pathService
    && pathService.initialized === true
  // The list follows the saved config at once: a deleted or
  // disabled path leaves as soon as the file says so, and an added
  // one appears as pending, instead of both waiting for the daemon's
  // next cycle. Daemon ids are mirrored so evidence still matches.
  readonly property var savedTargets: {
    if (!ready || !pathService.configLoaded || !pathService.config
        || !Array.isArray(pathService.config.targets)) return null
    var list = pathService.config.targets
    var ids = daemonTargetIds(list)
    var out = []
    for (var i = 0; i < list.length; i++)
      if (ids[i] && list[i].enabled !== false)
        out.push({ id: ids[i], cfg: list[i] })
    return out
  }
  readonly property var targets: {
    if (!ready) return []
    var src = pathService.targets || []
    if (!savedTargets) return src
    var keep = Object.create(null)
    for (var i = 0; i < savedTargets.length; i++) keep[savedTargets[i].id] = true
    var out = [], have = Object.create(null)
    for (var j = 0; j < src.length; j++)
      if (keep[src[j].id]) { out.push(src[j]); have[src[j].id] = true }
    for (var k = 0; k < savedTargets.length; k++) {
      var st = savedTargets[k]
      if (have[st.id]) continue
      out.push({ id: st.id, name: st.cfg.name || st.cfg.host, host: st.cfg.host,
                 protocol: st.cfg.protocol || "icmp", port: st.cfg.port || null,
                 state: "unknown", raw_state: "unknown", pending: true,
                 notYetMonitored: true, endpoint: {}, hops: [], history: [],
                 previous: null, route: {} })
    }
    return out
  }
  // List order: measured incidents first (down, crit, warn), then the
  // configured order. The bar keeps config order nowhere — it shows one
  // glyph — so only the list reorders.
  readonly property var displayTargets: {
    var rows = []
    for (var i = 0; i < targets.length; i++)
      rows.push({ t: targets[i], i: i,
                  r: PwStates.isIncident(targets[i].state)
                    ? PwStates.rank(targets[i].state) : 0 })
    rows.sort(function(a, b) { return b.r - a.r || a.i - b.i })
    var out = []
    for (var j = 0; j < rows.length; j++) out.push(rows[j].t)
    return out
  }

  readonly property color ink: Color.popups.text
  readonly property color muted: Color.muted

  // Presentation tokens: `muted` alone is too faint over wallpaper
  // for anything that matters. Secondary carries metrics, IPs, navigation and actions;
  // tertiary is for section labels and footnotes only. Hairline is the
  // one divider/border weight.
  readonly property color secondary: Qt.rgba(ink.r, ink.g, ink.b, 0.74)
  readonly property color tertiary: Qt.rgba(ink.r, ink.g, ink.b, 0.56)
  readonly property color hairline: Qt.rgba(ink.r, ink.g, ink.b, 0.12)
  readonly property color hairlineStrong: Qt.rgba(ink.r, ink.g, ink.b, 0.16)

  // ---- page state -------------------------------------------------------
  property string page: "list" // list | detail | settings | targetEdit
  property string selectedTargetId: ""
  property int listIndex: 0
  // Keyboard selection follows the target, not the row position, so a
  // reorder between cycles never moves it to a different path.
  property string listId: ""
  property bool inputActive: false
  property string confirmingRemoveId: ""
  property var editTarget: null
  property bool editingNew: false
  // Where the editor returns: a first path added from the
  // empty list goes back to the list, where it shows as pending.
  property string editReturnPage: "settings"
  property bool editAdvanced: false
  readonly property int configuredCount: ready && pathService.configLoaded
    && pathService.config && Array.isArray(pathService.config.targets)
    ? pathService.config.targets.length : -1
  property string hostError: ""

  function openTargetEdit(id) {
    ensureDraft()
    if (draftConfig === null) return
    editReturnPage = page === "list" ? "list" : "settings"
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
      editTarget = found ? clone(found)
        : { "id": id, "name": "", "host": "", "enabled": true }
    }
    // Open when the path already overrides thresholds; closing the
    // disclosure keeps the values.
    editAdvanced = !!(editTarget && editTarget.thresholds)
    page = "targetEdit"
  }

  readonly property Item activeColumn: page === "detail" ? detailPage
    : page === "settings" ? settingsPage
    : page === "targetEdit" ? targetEditPage : listPage

  function showList() { page = "list" }
  function showDetail(id) {
    if (id !== selectedTargetId) {
      detailPage.flashTtl = null
      detailPage.openRuns = {}
      detailPage.openHops = {}
      detailPage.tracingOpen = false
    }
    selectedTargetId = id
    page = "detail"
    detailScroll.scrollToTop()
  }
  function showSettings() {
    ensureDraft()
    page = "settings"
    settingsScroll.scrollToTop()
  }
  function goBack() {
    if (page === "targetEdit") page = editReturnPage
    else if (page === "settings" || page === "detail") page = "list"
    else root.backToHost()
  }

  function backToHost() {
    var host = root.hostWidget
    root.close()
    if (host && host.controller && typeof host.controller.show === "function") {
      host.controller.show()
    } else if (host && typeof host.open === "function") {
      host.open()
    }
  }

  // ---- config draft -----------------------------------------------------
  property var draftConfig: null
  property bool draftDirty: false
  property bool saveError: false
  property int saveRetries: 0
  // Save acknowledgement follows the write itself; whether
  // the daemon has picked the change up is reported separately.
  property bool justSaved: false
  property int savedVersion: -1
  property var pendingSaveDraft: null
  property string exportNote: ""
  property int versionAtDraft: -1

  function clone(o) { return o ? JSON.parse(JSON.stringify(o)) : {} }

  function defaultConfig() {
    return {
      "version": 1, "cycle_seconds": 60, "ping_count": 10,
      "ping_timeout_s": 2, "tracepath_every_cycles": 5, "max_ttl": 30,
      "history_cycles": 120,
      "thresholds": {
        "segment_warn_ms": 25, "segment_crit_ms": 100,
        "loss_warn_pct": 5, "loss_crit_pct": 10,
        "endpoint_warn_ms": 100, "endpoint_crit_ms": 250
      },
      "targets": [],
      "listMetrics": {
        "endpointMs": true, "endpointLoss": true,
        "worstHop": true, "since": false
      },
      "bar": { "showWorstMs": false }
    }
  }

  function daemonVersion() {
    var d = pathService ? pathService.daemonInfo : null
    return d && d.config_version !== undefined ? d.config_version : -1
  }

  function ensureDraft() {
    // The draft exists only once the real config has loaded: drafting
    // from built-in defaults and autosaving them
    // would wipe the user's paths if a setting changed before the load
    // finished — or ever, when the config file fails to parse.
    if (draftConfig === null && pathService && pathService.configLoaded) {
      draftConfig = normalizeConfig(clone(pathService.config))
      draftDirty = false
      versionAtDraft = daemonVersion()
    }
  }

  // The daemon tolerates a partial config (it merges defaults
  // internally), but Settings dereferences thresholds and scalars
  // directly — a daemon-valid {"targets":[]} left steppers blank and
  // their handlers throwing. Fill any
  // missing piece from the built-in defaults before drafting.
  function normalizeConfig(cfg) {
    var d = defaultConfig()
    // An array root is not a config: typeof [] is "object", so
    // without the isArray check the defaults would attach as array
    // properties that JSON serialization drops. Treat it as
    // missing, like the daemon.
    if (!cfg || typeof cfg !== "object" || Array.isArray(cfg)) {
      // No readable config at all: the daemon falls back to its
      // built-in defaults, which include the four default targets —
      // mirror them here too.
      d.targets = defaultTargets()
      return d
    }
    for (var k in d) {
      // "targets" is deliberately NOT filled by this generic loop:
      // the defaults carry targets: [] (an explicit empty list is
      // the user's intent), so filling an ABSENT key from them would
      // make it an array before the dedicated branch below can tell
      // absent from explicit, and a Settings save on a minimal config
      // would wipe every path.
      if (k === "thresholds" || k === "listMetrics" || k === "bar"
          || k === "targets")
        continue
      if (cfg[k] === undefined) cfg[k] = d[k]
    }
    var subs = ["thresholds", "listMetrics", "bar"]
    for (var s = 0; s < subs.length; s++) {
      var key = subs[s]
      // Arrays are rejected for these object-valued sections:
      // typeof [] is "object", so an array section would pass, take
      // defaults and user edits as NAMED properties, and lose all of
      // them at the JSON.stringify on save.
      if (!cfg[key] || typeof cfg[key] !== "object"
          || Array.isArray(cfg[key])) cfg[key] = {}
      for (var sk in d[key])
        if (cfg[key][sk] === undefined) cfg[key][sk] = d[key][sk]
    }
    if (!Array.isArray(cfg.targets)) {
        // Absent targets mean the daemon's built-in defaults are in
        // effect — mirror them exactly (daemon normalize_config).
        // An explicit array, even an empty one (the user deleted
        // every path), is intent and is preserved as-is. Collapsing
        // "absent" into [] would make any Settings save silently
        // wipe all monitoring.
        cfg.targets = defaultTargets()
    }
    // Stamp every target with the id the daemon will use (see
    // daemonTargetIds): Settings edits match rows by id, so a
    // draft carrying missing or empty ids cannot be edited
    // reliably. Idempotent — a target whose stored id already is
    // its daemon id keeps it byte-for-byte.
    var ids = daemonTargetIds(cfg.targets)
    var keptTargets = []
    for (var ti = 0; ti < cfg.targets.length; ti++) {
      var row = cfg.targets[ti]
      // The draft's working set is the daemon's kept set:
      // entries the daemon skips (derived id "") are
      // dropped here, once, so every consumer below — rendering,
      // Edit lookup, remove, the enable toggle, saving — sees
      // only monitored targets with their daemon ids. Skipped rows
      // must not stay in the draft: a null row would break the
      // Edit lookup and the remove sweep, and a skipped row sharing
      // a monitored target's id would be edited and removed with it.
      // No save can preserve skipped entries anyway: the daemon's
      // --apply-config writes normalize_config's output, which
      // already drops them.
      if (row && typeof row === "object" && ids[ti]) {
        row.id = ids[ti]
        keptTargets.push(row)
      }
    }
    cfg.targets = keptTargets
    return cfg
  }

  // The daemon's built-in target set (daemon normalize_config):
  // what is in effect when the config omits "targets" entirely.
  function defaultTargets() {
    return [
      { "id": "gateway", "name": "Gateway", "host": "auto", "enabled": true },
      { "id": "cloudflare", "name": "Cloudflare", "host": "1.1.1.1", "enabled": true },
      { "id": "google", "name": "Google DNS", "host": "8.8.8.8", "enabled": true },
      { "id": "quad9", "name": "Quad9", "host": "9.9.9.9", "enabled": true }
    ]
  }

  // The daemon generates a target id for every config entry that
  // lacks one — slugify of id, else name, else host, deduped with
  // -2, -3… (daemon normalize_config) — and uses it as the target's
  // identity in every snapshot, but never writes it back to the
  // config file. The panel derives the SAME ids for its draft, so
  // Edit, save and per-target threshold overrides always address
  // the right target, id-less or not.
  function slugifyId(text, fallback) {
    var s = String(text === undefined || text === null ? "" : text)
      .toLowerCase().replace(/[^a-z0-9]+/g, "-")
      .replace(/^-+|-+$/g, "")
    return s || fallback
  }

  function daemonTargetIds(list) {
    // Prototype-free dictionary: with a plain {} the inherited
    // `constructor` property would make a target named
    // "constructor" look already taken and derive a different id
    // from the daemon's.
    var seen = Object.create(null)
    var out = []
    for (var i = 0; i < list.length; i++) {
      // Mirror the daemon's filtering BEFORE deriving:
      // it considers only the first 10 raw entries and skips
      // non-object or hostless ones, then slugifies with the RAW
      // index as fallback. Deriving ids for skipped entries would
      // consume dedupe slots the daemon never uses (a second "Dup"
      // would become "dup-2" here but stay "dup" in the daemon),
      // and entries past the daemon's cap would get identities it
      // never knows. Skipped entries get "":
      // no snapshot carries that id, so lookups never match them.
      var t = list[i]
      if (i >= 10 || !t || typeof t !== "object" || !t.host) {
        out.push("")
        continue
      }
      var tid = slugifyId(t.id || t.name || t.host, "t" + i)
      var base = tid
      var suffix = 2
      while (seen[tid]) { tid = base + "-" + suffix; suffix++ }
      seen[tid] = true
      out.push(tid)
    }
    return out
  }

  // The verdict box's context line: the ruler the daemon judged
  // the incident by — or nothing, when no numeric ruler judged
  // it. Extracted from the binding so the shipped
  // function is the tested function.
  function incidentCaption(t) {
    if (!t) return ""
    if (t.worst_hop) {
      // Context matches the incident kind: the daemon tags worst_hop.kind; older
      // snapshots fall back structurally (no ttl = the
      // endpoint itself was the incident).
      var wh = t.worst_hop
      // The ruler must be the one the daemon judged
      // by: the snapshot's stamped thresholds when it
      // carries them, live config otherwise.
      var th = t.thresholds_used
        || (pathService && pathService.configLoaded
            && pathService.config.thresholds) || {}
      var kind = wh.kind || (wh.ttl === null
        || wh.ttl === undefined ? "endpoint" : "segment")
      // An endpoint incident the daemon says was
      // determined by LOSS is judged by the loss ruler,
      // not the RTT ruler.
      // Snapshots without the metric field fall back
      // to the reason the daemon published.
      var metric = wh.metric || ""
      var lossDriven = metric === "loss"
        || (metric === "" && wh.reason
            && wh.reason.indexOf("loss ") === 0)
      if (kind === "forward_loss"
          || (kind === "endpoint" && lossDriven))
        return "Loss thresholds — warn ≥ "
          + Math.round(th.loss_warn_pct !== undefined
              ? th.loss_warn_pct : 5)
          + "% · crit ≥ "
          + Math.round(th.loss_crit_pct !== undefined
              ? th.loss_crit_pct : 10) + "%"
      if (kind === "endpoint") {
        // TCP availability outcomes and unmeasured incidents are
        // judged by NO numeric ruler (a refusal, a no-reply, an
        // unreachable, a partial-reply warn, a missing gateway, a
        // probe error), so showing the RTT ruler would blame
        // latency. The incident's reason already headlines the
        // verdict box; this line is context only.
        if (metric === "none")
          return ""
        if (metric === "tcp") {
          // Which TCP criterion determined severity is a
          // structured daemon field (tcp_basis):
          // latency-determined verdicts keep the RTT ruler.
          // The reason text alone can't tell: a slow+partial
          // outcome names the replies while the latency made
          // the verdict. Snapshots without the
          // field fall back to the slow-handshake reason
          // form.
          var basis = wh.tcp_basis || ""
          var latDetermined = basis === "latency"
            || basis === "latency+replies"
            || (basis === "" && wh.reason
                && wh.reason.indexOf(" slow ") >= 0)
          if (!latDetermined)
            return ""
        }
        // Effective thresholds via the one helper that
        // knows the override schema (warn_ms/crit_ms in
        // the target's config entry), so overrides are
        // read with their own key names, never the global
        // ones.
        var eth = root.effectiveThresholds(t)
        return "Endpoint thresholds — warn ≥ "
          + Math.round(eth.warn) + " ms · crit ≥ "
          + Math.round(eth.crit) + " ms"
      }
      return "Segment thresholds — warn ≥ "
        + Math.round(th.segment_warn_ms !== undefined
            ? th.segment_warn_ms : 25)
        + " ms · crit ≥ "
        + Math.round(th.segment_crit_ms !== undefined
            ? th.segment_crit_ms : 100) + " ms"
    }
    if (t.state === "down" && t.endpoint && t.endpoint.error)
      return t.endpoint.error
    return ""
  }

  function setDraft(d) {
    draftConfig = d
    draftDirty = true
    justSaved = false
    saveRetries = 0
    commitTimer.restart()
  }

  // The config file in the user's editor (xdg-open), argv-safe.
  function openConfigFile() {
    if (pathService && pathService.configPath)
      Util.execArgv(["xdg-open", pathService.configPath])
  }

  function addFirstPath() {
    ensureDraft()
    if (draftConfig) openTargetEdit("")
  }

  function retrySave() {
    saveRetries = 0
    saveError = false
    commitConfig()
  }

  function saveStatusText() {
    if (saveError)
      return saveRetries >= 3 ? "Couldn't save" : "Save failed \u2014 retrying\u2026"
    if (draftDirty) return "Saving\u2026"
    if (justSaved)
      return daemonVersion() > savedVersion ? "\u2713 Saved \u00b7 applied"
        : "\u2713 Saved \u00b7 applies next cycle"
    return ""
  }

  function commitConfig() {
    if (!pathService || draftConfig === null || !pathService.configLoaded)
      return
    // The draft stays dirty until the save process reports success
    // (onConfigSaveFinished) — clearing it here, at start, made a
    // failed write indistinguishable from a saved one.
    if (pathService.saveConfig(draftConfig)) pendingSaveDraft = draftConfig
    else commitTimer.restart()
  }

  Timer {
    id: commitTimer
    interval: 300
    onTriggered: root.commitConfig()
  }

  // Leaving the editor flushes a pending save immediately instead of
  // trusting the debounce timer to win the race.
  // Keyboard position survives a round trip: leaving a page
  // remembers its focused control; coming back restores it, so Back
  // never restarts Tab navigation at the page header.
  property string prevPage: "list"
  property var pageFocus: ({})
  onPageChanged: {
    var m = clone(pageFocus)
    m[prevPage] = focusIdx >= 0 ? { key: focusKey, idx: focusIdx } : null
    pageFocus = m
    prevPage = page
    clearFocus()
    var back = pageFocus[page]
    if (back) {
      // The key when the control has one, its position otherwise.
      focusKey = back.key || ""
      focusIdx = back.idx
      Qt.callLater(function() {
        root.applyFocus()
        if (root.focusItem) root.ensureFocusVisible(root.focusItem)
      })
    }
    if (page !== "settings" && page !== "targetEdit" && draftDirty)
      commitConfig()
  }

  // ---- keyboard focus ---------------------------------------------------
  // Tab walks every visible PwFocus on the page in layout order. Focus is
  // remembered by the ring's focusKey (falling back to position), and is
  // re-resolved whenever the tree may have changed: delegates rebuild
  // every cycle and on every draft edit.
  property int focusIdx: -1
  property string focusKey: ""
  property var focusItem: null

  function collectFocusables(item, out) {
    if (!item || item.visible === false || item.enabled === false) return
    if (item.pwFocusable === true) out.push(item)
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) collectFocusables(kids[i], out)
  }

  function focusables() {
    var list = []
    collectFocusables(activeColumn, list)
    return list
  }

  function applyFocus() {
    if (focusItem) focusItem.kbFocused = false
    focusItem = null
    if (focusIdx < 0) return
    var list = focusables()
    var at = -1
    if (focusKey !== "")
      for (var i = 0; i < list.length; i++)
        if (list[i].focusKey === focusKey) { at = i; break }
    if (at < 0) at = Math.min(focusIdx, list.length - 1)
    focusIdx = at
    focusItem = at >= 0 ? list[at] : null
    focusKey = focusItem ? focusItem.focusKey : ""
    if (focusItem) focusItem.kbFocused = true
  }

  function refreshFocus() { if (focusIdx >= 0) Qt.callLater(applyFocus) }

  function moveFocus(dir) {
    applyFocus()
    var n = focusables().length
    if (n === 0) return
    keyNav = false
    focusIdx = focusIdx < 0 ? (dir > 0 ? 0 : n - 1)
      : (focusIdx + dir + n) % n
    focusKey = ""
    applyFocus()
    if (focusItem) ensureFocusVisible(focusItem)
  }

  // Put keyboard focus on a known control, if keyboard focus is in use.
  function focusOn(key) {
    if (focusIdx < 0) return
    focusKey = key
    Qt.callLater(applyFocus)
  }

  function clearFocus() {
    if (focusItem) focusItem.kbFocused = false
    focusItem = null
    focusIdx = -1
    focusKey = ""
  }

  function ensureFocusVisible(item) {
    var views = [listScroll, detailScroll,
                 settingsScroll, editScroll]
    for (var i = 0; i < views.length; i++) views[i].ensureVisible(item)
  }

  onDraftConfigChanged: refreshFocus()
  onConfirmingRemoveIdChanged: refreshFocus()
  onEditTargetChanged: refreshFocus()

  function activeScroll() {
    return page === "detail" ? detailScroll
      : page === "settings" ? settingsScroll
      : page === "targetEdit" ? editScroll : listScroll
  }

  // A field focused by mouse becomes the keyboard position too, so Tab
  // from it moves to its neighbour.
  function focusField(key) {
    focusKey = key
    if (focusIdx < 0) focusIdx = 0
    applyFocus()
  }

  function releaseInput(direction) {
    inputActive = false
    keyCatcher.forceActiveFocus()
    if (direction) moveFocus(direction)
  }

  // External config changes re-sync the draft when the user isn't editing.
  Connections {
    target: root.pathService
    function onConfigLoadedChanged() {
      // applyConfig assigns config (firing onConfigChanged) BEFORE
      // configLoaded flips true, and ensureDraft rightly refuses to
      // clone before load — so the draft is (re)attempted here too,
      // or Settings opened during the first read stays locked on
      // "Loading configuration…".
      if (root.pathService.configLoaded && root.draftConfig === null)
        root.ensureDraft()
    }
    function onConfigChanged() {
      if (root.draftConfig === null) root.ensureDraft()
      if (root.page !== "settings" && root.page !== "targetEdit") {
        // A dirty draft survives navigation until it has actually
        // saved, even when the user leaves Settings inside the
        // debounce window.
        if (!root.draftDirty) root.draftConfig = null
      } else if (!root.draftDirty && root.draftConfig !== null) {
        root.draftConfig = root.normalizeConfig(
          root.clone(root.pathService.config))
        root.versionAtDraft = root.daemonVersion()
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
          root.commitTimer.restart()
        }
      } else {
        root.saveError = true
        root.pendingSaveDraft = null
        if (root.saveRetries < 3) {
          root.saveRetries++
          root.commitTimer.restart()
        }
      }
    }
    function onExportFinished(ok, path) {
      root.exportNote = ok
        ? "Incident report saved: " + path
        : "Export failed — is the daemon running?"
    }
    function onTargetsChanged() {
      if (root.focusIdx >= 0) Qt.callLater(root.applyFocus)
      // Detail falls back to List when its target disappears.
      if (root.page === "detail" && root.ready
          && !root.targetById(root.selectedTargetId))
        root.page = "list"
    }
  }

  // ---- helpers ----------------------------------------------------------
  // Colorblind-safe palette; shape/word redundancy everywhere.
  function stateColor(state) { return PwStates.color(state) }
  // Light themes have dark ink; state-coloured WORDS darken there.
  readonly property bool lightTheme: (0.2126 * ink.r + 0.7152 * ink.g
    + 0.0722 * ink.b) < 0.5
  function stateText(state) {
    return lightTheme ? PwStates.textOnLight(state) : PwStates.color(state)
  }

  // stateColor() returns a string, and a string's .r/.g/.b are not
  // numbers: Qt.rgba(stateColor(s).r, ...) silently yields BLACK at
  // the requested alpha (probe-verified 2026-10-15 — the defect
  // behind black diagram links in early versions). Any tint of a
  // state color goes through here, converting via Qt.color() first.
  function stateColorA(state, alpha) {
    var c = Qt.color(stateColor(state))
    return Qt.rgba(c.r, c.g, c.b, alpha)
  }

  function stateWord(state) { return PwStates.word(state) }

  function targetById(id) {
    for (var i = 0; i < targets.length; i++)
      if (targets[i].id === id) return targets[i]
    return null
  }

  function selectedTarget() { return targetById(selectedTargetId) }

  function metricOn(key) {
    var lm = pathService && pathService.config
      ? pathService.config.listMetrics : null
    if (!lm || lm[key] === undefined) return key !== "since"
    return lm[key] === true
  }

  function fmtMs(v) {
    return v === null || v === undefined ? "—" : Math.round(v) + " ms"
  }

  function fmtPct(v) {
    return v === null || v === undefined ? "—" : Math.round(v) + "%"
  }

  function hhmm(iso) { return iso ? String(iso).slice(11, 16) : "" }
  function hhmmss(iso) { return iso ? String(iso).slice(11, 19) : "" }

  function durationText(sinceIso) {
    if (!sinceIso || !pathService || !pathService.updatedAt) return ""
    var a = Date.parse(sinceIso), b = Date.parse(pathService.updatedAt)
    if (isNaN(a) || isNaN(b) || b < a) return ""
    var s = Math.floor((b - a) / 1000)
    if (s < 90) return s + "s"
    var m = Math.floor(s / 60)
    if (m < 90) return m + "m"
    var h = Math.floor(m / 60)
    return h + "h " + (m % 60) + "m"
  }

  function effectiveThresholds(t) {
    // A snapshot target carries the thresholds its classification
    // actually used: render from those, never from
    // a config saved after the fact — the live values contradicted
    // the still-current verdict for up to a full cycle after every
    // threshold edit.
    if (t && t.thresholds_used) {
      var tu = t.thresholds_used
      return {
        warn: tu.endpoint_warn_ms !== undefined
          ? tu.endpoint_warn_ms : 100,
        crit: tu.endpoint_crit_ms !== undefined
          ? tu.endpoint_crit_ms : 250
      }
    }
    var g = (pathService && pathService.configLoaded
      && pathService.config.thresholds) || {
        "segment_warn_ms": 25, "segment_crit_ms": 100,
        "loss_warn_pct": 5, "loss_crit_pct": 10,
        "endpoint_warn_ms": 100, "endpoint_crit_ms": 250
      }
    var o = t && t.thresholds ? t.thresholds : null
    // Per-target endpoint overrides live in CONFIG, matched by the
    // id the DAEMON uses for the row — the stored id may be missing
    // or "" while the snapshot id is the generated slug.
    if (t && pathService && pathService.configLoaded
        && pathService.config.targets) {
      var list = pathService.config.targets
      var ids = daemonTargetIds(list)
      for (var i = 0; i < list.length; i++)
        if (ids[i] === t.id && list[i].thresholds) o = list[i].thresholds
    }
    return {
      warn: o && o.warn_ms !== undefined ? o.warn_ms : (g.endpoint_warn_ms || 100),
      crit: o && o.crit_ms !== undefined ? o.crit_ms : (g.endpoint_crit_ms || 250)
    }
  }

  function validHost(h) {
    if (!h) return false
    var v = String(h).trim()
    if (v === "auto") return true
    // Never an option-like host: the daemon drops those.
    return v.length > 0 && v.length <= 253 && v.charAt(0) !== "-"
      && /^[A-Za-z0-9._:\-]+$/.test(v)
  }

  function setEditField(key, value) {
    var e = clone(editTarget || {})
    e[key] = value
    editTarget = e
  }

  // The history window is 60 cycles of wall time ending at the latest
  // snapshot; samples are placed by their timestamps, so restored
  // samples from before a shutdown fall outside it instead of posing
  // as recent.
  function histWindowMs() {
    var cyc = pathService && pathService.daemonInfo
      && pathService.daemonInfo.cycle_seconds
      ? pathService.daemonInfo.cycle_seconds : 60
    return 60 * cyc * 1000
  }

  function histEndMs() {
    return pathService ? Date.parse(pathService.updatedAt) : NaN
  }

  function detailHist() {
    var t = selectedTarget()
    if (!t || !t.history) return []
    var end = histEndMs(), win = histWindowMs()
    if (isNaN(end)) return t.history.slice(-60)
    var out = []
    for (var i = 0; i < t.history.length; i++) {
      var at = Date.parse(t.history[i].t)
      if (!isNaN(at) && at <= end + 5000 && end - at <= win)
        out.push(t.history[i])
    }
    return out
  }

  function detailEvents() {
    var evs = pathService && pathService.snapshot
      ? (pathService.snapshot.events || []) : []
    // Consecutive route updates fold into one row before the limit
    // applies: ECMP churn logged a "route changed" every
    // cycle and pushed every state transition off the list.
    var out = []
    for (var i = 0; i < evs.length; i++) {
      var e = evs[i]
      if (e.target !== selectedTargetId) continue
      var last = out.length ? out[out.length - 1] : null
      if (e.kind === "route_change" && last && last.kind === "route_change") {
        last.runs.push(e)
        continue
      }
      if (out.length >= 8) break
      out.push({ at: e.at, kind: e.kind, detail: e.detail,
                 target: e.target, runs: [e] })
    }
    return out
  }

  function disabledCount() {
    if (!pathService || !pathService.configLoaded
        || !pathService.config.targets) return 0
    var n = 0
    var list = pathService.config.targets
    for (var i = 0; i < list.length; i++)
      if (list[i].enabled === false) n++
    return n
  }

  function segSpan(hops, ttl) {
    // Silent hops between this hop and the previous responding hop.
    // A segment delta spanning them is an estimate across an
    // unobserved stretch; the hop table marks it with *.
    if (!hops) return 0
    var prev = 0
    for (var i = 0; i < hops.length; i++) {
      if (hops[i].ttl === ttl) return Math.max(0, ttl - prev - 1)
      if (hops[i].responded) prev = hops[i].ttl
    }
    return 0
  }

  function anySegSpan(t) {
    if (!t || !t.hops) return false
    for (var i = 0; i < t.hops.length; i++)
      if (t.hops[i].responded && segSpan(t.hops, t.hops[i].ttl) > 0)
        return true
    return false
  }

  function fallbackReasonText(reason) {
    // Daemon engine_fallback reason codes -> human words.
    if (!reason) return "unknown error"
    if (reason === "privilege_error") return "no raw-probe permission"
    if (reason === "timeout") return "Trippy report timed out"
    if (reason === "invalid_json") return "unreadable Trippy output"
    if (reason === "empty_output" || reason === "empty_report")
      return "Trippy returned nothing"
    if (reason === "silent_report")
      return "Trippy heard no replies"
    if (reason === "spawn_error") return "Trippy could not start"
    if (reason.indexOf("exit_") === 0) return "Trippy exited with an error"
    return reason
  }

  // ---- presentation -----------------------------------------------------
  // Keyboard selection is drawn only after a key press; pointer
  // movement hands the list back to the mouse.
  property bool keyNav: false

  // Compact layout below 440 px of usable content width:
  // stacked list rows, stacked detail numbers, a vertical path
  // diagram, two-line hop rows. Usable width is the card's content
  // area after the shell fits it to the screen, not the width asked
  // for — a crowded bar moves the card, a narrow screen shrinks it.
  readonly property bool compact: zoom.width > 0 && zoom.width < 440
  // Dev-only card width (Service.qml) for reviewing compact layouts.
  readonly property real devWidth: pathService && pathService.devWidth
    ? pathService.devWidth : 0

  // Hop table column widths. Compact narrows the numbers' line so it
  // fits 320 px usable beside its indent.
  readonly property var hopCols: compact
    ? { ind: 20, rtt: 48, seg: 52, loss: 92, state: 64 }
    : { ind: 0, rtt: 56, seg: 60, loss: 100, state: 66 }

  // Compact list rows trade the endpoint/loss columns for one labelled
  // line, honoring the same metric visibility settings.
  function compactMetrics(t) {
    if (pathStatus(t).word === "measuring") {
      t = previousTarget(t)
      if (!t) return ""
    }
    var parts = []
    var tcp = isTcp(t)
    if (metricOn("endpointMs")) parts.push((tcp ? "TCP " : "ping ") + endpointCell(t))
    if (metricOn("endpointLoss")) {
      var l = lossCell(t)
      if (l !== "") parts.push((tcp ? "failed " : "loss ") + l)
    }
    return parts.join(" \u00b7 ")
  }

  // Content height the panel may use on this screen. Pages keep their
  // header fixed and give the rest to a PwScroll viewport.
  readonly property real maxBodyH: {
    var avail = panel.availableCardHeight > 0
      ? panel.availableCardHeight - panel.verticalContentInset : 760
    if (pathService && pathService.devHeight > 0)
      avail = Math.min(avail, pathService.devHeight)
    // Design units: the content is laid out at base size and scaled
    // by the shell's font scale.
    return Math.max(240, Math.min(avail / zoom.k, 900))
  }

  function isTcp(t) {
    return !!t && (t.protocol === "tcp" || !!(t.endpoint && t.endpoint.tcp))
  }

  function tcpPort(t) {
    if (!t) return ""
    if (t.port) return t.port
    return t.endpoint && t.endpoint.tcp ? t.endpoint.tcp.port : ""
  }

  function tcpWord(status) {
    switch (status) {
    case "open": return "open"
    case "refused": return "refused"
    case "timeout": return "no reply"
    case "unreachable": return "unreachable"
    case "unresolved": return "DNS failed"
    default: return status || "—"
    }
  }

  function endpointLoss(ep) {
    if (!ep) return null
    return ep.loss_window_pct !== null && ep.loss_window_pct !== undefined
      ? ep.loss_window_pct : ep.loss_pct
  }

  // Where and what, in a few words: "hop 5 · segment 112 ms",
  // "tcp/443 slow 149 ms".
  // Daemon reason text in the panel's words: per-hop loss is
  // probe loss, RTT and TCP are capitalised. Raw text stays available
  // in expanded events and exports.
  function displayReason(r) {
    return String(r || "").replace(/^forward loss/, "probe loss")
      .replace(/\brtt\b/g, "RTT").replace(/\btcp\//g, "TCP/")
  }

  function diagnosis(t) {
    var wh = t ? t.worst_hop : null
    if (!wh || !wh.reason) return ""
    // Per-hop loss is probe loss, in the verdict's words.
    var why = displayReason(wh.reason)
    if (wh.ttl !== null && wh.ttl !== undefined)
      return "hop " + wh.ttl + " · " + why
    return why
  }

  // One status per path for List rows, the summary and Detail. The
  // daemon's combined state stays conservative (an untraced route
  // outranks a healthy endpoint); this separates the reasons a path is
  // not simply healthy so the panel can say which one applies.
  function pathStatus(t) {
    if (!t) return { glyph: "unknown", kind: "none", word: "", line: "" }
    var s = t.state
    if (PwStates.isIncident(s))
      return { glyph: s, kind: "incident", word: stateWord(s),
               line: metricOn("worstHop") ? diagnosis(t) : "" }
    if (s === "ok")
      return { glyph: "ok", kind: "ok", word: "healthy", line: "" }
    // Cycle 0 is the daemon's placeholder before its first probe.
    // Warm-up placeholders say so; snapshots without the
    // flag only have cycle 0. A path measured during the first cycle
    // falls through to its real status.
    var snap0 = pathService && pathService.snapshot
    if (t.pending || (snap0 && !snap0.progress && snap0.cycle === 0))
      return { glyph: "unknown", kind: "recheck", word: "measuring",
               line: "" }
    if (t.recheck)
      return { glyph: "unknown", kind: "recheck", word: "rechecking",
               line: "Rechecking after a pause" }
    // Measured, waiting on a second sample: the endpoint is sampled
    // every cycle, the route only when a trace runs.
    if (t.raw_state && t.raw_state !== "unknown")
      return { glyph: "unknown", kind: "recheck", word: "confirming",
               line: t.endpoint_state === "unknown"
                 ? "Confirming measurements" : "Confirming route on next trace" }
    if (t.endpoint_state === "ok" && t.route_status
        && t.route_status !== "fresh")
      return { glyph: "unknown", kind: "unavailable",
               word: "route unavailable",
               line: "Endpoint responding · route unavailable" }
    var wh = t.worst_hop
    return { glyph: "unknown", kind: "unavailable", word: "no data",
             line: wh && wh.reason ? "No measurement · " + wh.reason
               : "No measurement yet" }
  }

  // Startup: one notice for the whole list instead of the
  // same sentence on every row. null once measurements are live.
  function startupInfo() {
    if (!ready || !pathService || !pathService.snapshot
        || pathService.snapshot.cycle !== 0 || pathService.stale) return null
    var p = pathService.snapshot.progress
      || { done: 0, total: targets.length }
    var cyc = pathService.daemonInfo.cycle_seconds || 60
    var age = pathService.startupAgeSec
    return {
      done: p.done, total: p.total,
      slow: age > 2 * cyc + 30,
      title: age > 2 * cyc + 30 ? "Measurements are taking longer than usual"
        : "Starting measurements",
      line: p.done + " of " + p.total + " paths measured \u00b7 "
        + (age > 2 * cyc + 30
           ? "a slow trace can hold a path back; results publish as each path finishes."
           : "results publish as each path finishes.")
    }
  }

  // A path still in its first cycle shows what it measured last
  // time, dated and never as live.
  function previousLine(t) {
    if (t && t.notYetMonitored) return "Starts on the next cycle"
    var pv = t ? t.previous : null
    if (!pv || !pv.at) return ""
    return "Last measured " + hhmm(pv.at)
      + (pv.state && pv.state !== "unknown" ? " \u00b7 " + stateWord(pv.state) : "")
  }

  function previousTarget(t) {
    var pv = t ? t.previous : null
    return pv ? { protocol: t.protocol, port: t.port, state: pv.state,
                  endpoint: pv.endpoint || {} } : null
  }

  function rowLine(t, ps) {
    if (ps.word === "measuring") return previousLine(t)
    var parts = []
    if (ps.kind === "incident") parts.push(ps.word)
    if (ps.line) parts.push(ps.line)
    if (ps.kind === "incident" && metricOn("since")) {
      var d = durationText(t.state_since)
      if (d) parts.push(d)
    }
    return parts.join(" · ")
  }

  function summaryText() {
    if (!ready) return ""
    if (pathService && pathService.stale) return "daemon not reporting"
    if (targets.length === 0)
      return configuredCount === 0 ? "no paths yet" : "all paths off"
    var down = 0, critical = 0, degraded = 0, recheck = 0, confirming = 0
    var unavailable = 0, measuring = 0
    for (var i = 0; i < targets.length; i++) {
      var ps = pathStatus(targets[i])
      // Counts use the same severity words as the rows and detail:
      // "1 degraded" over a "critical" row read as a
      // disagreement.
      if (targets[i].state === "down") down++
      else if (ps.kind === "incident" && targets[i].state === "crit")
        critical++
      else if (ps.kind === "incident") degraded++
      else if (ps.word === "confirming") confirming++
      else if (ps.word === "measuring") measuring++
      else if (ps.kind === "recheck") recheck++
      else if (ps.kind === "unavailable") unavailable++
    }
    // Measured incidents first, then evidence gaps.
    var parts = []
    if (down) parts.push(down + " down")
    if (critical) parts.push(critical + " critical")
    if (degraded) parts.push(degraded + " degraded")
    if (recheck) parts.push(recheck + " rechecking")
    if (confirming) parts.push(confirming + " confirming")
    if (measuring) parts.push(measuring + " measuring")
    if (unavailable) parts.push(unavailable + " unavailable")
    return parts.length ? parts.join(" · ") : "all healthy"
  }

  // List cells are protocol-aware: a TCP path reports its handshake and
  // failed connection attempts, never the ICMP loss its host may ignore.
  function endpointCell(t) {
    var ep = t.endpoint || {}
    if (isTcp(t)) {
      if (!ep.tcp) return "—"
      return ep.tcp.status === "open" ? fmtMs(ep.tcp.connect_ms)
        : tcpWord(ep.tcp.status)
    }
    if (t.state === "down") return "—"
    return fmtMs(ep.rtt_avg_ms)
  }

  // The list's loss column: TCP rows count failed connection
  // attempts and say so, so "0%" beside a probe-loss
  // incident never reads as a contradiction.
  function listLossCell(t) {
    var l = lossCell(t)
    return isTcp(t) && l !== "" && l !== "\u2014" ? l + " fail" : l
  }

  // What the endpoint itself measured, in words, for the verdict
  // beside a per-hop probe-loss finding.
  function endpointEvidence(t) {
    var ep = t && t.endpoint ? t.endpoint : {}
    var parts = []
    if (isTcp(t) && ep.tcp && ep.tcp.attempts)
      parts.push("TCP connections succeeded " + (ep.tcp.ok_count || 0)
        + "/" + ep.tcp.attempts + ".")
    var l = endpointLoss(ep)
    if (l !== null && l !== undefined && !isNaN(l))
      parts.push(l >= 100 ? "ICMP probes to the endpoint got no replies."
        : "Endpoint ping loss " + fmtPct(l) + ".")
    return parts.join(" ")
  }

  function lossCell(t) {
    var ep = t.endpoint || {}
    if (isTcp(t)) {
      var tcp = ep.tcp
      if (!tcp || !tcp.attempts) return "—"
      return Math.round(100 * (tcp.attempts - (tcp.ok_count || 0))
        / tcp.attempts) + "%"
    }
    if (t.state === "down") return ""
    return fmtPct(endpointLoss(ep))
  }

  function statusParts(t) {
    var parts = []
    if (t && t.state_since) {
      parts.push("since " + hhmm(t.state_since))
      var d = durationText(t.state_since)
      if (d) parts.push(d)
    }
    return parts
  }

  // Detail's three hero numbers. TCP paths lead with the service port;
  // "no ICMP replies" is what was observed, not a claim it is filtered.
  function statCells(t) {
    if (!t) return []
    var ep = t.endpoint || {}
    var c = pathService && pathService.configLoaded ? pathService.config : null
    var pings = c && c.ping_count ? c.ping_count : 10
    var loss = endpointLoss(ep)
    var icmp
    if (ep.error)
      icmp = { label: "ICMP", value: "No result", sub: ep.error }
    else if (ep.reachable === false || loss === 100)
      icmp = { label: "ICMP", value: "No replies",
               sub: "0 of " + pings + " pings answered" }
    else
      icmp = null
    if (isTcp(t) && !ep.tcp) {
      // Configured for TCP but nothing measured this cycle (the name
      // did not resolve, or the first cycle is still running).
      return [
        { label: "TCP HANDSHAKE", value: "—",
          sub: ep.error || "not measured yet" },
        { label: "CONNECTIONS", value: "—",
          sub: "port " + tcpPort(t) },
        icmp || { label: "ICMP", value: fmtMs(ep.rtt_avg_ms),
                  sub: fmtPct(loss) + " loss" }
      ]
    }
    if (isTcp(t)) {
      var tcp = ep.tcp
      var open = tcp.status === "open"
      return [
        { label: "TCP HANDSHAKE",
          value: open ? fmtMs(tcp.connect_ms) : tcpWord(tcp.status),
          sub: open ? "best of " + tcp.attempts + " attempts"
            : "port " + tcp.port },
        { label: "CONNECTIONS",
          value: (tcp.ok_count || 0) + "/" + (tcp.attempts || 0),
          sub: "port " + tcp.port + " " + tcpWord(tcp.status) },
        icmp || { label: "ICMP", value: fmtMs(ep.rtt_avg_ms),
                  sub: fmtPct(loss) + " loss · "
                    + (ep.loss_window_samples
                       ? "last " + ep.loss_window_samples
                       : pings) + " pings" }
      ]
    }
    var dev = ep.jitter_ms
    return [
      { label: "ENDPOINT RTT", value: fmtMs(ep.rtt_avg_ms),
        sub: ep.rtt_min_ms !== null && ep.rtt_min_ms !== undefined
          ? "min " + Math.round(ep.rtt_min_ms) + " · max "
            + Math.round(ep.rtt_max_ms) : "" },
      icmp && ep.error ? icmp
        : { label: "ENDPOINT LOSS", value: fmtPct(loss),
            sub: ep.loss_window_samples
              ? "last " + ep.loss_window_samples + " pings"
              : "of " + pings + " pings" },
      { label: "RTT DEVIATION",
        value: dev === null || dev === undefined ? "—"
          : (dev < 10 && dev > 0 ? dev.toFixed(1) : Math.round(dev)) + " ms",
        sub: "ping mdev" }
    ]
  }

  function engineSummary(text) {
    var low = String(text || "").toLowerCase()
    if (low.indexOf("dns lookup failed") >= 0
        || low.indexOf("failed to resolve") >= 0) return "DNS lookup failed"
    if (low.indexOf("network is unreachable") >= 0
        || low.indexOf("connect error") >= 0) return "network unreachable"
    return ""
  }

  // What the tracing engine measures here, why a fallback happened,
  // and the fix when there is one (the engine chip opens this;
  // repair commands live here, not in glanceable text).
  readonly property string trippyFix:
    "sudo setcap cap_net_raw+p \"$(command -v trip)\""
  function tracingInfo(t) {
    var d = pathService ? pathService.daemonInfo : null
    var tr = d && d.trippy ? d.trippy : {}
    var tier1 = !!t && (t.engine || "tier0") === "tier1"
    var out = { title: tier1 ? "Trippy \u00b7 Tier 1" : "Basic tracing \u00b7 Tier 0",
                body: [], fix: "" }
    out.body.push(tier1
      ? "Measures latency and loss at every hop with Trippy's probes. A hop's loss counts only when the destination confirms it."
      : "Traces the route with tracepath and pings the endpoint. Per-hop latency is measured; per-hop loss is not.")
    if (tr.status === "privilege_error" || (tr.present && tr.caps_ok === false && !tier1)) {
      out.body.push("Trippy is installed but can't send raw probes, so every path uses basic tracing. Grant it permission once:")
      out.fix = trippyFix
    } else if (t && t.engine_status) {
      var es = t.engine_status
      out.body.push("This path fell back to basic tracing"
        + (es.since ? " at " + hhmm(es.since) : "") + ": "
        + (es.detail || fallbackReasonText(es.fallback_reason)) + ".")
    } else if (!tier1 && !tr.present) {
      out.body.push("Install Trippy (trip) for per-hop loss; Pathwatch upgrades itself when it finds it.")
    }
    return out
  }

  function copyText(text) {
    if (text) Util.execArgv(["wl-copy", "--", text])
  }

  function engineNotice(t) {
    var d = pathService ? pathService.daemonInfo : null
    if (d && d.trippy && d.trippy.status === "privilege_error")
      return "Basic tracing on every path \u2014 Trippy can't use raw probes. See tracing details."
    if (!t || !t.engine_status) return ""
    var es = t.engine_status
    var why = es.detail || fallbackReasonText(es.fallback_reason)
    return "Using basic tracing · Trippy: " + why
      + (es.since ? " · since " + hhmm(es.since) : "")
  }

  function engineChip(t) {
    if (!t) return ""
    return (t.engine || "tier0") === "tier1" ? "Trippy" : "Basic tracing"
  }

  // Event log entries in words; the raw daemon text stays available
  // on expansion.
  function eventView(e) {
    var d = e.detail || ""
    var m
    switch (e.kind) {
    case "route_change":
      if (e.runs && e.runs.length > 1) {
        // Newest first; the raw view lists each update's address
        // differences.
        var lines = []
        for (var ri = 0; ri < e.runs.length; ri++) {
          var rd = e.runs[ri].detail || ""
          var cut = rd.indexOf("): ")
          lines.push(hhmm(e.runs[ri].at) + "  "
            + (cut >= 0 ? rd.slice(cut + 3) : rd))
        }
        return { label: "route", raw: lines.join("\n"),
                 text: "Route updated " + e.runs.length + " times \u00b7 "
                   + hhmm(e.runs[e.runs.length - 1].at) + "\u2013" + hhmm(e.at) }
      }
      m = /\((\d+) hops?\)/.exec(d)
      return { label: "route", raw: d, text: "Route changed"
        + (m ? " · " + m[1] + (m[1] === "1" ? " hop" : " hops") : "") }
    case "state_change":
      m = /^(\w+) -> (\w+)(?: \((.*)\))?$/.exec(d)
      return { label: "state", raw: d, text: m
        ? stateWord(m[1]) + " → " + stateWord(m[2])
          + (m[3] ? " · " + displayReason(m[3]) : "")
        : d }
    case "engine_fallback":
      var why = engineSummary(d)
      return { label: "engine", raw: d,
               text: "Switched to basic tracing" + (why ? " · " + why : "") }
    case "engine_recovered":
      return { label: "engine", raw: d, text: "Trippy tracing restored" }
    case "evidence_expired":
      m = /after a (.*) gap/.exec(d)
      return { label: "pause", raw: d, text: "Measurements restarted"
        + (m ? " after a " + m[1] + " pause" : "") }
    case "endpoint_change":
      return { label: "address", raw: d, text: d }
    default:
      return { label: String(e.kind || "").replace(/_/g, " "),
               raw: d, text: d }
    }
  }

  // Round a chart maximum up to a readable value (20, 25, 30, 40, 50…).
  function niceCeil(v) {
    if (!(v > 0)) return 20
    var p = Math.pow(10, Math.floor(Math.log(v) / Math.LN10))
    var steps = [1, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10]
    for (var i = 0; i < steps.length; i++)
      if (steps[i] * p >= v) return steps[i] * p
    return 10 * p
  }

  function staleAgeText() {
    var a = pathService ? pathService.stateAgeSec : -1
    if (a >= 90) return Math.floor(a / 60) + "m ago"
    if (a >= 0) return a + "s ago"
    return "a while ago"
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    padding: Style.space(14)
    contentWidth: panel.fittedContentWidth(root.devWidth > 0 ? root.devWidth
      : Style.space(root.page === "detail" ? 560 : 520))
    contentHeight: panel.fittedContentHeight(
      (root.activeColumn.implicitHeight + 6) * zoom.k)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      blocked: root.inputActive
      onCloseRequested: root.goBack()
      onTabRequested: function(direction) { root.moveFocus(direction) }
      onMoveRequested: function(dx, dy) {
        root.applyFocus()
        if (dx !== 0 && root.focusItem) {
          root.focusItem.pwAdjust(dx)
          root.refreshFocus()
          return
        }
        if (dy === 0) return
        if (root.page === "detail") {
          // One viewport for the whole page.
          detailScroll.scrollBy(dy * 90)
          return
        }
        if (root.page !== "list") {
          root.activeScroll().scrollBy(dy * 90)
          return
        }
        var rows = root.displayTargets
        if (rows.length === 0) return
        // Row navigation and control focus are one model: arrows on the
        // list take over from any Tab focus.
        root.clearFocus()
        var at = -1
        for (var i = 0; i < rows.length; i++)
          if (rows[i].id === root.listId) at = i
        // The first press reveals the selection where it is; later
        // presses move it.
        if (at < 0) at = 0
        else if (root.keyNav) at = Math.max(0, Math.min(rows.length - 1, at + dy))
        root.listId = rows[at].id
        root.keyNav = true
        var row = listRepeater.itemAt(at)
        if (row) listScroll.ensureVisible(row)
      }
      onActivateRequested: {
        root.applyFocus()
        if (root.focusItem) {
          root.focusItem.pwActivate()
          root.refreshFocus()
          return
        }
        if (root.page === "list" && root.keyNav && root.listId !== "")
          root.showDetail(root.listId)
      }
      onTextKey: function(t) {
        if (t === "," && root.page === "list") root.showSettings()
      }

      // Follows the shell's text size: pages are laid out at
      // the design base size (12) and the whole content is scaled by
      // Style.fontScale, so text, rows, columns and the diagram grow or
      // shrink together, like the rest of the shell.
      Item {
        id: zoom
        readonly property real k: Math.max(0.5, Style.fontScale)
        width: parent.width / k
        height: parent.height / k
        scale: k
        transformOrigin: Item.TopLeft

      // ============================ PATH LIST ============================
      Column {
        id: listPage
        visible: root.page === "list"
        anchors.fill: parent
        spacing: 4

        readonly property bool showMs: root.metricOn("endpointMs")
        readonly property bool showLoss: root.metricOn("endpointLoss")
        // Row grid: 8 px insets, glyph 10, name (flex), route 64,
        // endpoint 62, loss 44, chevron 14, 8 px gaps.
        // Rows and the column labels share one grid width: the scroll
        // gutter, when present, comes off both.
        readonly property real gridW: width - (listScroll.scrollable ? 12 : 0)
        readonly property real nameW: root.compact
          ? gridW - 16 - 10 - 14 - 8 * 2
          : gridW - 16 - 10 - 64 - 14 - 8 * 3
            - (showMs ? 70 : 0) - (showLoss ? 58 : 0)

        HoverHandler {
          property point last: Qt.point(-1, -1)
          onPointChanged: {
            var p = point.scenePosition
            if (Math.abs(p.x - last.x) + Math.abs(p.y - last.y) > 3) {
              if (last.x >= 0) root.keyNav = false
              last = p
            }
          }
        }

        Item {
          width: parent.width
          height: 28
          Row {
            id: titleRow
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            spacing: 8

            Text {
              visible: root.hostWidget !== null
              anchors.verticalCenter: parent.verticalCenter
              text: "󰁍"
              color: listBackHover.hovered ? root.ink : root.secondary
              font.pixelSize: 16
              font.weight: Font.Medium
              HoverHandler { id: listBackHover; cursorShape: Qt.PointingHandCursor }
              MouseArea {
                anchors.fill: parent
                anchors.margins: -6
                onClicked: root.goBack()
              }
              PwFocus { onActivated: root.goBack() }
            }

            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: "Pathwatch"
              color: root.ink
              font.pixelSize: 16
              font.weight: Font.DemiBold
            }
          }
          Row {
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: 14
            Text {
              visible: !root.compact
              anchors.verticalCenter: parent.verticalCenter
              text: root.summaryText()
              color: root.secondary
              font.pixelSize: 11
            }
            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: "⚙ Settings"
              color: settingsHover.hovered ? root.ink : root.secondary
              font.pixelSize: 12
              HoverHandler { id: settingsHover; cursorShape: Qt.PointingHandCursor }
              MouseArea {
                anchors.fill: parent
                anchors.margins: -4
                onClicked: root.showSettings()
              }
              PwFocus { onActivated: root.showSettings() }
            }
          }
        }

        Text {
          visible: root.compact && text !== ""
          width: parent.width
          text: root.summaryText()
          color: root.secondary
          font.pixelSize: 11
          wrapMode: Text.WordWrap
        }

        Item {
          visible: root.ready && root.targets.length > 0 && !root.compact
          width: listPage.gridW
          height: 16
          Row {
            anchors.fill: parent
            anchors.leftMargin: 8
            anchors.rightMargin: 8
            spacing: 8
            Item { width: 10; height: 1 }
            PwSectionLabel { width: listPage.nameW; text: "PATH" }
            PwSectionLabel { width: 64; text: "ROUTE" }
            PwSectionLabel {
              width: 62
              visible: listPage.showMs
              text: "ENDPOINT"
              horizontalAlignment: Text.AlignRight
            }
            PwSectionLabel {
              width: 50
              visible: listPage.showLoss
              text: "LOSS"
              horizontalAlignment: Text.AlignRight
            }
            Item { width: 14; height: 1 }
          }
        }

        // Old measurements get their own notice, never a silently
        // dimmed page posing as live.
        Rectangle {
          visible: root.ready && !!pathService && pathService.stale
          width: parent.width
          height: 32
          radius: 4
          color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.05)
          Row {
            anchors.fill: parent
            anchors.leftMargin: 8
            spacing: 8
            PwStateGlyph {
              anchors.verticalCenter: parent.verticalCenter
              status: "unknown"
            }
            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: "Data stale · last update " + root.staleAgeText()
              color: root.secondary
              font.pixelSize: 11
            }
          }
        }

        // Startup and configuration notices: one place says
        // what the whole list is waiting on, with real progress.
        Rectangle {
          id: startNotice
          property var info: root.startupInfo()
          visible: !!info && root.targets.length > 0
          width: parent.width
          height: startCol.implicitHeight + 16
          radius: 4
          color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.05)
          Row {
            anchors.fill: parent
            anchors.margins: 8
            spacing: 8
            PwStateGlyph {
              anchors.verticalCenter: parent.verticalCenter
              status: "unknown"
            }
            Column {
              id: startCol
              width: parent.width - 26
              anchors.verticalCenter: parent.verticalCenter
              spacing: 4
              Text {
                width: parent.width
                text: startNotice.info ? startNotice.info.title : ""
                color: root.ink
                font.pixelSize: 12
                font.weight: Font.DemiBold
              }
              // Progress: one segment per path, filled as it lands.
              Row {
                width: parent.width
                spacing: 3
                Repeater {
                  model: startNotice.info ? startNotice.info.total : 0
                  Rectangle {
                    required property int index
                    width: (startCol.width - 3 * Math.max(0,
                      (startNotice.info ? startNotice.info.total : 1) - 1))
                      / Math.max(1, startNotice.info ? startNotice.info.total : 1)
                    height: 3
                    radius: 1.5
                    color: startNotice.info && index < startNotice.info.done
                      ? root.ink : Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.15)
                    Behavior on color { ColorAnimation { duration: 200 } }
                  }
                }
              }
              Text {
                width: parent.width
                wrapMode: Text.WordWrap
                text: startNotice.info ? startNotice.info.line : ""
                color: root.secondary
                font.pixelSize: 11
              }
            }
          }
        }

        Rectangle {
          id: unsavedNotice
          visible: root.saveError && root.draftDirty && root.saveRetries >= 3
          width: parent.width
          height: unsavedRow.implicitHeight + 16
          radius: 4
          color: root.stateColorA("crit", 0.10)
          Row {
            id: unsavedRow
            x: 8; y: 8
            width: parent.width - 16
            spacing: 8
            PwStateGlyph {
              anchors.verticalCenter: parent.verticalCenter
              status: "crit"
            }
            Text {
              width: parent.width - 26 - retryBtn.width - 8
              anchors.verticalCenter: parent.verticalCenter
              wrapMode: Text.WordWrap
              text: "Your last settings change didn't save."
              color: root.ink
              font.pixelSize: 12
            }
            PwButton {
              id: retryBtn
              anchors.verticalCenter: parent.verticalCenter
              label: "Retry save"
              focusKey: "ctl:retrysave-list"
              onClicked: root.retrySave()
            }
          }
        }

        Rectangle {
          id: cfgNotice
          property string err: root.ready && pathService.daemonInfo
            ? (pathService.daemonInfo.config_error || "") : ""
          visible: err !== ""
          width: parent.width
          height: cfgCol.implicitHeight + 16
          radius: 4
          color: root.stateColorA("warn", 0.10)
          Row {
            anchors.fill: parent
            anchors.margins: 8
            spacing: 8
            PwStateGlyph {
              anchors.verticalCenter: parent.verticalCenter
              status: "warn"
            }
            Column {
              id: cfgCol
              width: parent.width - 26
              anchors.verticalCenter: parent.verticalCenter
              spacing: 2
              Text {
                width: parent.width
                text: "Configuration file has an error"
                color: root.ink
                font.pixelSize: 12
                font.weight: Font.DemiBold
              }
              // Recovery that can actually happen: Settings
              // can rewrite the file only when it loaded a valid copy;
              // otherwise the file is fixed by hand and reloads itself.
              Text {
                width: parent.width
                wrapMode: Text.WordWrap
                text: (cfgNotice.err.indexOf("keeping") >= 0
                  ? "Monitoring continues with your last valid settings."
                  : "Monitoring is using the default paths until it's fixed.")
                  + (pathService && pathService.configLoaded
                     ? " Saving from Settings writes a valid file."
                     : " Fix it in a text editor \u2014 Pathwatch reloads it within a cycle.")
                color: root.secondary
                font.pixelSize: 11
              }
              Text {
                property bool canSave: !!pathService && pathService.configLoaded
                text: canSave ? "Open settings \u203a" : "Open config.json \u203a"
                color: cfgHover.hovered ? root.ink : root.secondary
                font.pixelSize: 11
                font.weight: Font.Medium
                function act() {
                  if (canSave) root.showSettings()
                  else root.openConfigFile()
                }
                HoverHandler { id: cfgHover; cursorShape: Qt.PointingHandCursor }
                MouseArea {
                  anchors.fill: parent
                  anchors.margins: -4
                  onClicked: parent.act()
                }
                PwFocus { focusKey: "ctl:cfgfix"; onActivated: parent.act() }
              }
            }
          }
        }

        Column {
          visible: !root.ready || root.targets.length === 0
          width: parent.width
          spacing: 6
          topPadding: 10
          Row {
            spacing: 8
            PwStateGlyph {
              anchors.verticalCenter: parent.verticalCenter
              status: "unknown"
              size: 12
            }
            // Empty vs all-disabled are different situations
            // with different next steps.
            Text {
              anchors.verticalCenter: parent.verticalCenter
              text: !root.ready ? "Waiting for first measurement"
                : root.configuredCount === 0 ? "No paths yet"
                : "All paths are turned off"
              color: root.ink
              font.pixelSize: 13
              font.weight: Font.Medium
            }
          }
          Text {
            leftPadding: 20
            width: parent.width
            wrapMode: Text.WordWrap
            text: !root.ready
              ? "Results appear after the first probe cycle."
              : root.configuredCount === 0
                ? "Add a destination \u2014 a site, a server, or your gateway \u2014 to watch every hop on the way to it."
                : "Turn a path back on in Settings, or add another."
            color: root.secondary
            font.pixelSize: 11
          }
          Row {
            visible: root.ready && root.targets.length === 0
            x: 20
            spacing: 8
            topPadding: 2
            PwButton {
              visible: root.configuredCount === 0
              label: "+ Add your first path"
              focusKey: "ctl:firstpath"
              onClicked: root.addFirstPath()
            }
            PwButton {
              visible: root.configuredCount !== 0
              label: "Open settings"
              focusKey: "ctl:emptysettings"
              onClicked: root.showSettings()
            }
          }
        }

        PwScroll {
          id: listScroll
          width: parent.width
          maxHeight: Math.max(120, root.maxBodyH - y - 6)
          spacing: 4

          Repeater {
            id: listRepeater
            model: root.displayTargets
            Rectangle {
              id: targetRow
              required property var modelData
              required property int index
              property var t: modelData
              property var ps: root.pathStatus(t)
              property bool incident: ps.kind === "incident"
              property string line: root.rowLine(t, ps)
              property bool selected: root.keyNav && root.listId === t.id
              Accessible.role: Accessible.Button
              Accessible.name: t.name + ", " + (ps.word || "") + (line ? ", " + line : "")
                + (root.metricOn("endpointMs") ? ", " + root.endpointCell(t) : "")
              Accessible.onPressAction: { root.listId = t.id; root.showDetail(t.id) }
              width: parent ? parent.width : 0
              height: root.compact ? nameCol.implicitHeight + 16
                : line !== "" ? 48 : 34
              radius: 4
              color: incident ? root.stateColorA(t.state, 0.07) : "transparent"
              border.width: selected ? 1 : 0
              border.color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.55)

              Rectangle {
                anchors.fill: parent
                radius: 4
                color: root.ink
                opacity: rowHover.hovered ? 0.05 : 0
              }
              Rectangle {
                visible: targetRow.incident
                width: 2
                height: parent.height - 14
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                color: root.stateColor(targetRow.t.state)
              }

              HoverHandler { id: rowHover; cursorShape: Qt.PointingHandCursor }
              MouseArea {
                anchors.fill: parent
                onClicked: {
                  root.listId = targetRow.t.id
                  root.showDetail(targetRow.t.id)
                }
              }

              Row {
                anchors.fill: parent
                anchors.leftMargin: 8
                anchors.rightMargin: 8
                spacing: 8

                PwStateGlyph {
                  anchors.verticalCenter: parent.verticalCenter
                  status: targetRow.ps.glyph
                }

                Column {
                  id: nameCol
                  width: listPage.nameW
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: 2
                  Row {
                    width: parent.width
                    spacing: 6
                    Text {
                      id: nameText
                      width: Math.min(implicitWidth, parent.width
                        - (protoTag.visible ? protoTag.implicitWidth + 6 : 0))
                      text: targetRow.t.name
                      color: root.ink
                      font.pixelSize: 13
                      font.weight: Font.DemiBold
                      elide: Text.ElideRight
                    }
                    Text {
                      id: protoTag
                      visible: root.isTcp(targetRow.t)
                      anchors.baseline: nameText.baseline
                      text: visible ? "tcp/" + root.tcpPort(targetRow.t) : ""
                      color: root.tertiary
                      font.pixelSize: 10
                    }
                  }
                  Text {
                    visible: root.compact && text !== ""
                    width: parent.width
                    text: root.compactMetrics(targetRow.t)
                    color: root.secondary
                    font.pixelSize: 11
                    elide: Text.ElideRight
                  }
                  Text {
                    visible: targetRow.line !== ""
                    width: parent.width
                    text: targetRow.line
                    color: targetRow.incident
                      ? root.stateText(targetRow.t.state) : root.secondary
                    font.pixelSize: 11
                    font.weight: targetRow.incident ? Font.Medium : Font.Normal
                    // Compact rows wrap the diagnosis instead of
                    // cutting it.
                    wrapMode: root.compact ? Text.WordWrap : Text.NoWrap
                    elide: root.compact ? Text.ElideNone : Text.ElideRight
                  }
                }

                // Mini route: one tick per hop, worst hop tall; the pitch
                // shrinks so long routes still fit the 64 px cell.
                Row {
                  visible: !root.compact
                  width: 64
                  height: 16
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: 1
                  Repeater {
                    model: targetRow.t.hops || []
                    Item {
                      id: tickCell
                      required property var modelData
                      required property int index
                      property var hop: modelData
                      property bool isLast: index === (targetRow.t.hops.length - 1)
                      property bool isWorst: !!targetRow.t.worst_hop
                        && targetRow.t.worst_hop.ttl !== null
                        && targetRow.t.worst_hop.ttl !== undefined
                        && hop.ttl === targetRow.t.worst_hop.ttl
                      width: (targetRow.t.hops || []).length > 21 ? 1
                        : (targetRow.t.hops || []).length > 16 ? 2 : 3
                      height: 16
                      Rectangle {
                        anchors.centerIn: parent
                        width: tickCell.isLast ? tickCell.width + 2 : tickCell.width
                        height: tickCell.isWorst ? 14 : 10
                        radius: 1
                        color: hop.responded ? root.stateColor(hop.state) : "transparent"
                        opacity: hop.state === "ok" ? 0.45 : 1
                        border.width: hop.responded ? (tickCell.isWorst ? 1 : 0) : 1
                        border.color: hop.responded ? Qt.rgba(0, 0, 0, 0.45) : root.muted
                      }
                    }
                  }
                }

                Text {
                  width: 62
                  visible: listPage.showMs && !root.compact
                  anchors.verticalCenter: parent.verticalCenter
                  horizontalAlignment: Text.AlignRight
                  property var prevT: targetRow.ps.word === "measuring"
                    ? root.previousTarget(targetRow.t) : null
                  text: targetRow.ps.word === "measuring"
                    ? (prevT ? root.endpointCell(prevT) : "")
                    : root.endpointCell(targetRow.t)
                  color: prevT ? root.tertiary : root.secondary
                  font.pixelSize: 12
                }
                Text {
                  width: 50
                  visible: listPage.showLoss && !root.compact
                  anchors.verticalCenter: parent.verticalCenter
                  horizontalAlignment: Text.AlignRight
                  property var prevT: targetRow.ps.word === "measuring"
                    ? root.previousTarget(targetRow.t) : null
                  text: targetRow.ps.word === "measuring"
                    ? (prevT ? root.listLossCell(prevT) : "")
                    : root.listLossCell(targetRow.t)
                  color: prevT ? root.tertiary : root.secondary
                  font.pixelSize: 12
                }
                Text {
                  width: 14
                  anchors.verticalCenter: parent.verticalCenter
                  horizontalAlignment: Text.AlignHCenter
                  text: "›"
                  color: root.secondary
                  font.pixelSize: 14
                }
              }
            }
          }

          Item { width: 1; height: 2 }

          Text {
            visible: root.disabledCount() > 0
            text: root.disabledCount() + (root.disabledCount() === 1
              ? " path disabled — Settings" : " paths disabled — Settings")
            color: disabledHover.hovered ? root.ink : root.secondary
            font.pixelSize: 11
            HoverHandler { id: disabledHover; cursorShape: Qt.PointingHandCursor }
            MouseArea {
              anchors.fill: parent
              onClicked: root.showSettings()
            }
            PwFocus { onActivated: root.showSettings() }
          }

          Text {
            width: parent.width
            text: {
              if (!root.ready) return ""
              var d = pathService.daemonInfo
              if (d.trippy && (d.trippy.status === "privilege_error"
                  || (d.trippy.status === undefined
                      && d.trippy.present && !d.trippy.caps_ok)))
                return "Using basic tracing \u2014 Trippy lacks raw-probe permission. A path's tracing chip has the fix."
              // No "Updated" time before anything was measured.
              if (pathService.snapshot && pathService.snapshot.cycle === 0)
                return "First cycle in progress \u00b7 every " + (d.cycle_seconds || 60) + "s"
              return "Updated " + root.hhmmss(pathService.updatedAt)
                + " · every " + (d.cycle_seconds || 60) + "s"
            }
            color: root.tertiary
            font.pixelSize: 10
            wrapMode: Text.WordWrap
          }
        }
      }

      // =========================== PATH DETAIL ===========================
      Column {
        id: detailPage
        visible: root.page === "detail"
        anchors.fill: parent
        spacing: 8
        property var t: root.selectedTarget()
        property bool legendOpen: false
        // Row pitch of the path diagram: node, two name lines, IP and
        // RTT.
        readonly property int flightH: root.compact ? 76 : 112

        // Hop table rows: a run of silent hops folds into one
        // row, as the diagram draws it, unless one of them carries a
        // finding; open runs and opened hosts are keyed by TTL so they
        // survive the per-cycle snapshot.
        // "Show hop N": scroll the finding's node into view
        // and mark it, and its table row, for a moment.
        property var flashTtl: null
        // The flash fades to a quiet mark that stays until the next
        // navigation, so the finding stays findable.
        property bool flashing: false
        Timer {
          id: flashTimer
          interval: 1800
          onTriggered: detailPage.flashing = false
        }
        function revealHop(ttl) {
          var nodes = detailPage.stairNodes()
          for (var i = 0; i < nodes.length; i++) {
            if (nodes[i].hop && nodes[i].hop.ttl === ttl) {
              var it = stairRep.itemAt(i)
              if (it) detailScroll.ensureVisible(it)
              break
            }
          }
          detailPage.flashTtl = ttl
          detailPage.flashing = true
          flashTimer.restart()
        }

        property bool tracingOpen: false
        readonly property string currentSection: {
          // Layout changes move the sections too.
          var h = detailScroll.contentHeight
          var y = detailScroll.contentY + 24
          if (h <= 0) return "path"
          if (y >= detailScroll.yOf(secEvents)) return "events"
          if (y >= detailScroll.yOf(secHistory)) return "history"
          if (y >= detailScroll.yOf(secHops)) return "hops"
          return "path"
        }
        function toggleTracing() {
          tracingOpen = !tracingOpen
          if (tracingOpen) detailScroll.scrollToTop()
        }

        property var openRuns: ({})
        property var openHops: ({})
        function toggleKey(map, key) {
          var m = JSON.parse(JSON.stringify(map))
          if (m[key]) delete m[key]
          else m[key] = true
          return m
        }
        function hopRows() {
          var t = detailPage.t
          var hops = t ? (t.hops || []) : []
          var out = []
          for (var i = 0; i < hops.length; i++) {
            var h = hops[i]
            if (!h.responded) {
              var j = i, finding = false
              while (j + 1 < hops.length && !hops[j + 1].responded) j++
              for (var k = i; k <= j; k++)
                if (hops[k].state === "warn" || hops[k].state === "crit")
                  finding = true
              if (j > i && !finding) {
                var open = !!detailPage.openRuns[h.ttl]
                out.push({ hop: h, run: true, from: h.ttl,
                           to: hops[j].ttl, count: j - i + 1, open: open })
                if (open)
                  for (var m = i; m <= j; m++) out.push({ hop: hops[m] })
                i = j
                continue
              }
            }
            out.push({ hop: h })
          }
          return out
        }

        // Node list for the staircase: source, one node per hop, and
        // a destination node when the trace never reached the target.
        function stairNodes() {
          var nodes = []
          var t = detailPage.t
          if (!t) return nodes
          nodes.push({
            kind: "src", label: "This PC", sub: "path origin", full: "",
            ip: "", cum: "",
            state: "ok", ttl: "", named: true
          })
          var hops = t.hops || []
          var epHost = t.host
          if (t.host === "auto")
            epHost = hops.length > 0 && hops[0].host ? hops[0].host : null
          // Destination matching compares hop IPs to the resolved
          // endpoint IP (a configured hostname would never match and
          // the destination would be drawn twice), by membership,
          // not representative equality: the daemon counts arrival
          // when the endpoint IP appears anywhere in a hop's ECMP
          // address set (hosts), so a destination whose address
          // sorts second still matches instead of getting an
          // invented node of its own.
          var epIp = t.endpoint_ip ? t.endpoint_ip : epHost
          var dstDrawn = false
          for (var i = 0; i < hops.length; i++) {
            var h = hops[i]
            if (!h.responded) {
              // A run of silent hops is one node: "Hops 3–7 · no
              // reply". Rows of identical gray rings said nothing
              // the range doesn't.
              var j = i
              while (j + 1 < hops.length && !hops[j + 1].responded) j++
              nodes.push({
                kind: "silent",
                label: (j > i ? "Hops " + h.ttl + "\u2013" + hops[j].ttl
                  : "Hop " + h.ttl) + " \u00b7 no reply",
                sub: "", full: "",
                ip: "", cum: "", state: "unknown", ttl: "",
                named: false, hop: h
              })
              i = j
              continue
            }
            var isDst = epIp !== null && epIp !== undefined
              && (h.host === epIp
                  || (h.hosts && h.hosts.indexOf(epIp) >= 0))
            if (isDst) dstDrawn = true
            var lab = PwLabels.router(h.name)
            nodes.push({
              kind: isDst ? "dst" : "hop",
              label: h.name ? lab.primary : "Hop " + h.ttl,
              sub: lab.secondary, full: h.name ? h.name : "",
              ip: isDst ? epIp : h.host,
              cum: h.rtt_avg_ms !== null && h.rtt_avg_ms !== undefined
                ? Math.round(h.rtt_avg_ms) + " ms from PC" : "",
              state: h.state, ttl: String(h.ttl), named: !!h.name,
              hop: h
            })
          }
          if (!dstDrawn && epHost) {
            var epName = t.endpoint ? t.endpoint.name : null
            var epLab = PwLabels.router(epName ? epName : epHost)
            nodes.push({
              kind: "dst",
              label: epLab.primary, sub: epLab.secondary,
              full: epName ? epName : epHost,
              ip: (epName ? epHost + " \u00b7 " : "")
                + (t.route && t.route.reached === false
                   ? "measured separately" : "destination"),
              cum: t.endpoint && t.endpoint.rtt_avg_ms !== null
                  && t.endpoint.rtt_avg_ms !== undefined
                ? Math.round(t.endpoint.rtt_avg_ms) + " ms avg" : "",
              state: t.state, ttl: "", named: true
            })
          }
          return nodes
        }

        // Serpentine geometry for the path diagram: three nodes per
        // flight, alternating direction; columns at fixed x centers.
        function stairGeom(i) {
          if (root.compact) {
            // Vertical route: one node per row on a left
            // rail, labels to its right, capsules on the rail.
            var CW = stairBox.width
            return { flight: i, col: 0, cx: 34, cy: i * detailPage.flightH + 24,
                     chanL: 8, chanR: CW - 8, labelX: 72,
                     labelW: Math.max(40, CW - 80), compact: true }
          }
          var f = Math.floor(i / 3)
          var p = i % 3
          var col = f % 2 === 0 ? p : 2 - p
          var W = stairBox.width
          var xs = [Math.max(52, W * 0.18), W * 0.5,
                    Math.min(W - 52, W * 0.82)]
          var lw = Math.min(176, W / 3 - 10)
          var cx = xs[col]
          return { flight: f, col: col, cx: cx, cy: f * detailPage.flightH + 24,
                   chanL: 8, chanR: W - 8,
                   labelX: Math.max(0, Math.min(W - lw, cx - lw / 2)),
                   labelW: lw }
        }

        function stairFlights() {
          var n = detailPage.stairNodes().length
          return root.compact ? n : Math.ceil(n / 3)
        }

        // Latency capsule drawn on a link in the diagram canvas.
        // The capsule is a label plate ON the path, not a slab over
        // it: the link is first erased behind the capsule,
        // so the diagram surface shows through and the plate reads
        // as part of the wire. Healthy plates take a whisper of
        // surface tint and a hairline in the segment's state color;
        // degraded capsules take the state color outright. A
        // trailing * marks a delta spanning silent hops, the same
        // estimate convention the hop table uses.
        function drawSegPill(ctx, mx, my, hop, state, spans) {
          if (!hop || !hop.responded || hop.segment_ms === null
              || hop.segment_ms === undefined) return
          var label = "+" + Math.round(hop.segment_ms) + " ms"
            + (spans ? "*" : "")
          ctx.font = "500 10px sans-serif"
          var tw = ctx.measureText(label).width
          var w = tw + 16, h = 18, x = mx - w / 2, y = my - 9, r = 4
          ctx.beginPath()
          ctx.moveTo(x + r, y)
          ctx.lineTo(x + w - r, y)
          ctx.quadraticCurveTo(x + w, y, x + w, y + r)
          ctx.lineTo(x + w, y + h - r)
          ctx.quadraticCurveTo(x + w, y + h, x + w - r, y + h)
          ctx.lineTo(x + r, y + h)
          ctx.quadraticCurveTo(x, y + h, x, y + h - r)
          ctx.lineTo(x, y + r)
          ctx.quadraticCurveTo(x, y, x + r, y)
          ctx.closePath()
          // Knock the link out behind the capsule so the plate sits
          // on the diagram surface itself.
          ctx.save()
          ctx.globalCompositeOperation = "destination-out"
          ctx.fill()
          ctx.restore()
          var degraded = state === "warn" || state === "crit"
            || state === "down"
          if (degraded) {
            var sc = root.stateColor(state)
            ctx.globalAlpha = 0.22
            ctx.fillStyle = sc.toString()
            ctx.fill()
            ctx.globalAlpha = 1
            ctx.lineWidth = 1
            ctx.strokeStyle = sc.toString()
            ctx.stroke()
            // The capsule's label is text: the light-theme shade.
            ctx.fillStyle = root.stateText(state).toString()
          } else {
            ctx.fillStyle = Qt.rgba(root.ink.r, root.ink.g, root.ink.b,
                                      0.04).toString()
            ctx.fill()
            ctx.lineWidth = 1
            ctx.globalAlpha = 0.45
            ctx.strokeStyle = root.stateColor(state).toString()
            ctx.stroke()
            ctx.globalAlpha = 1
            ctx.fillStyle = root.ink.toString()
          }
          ctx.fillText(label, mx - tw / 2, my + 3.5)
        }

        // Detail rail: navigation, identity and section jumps
        // stay put; everything else — status, numbers, verdict and the
        // evidence — scrolls in ONE viewport. A split header would take
        // half a compact panel before the route begins.
        Column {
          id: detailRail
          width: parent.width
          spacing: 6

            Item {
              width: parent.width
              height: 20
              Text {
                anchors.left: parent.left
                anchors.verticalCenter: parent.verticalCenter
                text: "‹ Paths"
                color: backHover.hovered ? root.ink : root.secondary
                font.pixelSize: 12
                HoverHandler { id: backHover; cursorShape: Qt.PointingHandCursor }
                MouseArea {
                  anchors.fill: parent
                  anchors.margins: -5
                  onClicked: root.showList()
                }
                PwFocus { onActivated: root.showList() }
              }
              // The engine chip opens what this engine measures and,
              // after a fallback, why and how to fix it.
              Rectangle {
                visible: !!detailPage.t
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                width: chipText.implicitWidth + 16
                height: 22
                radius: 11
                color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b,
                  chipArea.pressed ? 0.12 : chipHover.hovered || detailPage.tracingOpen ? 0.07 : 0)
                border.width: 1
                border.color: root.hairlineStrong
                Text {
                  id: chipText
                  anchors.centerIn: parent
                  text: root.engineChip(detailPage.t)
                    + (detailPage.t && detailPage.t.engine_status ? " \u26a0" : "")
                    + (detailPage.tracingOpen ? "  \u25be" : "  \u25b8")
                  color: chipHover.hovered ? root.ink : root.secondary
                  font.pixelSize: 11
                }
                HoverHandler { id: chipHover; cursorShape: Qt.PointingHandCursor }
                MouseArea {
                  id: chipArea
                  anchors.fill: parent
                  anchors.margins: -4
                  onClicked: detailPage.toggleTracing()
                }
                PwFocus {
                  inset: 0
                  focusKey: "ctl:tracing"
                  onActivated: detailPage.toggleTracing()
                }
              }
            }

            Text {
              width: parent.width
              elide: Text.ElideRight
              text: detailPage.t ? detailPage.t.name : ""
              color: root.ink
              font.pixelSize: 16
              font.weight: Font.DemiBold
            }

            // Section jumps: the diagram fills the viewport,
            // so the evidence below it is one press away.
            Row {
              visible: detailScroll.scrollable
              bottomPadding: 2
              spacing: 6
              Repeater {
                model: [{ w: "Path", k: "path" }, { w: "Hops", k: "hops" },
                        { w: "History", k: "history" }, { w: "Events", k: "events" }]
                Rectangle {
                  id: secChip
                  required property var modelData
                  function go() {
                    var k = modelData.k
                    detailScroll.scrollToItem(k === "path" ? secPath
                      : k === "hops" ? secHops
                      : k === "history" ? secHistory : secEvents)
                  }
                  // The section at the top of the view is marked.
                  property bool current: detailPage.currentSection === modelData.k
                  Accessible.role: Accessible.Button
                  Accessible.name: "Jump to " + modelData.w
                  Accessible.onPressAction: go()
                  width: secLabel.implicitWidth + 18
                  height: 22
                  radius: 11
                  color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b,
                    secArea.pressed ? 0.12 : current ? 0.12
                    : secHover.hovered ? 0.07 : 0.03)
                  border.width: 1
                  border.color: current ? Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.35)
                    : root.hairline
                  Text {
                    id: secLabel
                    anchors.centerIn: parent
                    text: secChip.modelData.w
                    color: secHover.hovered || secChip.current ? root.ink : root.secondary
                    font.pixelSize: 11
                    font.weight: secChip.current ? Font.DemiBold : Font.Normal
                  }
                  HoverHandler { id: secHover; cursorShape: Qt.PointingHandCursor }
                  MouseArea { id: secArea; anchors.fill: parent; onClicked: secChip.go() }
                  PwFocus {
                    inset: 0
                    focusKey: "sec:" + secChip.modelData.k
                    onActivated: secChip.go()
                  }
                }
              }
            }
        }

        PwScroll {
          id: detailScroll
          width: parent.width
          // Clamped: on a very short screen the viewport keeps a usable
          // minimum and the panel caps the rest.
          maxHeight: Math.max(100, root.maxBodyH - detailRail.height
            - detailPage.spacing - 6)
          spacing: 12

          Column {
            id: detailHeader
            width: parent ? parent.width : 0
            spacing: 8

            Rectangle {
              visible: !!pathService && pathService.stale
              width: parent.width
              height: Math.max(32, staleText.implicitHeight + 16)
              radius: 4
              color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.05)
              Row {
                anchors.fill: parent
                anchors.leftMargin: 8
                spacing: 8
                PwStateGlyph {
                  anchors.verticalCenter: parent.verticalCenter
                  status: "unknown"
                }
                Text {
                  id: staleText
                  width: parent.width - 26
                  anchors.verticalCenter: parent.verticalCenter
                  wrapMode: Text.WordWrap
                  text: "Data stale \u00b7 last update " + root.staleAgeText()
                  color: root.secondary
                  font.pixelSize: 11
                }
              }
            }

            Column {
              width: parent.width
              spacing: 2
              Text {
                width: parent.width
                elide: Text.ElideRight
                text: {
                  var t = detailPage.t
                  if (!t) return ""
                  var parts = [t.host === "auto"
                    ? "gateway " + (t.hops && t.hops.length > 0
                      && t.hops[0].host ? t.hops[0].host : "(auto)")
                    : t.host]
                  if (t.endpoint_ip && t.endpoint_ip !== t.host
                      && t.host !== "auto")
                    parts.push(t.endpoint_ip)
                  if (root.isTcp(t)) parts.push("tcp/" + root.tcpPort(t))
                  return parts.join(" · ")
                }
                color: root.secondary
                font.pixelSize: 12
              }
            }

            // The status word only: the verdict box below
            // carries the explanation, so it isn't said twice.
            Flow {
              visible: !!detailPage.t
              width: parent.width
              spacing: 6
              property var ps: root.pathStatus(detailPage.t)
              PwStateGlyph {
                height: 16
                status: parent.ps.glyph
                size: 9
              }
              Text {
                height: 16
                verticalAlignment: Text.AlignVCenter
                text: detailPage.t && detailPage.t.notYetMonitored ? "pending" : parent.ps.word
                color: parent.ps.kind === "incident" || parent.ps.kind === "ok"
                  ? root.stateText(detailPage.t ? detailPage.t.state : "")
                  : root.ink
                font.pixelSize: 12
                font.weight: Font.DemiBold
              }
              Text {
                height: 16
                verticalAlignment: Text.AlignVCenter
                text: {
                  var parts = root.statusParts(detailPage.t)
                  return parts.length ? "· " + parts.join(" · ") : ""
                }
                color: root.secondary
                font.pixelSize: 12
              }
            }

            Text {
              visible: text !== "" && !detailPage.tracingOpen
              width: parent.width
              wrapMode: Text.WordWrap
              text: root.engineNotice(detailPage.t)
              color: noticeHover.hovered ? root.ink : root.secondary
              font.pixelSize: 11
              HoverHandler { id: noticeHover; cursorShape: Qt.PointingHandCursor }
              MouseArea { anchors.fill: parent; onClicked: detailPage.toggleTracing() }
            }

            Rectangle {
              id: tracingBox
              property var info: root.tracingInfo(detailPage.t)
              visible: detailPage.tracingOpen && !!detailPage.t
              width: parent.width
              height: tracingCol.implicitHeight + 20
              radius: 4
              color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.05)
              border.width: 1
              border.color: root.hairline
              Column {
                id: tracingCol
                x: 10; y: 10
                width: parent.width - 20
                spacing: 6
                Text {
                  text: tracingBox.info.title
                  color: root.ink
                  font.pixelSize: 12
                  font.weight: Font.DemiBold
                }
                Repeater {
                  model: tracingBox.info.body
                  Text {
                    required property var modelData
                    width: tracingCol.width
                    wrapMode: Text.WordWrap
                    text: modelData
                    color: root.secondary
                    font.pixelSize: 11
                  }
                }
                Rectangle {
                  visible: tracingBox.info.fix !== ""
                  width: parent.width
                  height: fixText.implicitHeight + 14
                  radius: 4
                  color: Qt.rgba(0, 0, 0, 0.18)
                  TextEdit {
                    id: fixText
                    x: 8; y: 7
                    width: parent.width - 16
                    readOnly: true
                    selectByMouse: true
                    wrapMode: TextEdit.WrapAnywhere
                    text: tracingBox.info.fix
                    color: root.ink
                    font.family: "monospace"
                    font.pixelSize: 11
                  }
                }
                PwButton {
                  visible: tracingBox.info.fix !== ""
                  label: copiedTimer.running ? "\u2713 Copied" : "Copy command"
                  focusKey: "ctl:copyfix"
                  onClicked: { root.copyText(tracingBox.info.fix); copiedTimer.restart() }
                  Timer { id: copiedTimer; interval: 1600 }
                }
              }
            }

            // Three columns; stacked rows with the note beside the
            // number when compact.
            Flow {
              width: parent.width
              spacing: root.compact ? 8 : 12
              Repeater {
                model: root.statCells(detailPage.t)
                Column {
                  id: statCell
                  required property var modelData
                  // Compact keeps three columns: label and
                  // value only, the note on hover — stacking them
                  // pushed the route half a panel down.
                  width: (detailHeader.width - (root.compact ? 16 : 24)) / 3
                  spacing: root.compact ? 1 : 3
                  PwSectionLabel {
                    width: parent.width
                    wrapMode: Text.WordWrap
                    text: statCell.modelData.label
                  }
                  Flow {
                    width: parent.width
                    spacing: 3
                    Text {
                      id: statValue
                      width: Math.min(implicitWidth, parent.width)
                      elide: Text.ElideRight
                      text: statCell.modelData.value
                      color: root.ink
                      font.pixelSize: root.compact ? 16 : 20
                      font.weight: Font.Medium
                    }
                    Text {
                      visible: !root.compact
                      width: parent.width
                      text: statCell.modelData.sub || " "
                      color: root.secondary
                      font.pixelSize: 11
                      elide: Text.ElideRight
                    }
                  }
                  HoverHandler { id: statHover; enabled: root.compact }
                  ToolTip {
                    visible: root.compact && statHover.hovered
                      && !!statCell.modelData.sub
                    delay: 300
                    text: statCell.modelData.sub || ""
                  }
                  Accessible.role: Accessible.StaticText
                  Accessible.name: statCell.modelData.label + ", " + statCell.modelData.value
                    + (statCell.modelData.sub ? ", " + statCell.modelData.sub : "")
                }
              }
            }

            // Verdict: an incident gets a tinted callout with the
            // diagnosis and the ruler it was judged by; an evidence gap
            // gets a neutral note saying what is and isn't known.
            Rectangle {
              id: verdictBox
              property var t: detailPage.t
              property var ps: root.pathStatus(t)
              property bool incident: ps.kind === "incident"
              // The published (confirmed) state, matching the status line;
              // a raw sample one step worse is still being confirmed.
              property string vState: incident ? t.state : "unknown"
              visible: !!t && ps.kind !== "ok"
              width: parent.width
              height: verdictCol.implicitHeight + 16
              radius: 4
              color: incident ? root.stateColorA(vState, 0.10)
                : Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.05)
              Row {
                anchors.fill: parent
                anchors.margins: 8
                spacing: 8
                PwStateGlyph {
                  anchors.verticalCenter: parent.verticalCenter
                  status: verdictBox.vState
                }
                Column {
                  id: verdictCol
                  width: parent.width - 26
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: 2
                  Text {
                    width: parent.width
                    wrapMode: Text.WordWrap
                    text: {
                      var t = verdictBox.t
                      if (!t) return ""
                      var ps = verdictBox.ps
                      if (ps.kind === "incident") {
                        var wh = t.worst_hop
                        if (wh) {
                          // Per-hop loss names its instrument.
                          var why = root.displayReason(wh.reason)
                          var pm = /([0-9.]+)%/.exec(wh.reason || "")
                          if (wh.kind === "forward_loss" && pm)
                            why = "probe loss " + pm[1] + "%"
                              + (root.engineChip(t) === "Trippy" ? " (Trippy)" : "")
                          return (wh.ttl !== null && wh.ttl !== undefined
                              ? "Hop " + wh.ttl : "Endpoint")
                            + (wh.host && wh.host !== t.host ? " · " + wh.host : "")
                            + " · " + why
                        }
                        return t.state === "down" ? "Endpoint down"
                          : "Endpoint is the problem — every hop is clean"
                      }
                      if (t.notYetMonitored)
                        return "Starts on the next cycle"
                      if (ps.kind === "recheck")
                        return ps.line || "First measurement in progress"
                      if (t.endpoint_state === "ok")
                        return "Endpoint responding — route not confirmed"
                      return ps.line
                    }
                    color: root.ink
                    font.pixelSize: 12
                    font.weight: Font.DemiBold
                  }
                  Text {
                    visible: text !== ""
                    width: parent.width
                    wrapMode: Text.WordWrap
                    text: {
                      var t = verdictBox.t
                      if (!t) return ""
                      var ps = verdictBox.ps
                      if (ps.kind === "incident") {
                        var cap = root.incidentCaption(t)
                        if (t.worst_hop && t.worst_hop.kind === "forward_loss") {
                          var ev = root.endpointEvidence(t)
                          if (ev) cap += (cap ? ". " : "") + ev
                        }
                        return cap
                      }
                      if (t.notYetMonitored)
                        return "This path is saved and waiting for its first measurements."
                      if (ps.word === "measuring")
                        return "Pathwatch just started; the first probe cycle is running."
                    if (ps.kind === "recheck" && !t.recheck) {
                        if (t.endpoint_state === "unknown")
                          return "A new reading counts once a second sample agrees — the endpoint is sampled every cycle."
                        var every = pathService && pathService.configLoaded
                          && pathService.config.tracepath_every_cycles
                          ? pathService.config.tracepath_every_cycles : 5
                        return "Route findings count once a second trace agrees. Traces run every "
                          + every + " cycles, or sooner after a route change."
                      }
                      if (ps.kind === "recheck")
                        return "Measurements restarted at "
                          + root.hhmm(t.recheck.since)
                          + " after a gap in sampling. Fresh results arrive over the next cycles."
                      if (t.route_status === "stale")
                        return "The last trace couldn't run, so the route shown is from "
                          + root.hhmm(t.route ? t.route.discovered_at : "")
                          + " and isn't counted. Path health stays unconfirmed until a trace succeeds."
                      if (t.route_status === "unavailable")
                        return "No trace has succeeded for this path yet."
                      return ""
                    }
                    color: root.secondary
                    font.pixelSize: 11
                  }
                  // The finding is one step away.
                  Text {
                    id: showHopLink
                    property var ttl: verdictBox.incident && verdictBox.t
                      && verdictBox.t.worst_hop ? verdictBox.t.worst_hop.ttl : null
                    visible: ttl !== null && ttl !== undefined
                    topPadding: 2
                    text: "Show hop " + ttl + " \u203a"
                    Accessible.role: Accessible.Link
                    Accessible.name: "Show hop " + ttl
                    Accessible.onPressAction: detailPage.revealHop(ttl)
                    color: showHopHover.hovered ? root.ink
                      : root.stateText(verdictBox.vState)
                    font.pixelSize: 11
                    font.weight: Font.DemiBold
                    HoverHandler { id: showHopHover; cursorShape: Qt.PointingHandCursor }
                    MouseArea {
                      anchors.fill: parent
                      anchors.margins: -4
                      onClicked: detailPage.revealHop(showHopLink.ttl)
                    }
                    PwFocus {
                      focusKey: "ctl:showhop"
                      onActivated: detailPage.revealHop(showHopLink.ttl)
                    }
                  }
                }
              }
            }
            Text {
              visible: !!detailPage.t && !verdictBox.visible
              width: parent.width
              text: "Every segment and the endpoint are within threshold."
              color: root.secondary
              font.pixelSize: 12
            }

          }

            // Orthogonal path diagram (v3): three hops per flight,
            // serpentine. The path runs horizontally, turns a rounded
            // 90-degree elbow into a side channel, drops to the next
            // flight and runs back. Name + IP centered under each
            // circle; the latency each leg added rides on its link.
            Column {
              id: secPath
              width: parent.width
              spacing: 4
              Row {
                width: parent.width
                Text { text: "PATH"; color: root.tertiary; font.pixelSize: 10; font.weight: Font.Medium; font.letterSpacing: 0.6 }
                Item { width: parent.width - 260; height: 1 }
                Text {
                  text: {
                    var t = detailPage.t
                    if (!t || !t.route) return "latency rides on each link"
                    var parts = []
                    if (t.hops) parts.push(t.hops.length === 1
                      ? "1 hop" : t.hops.length + " hops")
                    if (t.route.stale) parts.push("route stale")
                    else if (t.route.age_cycles !== null
                             && t.route.age_cycles !== undefined)
                      parts.push(t.route.age_cycles <= 0
                        ? "route fresh"
                        : t.route.age_cycles === 1
                          ? "route 1 cycle old"
                          : "route " + t.route.age_cycles + " cycles old")
                    if (t.route.reached === false && t.hops
                        && t.hops.length > 0)
                      parts.push("not reached")
                    return parts.join(" · ")
                  }
                  width: 232
                  elide: Text.ElideRight
                  horizontalAlignment: Text.AlignRight
                  color: root.secondary
                  font.pixelSize: 11
                }
              }
              Item {
                id: stairBox
                width: parent.width
                height: detailPage.stairFlights() * detailPage.flightH + 4
                onWidthChanged: stairCanvas.requestPaint()
                onHeightChanged: stairCanvas.requestPaint()
                // One quiet surface under the whole diagram;
                // per-flight slabs made the route feel segmented.
                Rectangle {
                  anchors.fill: parent
                  radius: 8
                  color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.025)
                }
                Canvas {
                  id: stairCanvas
                  anchors.fill: parent
                  property var nodesWatch: detailPage.stairNodes()
                  onNodesWatchChanged: requestPaint()
                  onPaint: {
                    var ctx = getContext("2d")
                    ctx.clearRect(0, 0, width, height)
                    var nodes = detailPage.stairNodes()
                    var t = detailPage.t
                    var hops = t ? (t.hops || []) : []
                    for (var i = 1; i < nodes.length; i++) {
                      var a = detailPage.stairGeom(i - 1)
                      var b = detailPage.stairGeom(i)
                      var cur = nodes[i]
                      var dashed = cur.kind === "silent"
                        || nodes[i - 1].kind === "silent"
                      // Link grammar: healthy is a present
                      // 2.5 px at 90% state color (thinner or fainter
                      // links read as black over the dark surface).
                      // Degraded stays louder at 3 px full color;
                      // silent stays dashed neutral; a terminal link
                      // to a destination the trace never reached is
                      // dotted neutral — measured, not confirmed.
                      var linkDegraded = cur.state === "warn"
                        || cur.state === "crit" || cur.state === "down"
                      var notReached = cur.kind === "dst" && t && t.route
                        && t.route.reached === false
                      if (dashed) {
                        ctx.setLineDash([4, 5])
                        ctx.lineWidth = 1.5
                        ctx.strokeStyle = "#999999"
                      } else if (notReached) {
                        ctx.setLineDash([2, 4])
                        ctx.lineWidth = 1.5
                        ctx.strokeStyle = Qt.rgba(root.ink.r, root.ink.g,
                          root.ink.b, 0.55).toString()
                      } else if (linkDegraded) {
                        ctx.setLineDash([])
                        ctx.lineWidth = 3
                        ctx.strokeStyle = root.stateColor(cur.state).toString()
                      } else {
                        ctx.setLineDash([])
                        ctx.lineWidth = 2.5
                        // The alpha rides on globalAlpha, never on
                        // a rebuilt color: stateColor() returns a
                        // string, whose components cannot feed
                        // Qt.rgba() (that construction yields black).
                        ctx.globalAlpha = 0.9
                        ctx.strokeStyle = root.stateColor(cur.state).toString()
                      }
                      ctx.beginPath()
                      if (b.compact) {
                        ctx.moveTo(a.cx, a.cy + 13)
                        ctx.lineTo(b.cx, b.cy - 13)
                        ctx.stroke()
                        ctx.globalAlpha = 1
                        ctx.setLineDash([])
                        if (cur.kind !== "silent")
                          detailPage.drawSegPill(ctx, a.cx, (a.cy + b.cy) / 2,
                            cur.hop, cur.state,
                            cur.hop
                              ? root.segSpan(hops, cur.hop.ttl) > 0
                              : false)
                      } else if (a.flight === b.flight) {
                        var dir = b.cx > a.cx ? 1 : -1
                        ctx.moveTo(a.cx + 13 * dir, a.cy)
                        ctx.lineTo(b.cx - 13 * dir, b.cy)
                        ctx.stroke()
                        ctx.globalAlpha = 1
                        ctx.setLineDash([])
                        if (cur.kind !== "silent")
                          detailPage.drawSegPill(ctx, (a.cx + b.cx) / 2,
                            a.cy, cur.hop, cur.state,
                            cur.hop
                              ? root.segSpan(hops, cur.hop.ttl) > 0
                              : false)
                      } else {
                        var s = a.col === 2 ? 1 : -1
                        var chan = s > 0 ? b.chanR : b.chanL
                        var ex = a.cx + 13 * s
                        var en = b.cx + 13 * s
                        ctx.moveTo(ex, a.cy)
                        ctx.lineTo(chan - 10 * s, a.cy)
                        ctx.quadraticCurveTo(chan, a.cy, chan, a.cy + 10)
                        ctx.lineTo(chan, b.cy - 10)
                        ctx.quadraticCurveTo(chan, b.cy, chan - 10 * s, b.cy)
                        ctx.lineTo(en, b.cy)
                        ctx.stroke()
                        ctx.globalAlpha = 1
                        ctx.setLineDash([])
                        if (cur.kind !== "silent")
                          detailPage.drawSegPill(ctx, (chan + en) / 2,
                            b.cy, cur.hop, cur.state,
                            cur.hop
                              ? root.segSpan(hops, cur.hop.ttl) > 0
                              : false)
                      }
                    }
                  }
                }
                Repeater {
                  id: stairRep
                  model: detailPage.stairNodes()
                  Item {
                    id: stairRow
                    required property var modelData
                    required property int index
                    property var node: modelData
                    property var g: detailPage.stairGeom(index)
                    // Node emphasis: healthy nodes are quiet
                    // outlines with state-colored TTLs; degraded nodes
                    // fill solid and earn the halo. Emphasis is
                    // something a problem gets, not the default.
                    property bool degraded: node.state === "warn"
                      || node.state === "crit" || node.state === "down"
                    width: stairBox.width
                    height: detailPage.flightH
                    y: g.flight * detailPage.flightH
                    Rectangle {
                      visible: node.kind === "hop" && stairRow.degraded
                      x: g.cx - 17; y: 7
                      width: 34; height: 34; radius: 17
                      color: root.stateColor(node.state)
                      opacity: 0.12
                    }
                    Rectangle {
                      visible: node.kind === "dst" && stairRow.degraded
                      x: g.cx - 16; y: 8
                      width: 32; height: 32; radius: 5
                      rotation: 45
                      color: root.stateColor(node.state)
                      opacity: 0.12
                    }
                    Rectangle {
                      x: g.cx - (node.kind === "silent" ? 12 : 13)
                      y: node.kind === "silent" ? 12 : 11
                      width: node.kind === "silent" ? 24 : 26
                      height: width
                      radius: node.kind === "dst" ? 4
                        : node.kind === "silent" ? 12 : 13
                      rotation: node.kind === "dst" ? 45 : 0
                      color: node.kind === "silent" ? "transparent"
                        : node.kind === "src" ? "#0072B2"
                        : stairRow.degraded
                          ? root.stateColor(node.state) : "transparent"
                      border.width: node.kind === "silent" ? 1 : 1.5
                      border.color: node.kind === "silent" ? root.muted
                        : (stairRow.degraded || node.kind === "src")
                          ? Qt.rgba(0, 0, 0, 0.45)
                          : root.stateColor(node.state)
                      Text {
                        anchors.centerIn: parent
                        rotation: -parent.rotation
                        text: node.kind === "src" ? "PC" : node.ttl
                        color: node.kind === "src" ? "#ffffff"
                          : stairRow.degraded ? "#10231b"
                          : root.stateColor(node.state)
                        font.pixelSize: node.kind === "src" ? 9 : 11
                        font.weight: Font.DemiBold
                      }
                    }
                    Rectangle {
                      visible: node.kind === "dst" && !stairRow.degraded
                      x: g.cx - 3; y: 21
                      width: 6; height: 6; radius: 3
                      color: root.stateColor(node.state)
                    }
                    // Health badge: node shape says router or
                    // destination; this shared glyph says warning,
                    // critical or down, so the finding reads without
                    // telling amber from orange. Healthy nodes stay
                    // unbadged.
                    Rectangle {
                      visible: stairRow.degraded && node.kind !== "silent"
                      x: g.cx + 7; y: 1
                      width: 15; height: 15; radius: 7.5
                      color: Color.popups.background
                      PwStateGlyph {
                        anchors.centerIn: parent
                        status: node.state
                        size: 9
                      }
                    }
                    // "Show hop" marker: a ring that fades out.
                    Rectangle {
                      id: flashRing
                      property bool on: detailPage.flashTtl !== null && !!node.hop
                        && node.hop.ttl === detailPage.flashTtl
                      x: g.cx - 22; y: 2
                      width: 44; height: 44; radius: 22
                      color: "transparent"
                      border.width: 2
                      border.color: root.ink
                      opacity: on ? (detailPage.flashing ? 0.9 : 0.35) : 0
                      Behavior on opacity { NumberAnimation { duration: 400 } }
                    }
                    Text {
                      x: g.labelX; width: g.labelW
                      y: !g.compact ? 41 : (node.sub || node.ip) ? 8 : 16
                      horizontalAlignment: g.compact ? Text.AlignLeft
                        : Text.AlignHCenter
                      text: node.label
                      color: node.kind === "silent" ? root.tertiary : root.ink
                      font.pixelSize: 12
                      font.bold: node.named || node.kind === "src"
                        || node.kind === "dst"
                      // Labels are pre-shortened (PwLabels); right
                      // elision is only the last resort.
                      elide: Text.ElideRight
                    }
                    Text {
                      x: g.labelX; y: g.compact ? 24 : 56; width: g.labelW
                      horizontalAlignment: g.compact ? Text.AlignLeft
                        : Text.AlignHCenter
                      text: node.sub
                      color: root.secondary
                      font.pixelSize: 11
                      elide: Text.ElideRight
                    }
                    Text {
                      x: g.labelX; width: g.labelW
                      y: !g.compact ? 72 : node.sub ? 40 : 24
                      horizontalAlignment: g.compact ? Text.AlignLeft
                        : Text.AlignHCenter
                      // Compact rows carry the RTT on the address line.
                      text: g.compact && node.cum
                        ? (node.ip ? node.ip + " \u00b7 " : "") + node.cum
                        : node.ip
                      color: root.secondary
                      font.pixelSize: 11
                      elide: Text.ElideMiddle
                    }
                    // Full reverse name on hover; the hop table below
                    // carries it for keyboard users.
                    MouseArea {
                      id: nodeHover
                      x: g.labelX; y: 0; width: g.labelW
                      height: g.compact ? 60 : 104
                      hoverEnabled: node.full !== ""
                      acceptedButtons: Qt.NoButton
                    }
                    ToolTip {
                      visible: nodeHover.containsMouse
                      delay: 400
                      text: node.full + (node.ip ? "\n" + node.ip : "")
                    }
                    Text {
                      visible: !g.compact
                      x: g.labelX; y: 87; width: g.labelW
                      horizontalAlignment: Text.AlignHCenter
                      text: node.cum
                      color: root.secondary
                      font.pixelSize: 11
                      elide: Text.ElideMiddle
                    }
                  }
                }
              }
              Column {
                width: parent.width
                spacing: 4
                topPadding: 2
                // Current measurement limits stay visible; reference
                // material folds away.
                Text {
                  visible: text !== ""
                  width: parent.width
                  wrapMode: Text.WordWrap
                  text: detailPage.t && (detailPage.t.engine || "tier0") !== "tier1"
                    ? "Basic tracing: one sample per hop, so per-hop loss isn't measured — endpoint loss is the loss that counts."
                    : ""
                  color: root.secondary
                  font.pixelSize: 11
                }
                Text {
                  text: (detailPage.legendOpen ? "▾" : "▸") + "  How to read this path"
                  color: legendHover.hovered ? root.ink : root.secondary
                  font.pixelSize: 11
                  HoverHandler { id: legendHover; cursorShape: Qt.PointingHandCursor }
                  MouseArea {
                    anchors.fill: parent
                    anchors.margins: -4
                    onClicked: detailPage.legendOpen = !detailPage.legendOpen
                  }
                  PwFocus { onActivated: detailPage.legendOpen = !detailPage.legendOpen }
                }
                Text {
                  visible: detailPage.legendOpen
                  width: parent.width
                  wrapMode: Text.WordWrap
                  lineHeight: 1.15
                  text: "Each link label is the latency that leg added (segment Δ); a * marks an estimate across hops that didn't reply.\n"
                    + "A small gray ring is a silent hop. The dashed links around it are never counted against health on their own — routers often ignore probes.\n"
                    + "A dotted final link means the trace didn't reach the destination; the destination was measured separately by ping or TCP.\n"
                    + "Basic tracing uses tracepath and ping (Tier 0). With Trippy installed, Pathwatch measures loss at every hop (Tier 1); a hop's loss counts only when the destination confirms it."
                  color: root.secondary
                  font.pixelSize: 11
                }
              }
            }

// Hop table (traceroute-style), worst hop washed, capped viewport.
        Column {
          id: secHops
          width: parent.width
          spacing: 2
          // Header and rows are Flows: compact puts the host on its own
          // line and the numbers on an indented second.
          Flow {
            width: parent.width
            Text { width: 28; text: "TTL"; color: root.tertiary; font.pixelSize: 10; font.weight: Font.Medium; font.letterSpacing: 0.6; horizontalAlignment: Text.AlignRight }
            Text { width: root.compact ? parent.width - 28 : parent.width - 28 - 56 - 60 - 100 - 66; text: "  HOST"; color: root.tertiary; font.pixelSize: 10; font.weight: Font.Medium; font.letterSpacing: 0.6 }
            Item { visible: root.compact; width: root.hopCols.ind; height: 1 }
            Text { width: root.hopCols.rtt; text: "RTT"; color: root.tertiary; font.pixelSize: 10; font.weight: Font.Medium; font.letterSpacing: 0.6; horizontalAlignment: Text.AlignRight }
            Text { width: root.hopCols.seg; text: "SEGMENT"; color: root.tertiary; font.pixelSize: 10; font.weight: Font.Medium; font.letterSpacing: 0.6; horizontalAlignment: Text.AlignRight }
            Text { width: root.hopCols.loss; text: "LOSS"; color: root.tertiary; font.pixelSize: 10; font.weight: Font.Medium; font.letterSpacing: 0.6; horizontalAlignment: Text.AlignRight }
            Text { width: root.hopCols.state; text: "  STATE"; color: root.tertiary; font.pixelSize: 10; font.weight: Font.Medium; font.letterSpacing: 0.6 }
          }
          Flickable {
            width: parent.width
            // Rows grow when a full reverse name wraps.
            height: hopColumn.implicitHeight
            contentWidth: width
            contentHeight: hopColumn.implicitHeight
            clip: true
            Column {
              id: hopColumn
              width: parent.width
              Repeater {
                model: detailPage.hopRows()
                Rectangle {
                  id: hopRow
                  required property var modelData
                  property var row: modelData
                  property var hop: modelData.hop
                  // Named and multi-address hops open to the full
                  // reverse name and every address.
                  property bool expandable: !row.run && hop.responded
                    && (!!hop.name || (hop.hosts && hop.hosts.length > 1))
                  property bool expanded: expandable
                    && !!detailPage.openHops[hop.ttl]
                  Accessible.role: row.run || expandable ? Accessible.Button : Accessible.Row
                  Accessible.name: (row.run ? "Hops " + row.from + " to " + row.to
                      + ", " + row.count + " hops did not reply"
                      : "Hop " + hop.ttl + ", " + (hop.responded
                        ? (hop.name || hop.host) : "no reply"))
                    + (hop.rtt_avg_ms !== null && hop.rtt_avg_ms !== undefined
                       ? ", " + Math.round(hop.rtt_avg_ms) + " ms" : "")
                    + (hop.state && hop.state !== "ok" ? ", " + root.stateWord(hop.state) : "")
                  Accessible.description: row.run ? (row.open ? "expanded" : "collapsed")
                    : expandable ? (expanded ? "expanded" : "collapsed") : ""
                  Accessible.onPressAction: toggle()
                  function toggle() {
                    if (row.run)
                      detailPage.openRuns = detailPage.toggleKey(detailPage.openRuns, row.from)
                    else if (expandable)
                      detailPage.openHops = detailPage.toggleKey(detailPage.openHops, hop.ttl)
                  }
                  property bool isWorst: !!detailPage.t
                    && !!detailPage.t.worst_hop
                    && detailPage.t.worst_hop.ttl !== null
                    && detailPage.t.worst_hop.ttl !== undefined
                    && hop.ttl === detailPage.t.worst_hop.ttl
                  width: parent ? parent.width : 0
                  height: Math.max(20, hopFlow.implicitHeight)
                  color: detailPage.flashTtl !== null && hop.ttl === detailPage.flashTtl
                    ? Qt.rgba(root.ink.r, root.ink.g, root.ink.b,
                              detailPage.flashing ? 0.14 : 0.07)
                    : isWorst
                    ? root.stateColorA(hop.state, 0.12)
                    : hopHover.hovered && (row.run || expandable)
                      ? Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.04)
                      : "transparent"
                  HoverHandler {
                    id: hopHover
                    cursorShape: hopRow.row.run || hopRow.expandable
                      ? Qt.PointingHandCursor : Qt.ArrowCursor
                  }
                  MouseArea {
                    anchors.fill: parent
                    enabled: hopRow.row.run || hopRow.expandable
                    onClicked: hopRow.toggle()
                  }
                  PwFocus {
                    visible: hopRow.row.run || hopRow.expandable
                    inset: 0
                    focusKey: "hop:" + (hopRow.row.run ? "run" : "") + hopRow.hop.ttl
                    onActivated: hopRow.toggle()
                  }
                  Flow {
                    id: hopFlow
                    width: parent.width
                    Text {
                      width: 28
                      // Wide rows center on a wrapped host.
                      height: root.compact ? 20 : Math.max(20, hopName.height)
                      verticalAlignment: Text.AlignVCenter
                      text: hopRow.row.run ? hopRow.row.from + "\u2013" + hopRow.row.to
                        : hop.ttl
                      color: root.secondary
                      font.pixelSize: 11
                      horizontalAlignment: Text.AlignRight
                    }
                    Text {
                      id: hopName
                      width: root.compact ? parent.width - 28
                        : parent.width - 28 - 56 - 60 - 100 - 66
                      topPadding: 3
                      bottomPadding: 3
                      leftPadding: 8
                      text: {
                        var r = hopRow.row
                        if (r.run)
                          return r.count + " hops did not reply  "
                            + (r.open ? "\u25be" : "\u25b8")
                        if (!hop.responded) return "* * *"
                        // Opened: the full reverse name and every
                        // address this hop answered from (ECMP).
                        if (hopRow.expanded)
                          return (hop.name ? hop.name + "\n" : "")
                            + (hop.hosts && hop.hosts.length
                               ? hop.hosts.join(", ") : hop.host)
                        // Closed: the diagram's label plus its first
                        // detail ("ISP site02 · ccr31", "ISP · site"),
                        // so neighbouring hops of one operator
                        // stay distinguishable; the rest opens
                        // with the row.
                        var s = hop.host
                        if (hop.name) {
                          var lab = PwLabels.router(hop.name)
                          s = lab.primary + (lab.secondary
                            ? " \u00b7 " + lab.secondary.split(" \u00b7 ")[0] : "")
                        }
                        if (hop.hosts && hop.hosts.length > 1)
                          s += "  +" + (hop.hosts.length - 1) + " more"
                        return s
                      }
                      color: hop.responded ? root.ink : root.secondary
                      font.pixelSize: 11
                      wrapMode: hopRow.expanded ? Text.WrapAnywhere : Text.NoWrap
                      elide: hopRow.expanded ? Text.ElideNone : Text.ElideRight
                    }
                    Item { visible: root.compact; width: root.hopCols.ind; height: 20 }
                    Text {
                      width: root.hopCols.rtt
                      height: root.compact ? 20 : Math.max(20, hopName.height)
                      verticalAlignment: Text.AlignVCenter
                      text: hop.rtt_avg_ms === null
                        || hop.rtt_avg_ms === undefined
                        ? "—" : Math.round(hop.rtt_avg_ms) + " ms"
                      color: root.ink
                      font.pixelSize: 11
                      horizontalAlignment: Text.AlignRight
                    }
                    Text {
                      width: root.hopCols.seg
                      height: root.compact ? 20 : Math.max(20, hopName.height)
                      verticalAlignment: Text.AlignVCenter
                      text: {
                        if (hop.segment_ms === null
                            || hop.segment_ms === undefined) return "—"
                        var s = "+" + Math.round(hop.segment_ms) + " ms"
                        if (detailPage.t
                            && root.segSpan(detailPage.t.hops, hop.ttl) > 0)
                          s += " *"
                        return s
                      }
                      color: (hop.state === "warn" || hop.state === "crit")
                        ? root.stateText(hop.state) : root.ink
                      font.pixelSize: 11
                      font.bold: hop.state === "warn" || hop.state === "crit"
                      horizontalAlignment: Text.AlignRight
                    }
                    Row {
                      width: root.hopCols.loss
                      height: root.compact ? 20 : Math.max(20, hopName.height)
                      spacing: 4
                      layoutDirection: Qt.RightToLeft
                      Text {
                        anchors.verticalCenter: parent.verticalCenter
                        text: {
                          // Tier 1: the measured loss always shows,
                          // at full reading weight — the
                          // number is the measurement; the qualifier
                          // rides beside it as a smaller, lighter tag.
                          if (hop.loss_pct === null
                              || hop.loss_pct === undefined) return "—"
                          return Math.round(hop.loss_pct) + "%"
                        }
                        color: {
                          if (hop.loss_pct === null
                              || hop.loss_pct === undefined)
                            return root.secondary
                          if (hop.loss_pct > 0
                              && hop.loss_status === "confirmed"
                              && (hop.state === "warn"
                                  || hop.state === "crit"))
                            return root.stateText(hop.state)
                          return root.secondary
                        }
                        font.pixelSize: 11
                        font.bold: hop.loss_pct > 0
                          && hop.loss_status === "confirmed"
                          && (hop.state === "warn" || hop.state === "crit")
                      }
                      Text {
                        anchors.verticalCenter: parent.verticalCenter
                        // Unconfirmed/unknown loss carries its word
                        // beside the number, so a router rate-limit
                        // mirage can never pose as path loss.
                        text: {
                          if (!hop.loss_pct) return ""
                          if (hop.loss_status === "unconfirmed")
                            return "unconfirmed"
                          if (hop.loss_status === "unknown")
                            return "unknown"
                          return ""
                        }
                        visible: text !== ""
                        color: root.secondary
                        font.pixelSize: 10
                      }
                    }
                    Row {
                      width: root.hopCols.state
                      leftPadding: 8
                      height: root.compact ? 20 : Math.max(20, hopName.height)
                      spacing: 4
                      Rectangle {
                        visible: hop.state !== "ok"
                        // Same shape language as the List glyphs:
                        // diamond warn, square
                        // crit, hollow square down, circle otherwise —
                        // not a circle for every state.
                        width: 7; height: 7
                        radius: (hop.state === "warn"
                            || hop.state === "crit"
                            || hop.state === "down") ? 0 : 3.5
                        rotation: hop.state === "warn" ? 45 : 0
                        anchors.verticalCenter: parent.verticalCenter
                        color: (hop.responded && hop.state !== "down")
                          ? root.stateColor(hop.state) : "transparent"
                        border.width: hop.responded
                          ? (hop.state === "down" ? 1 : 0) : 1
                        border.color: (hop.responded
                            && hop.state === "down")
                          ? root.stateColor(hop.state) : root.muted
                      }
                      Text {
                        text: hop.state === "ok" ? "" : root.stateWord(hop.state)
                        color: root.stateText(hop.state)
                        font.pixelSize: 10
                        anchors.verticalCenter: parent.verticalCenter
                      }
                    }
                  }
                }
              }
            }
          }
          Text {
            visible: !!detailPage.t && root.anySegSpan(detailPage.t)
            text: "* segment spans silent hops — an estimate across an unobserved stretch"
            color: root.secondary
            font.pixelSize: 11
            wrapMode: Text.WordWrap
            width: parent.width
          }
          Text {
            visible: !!detailPage.t
              && (detailPage.t.engine || "tier0") === "tier1"
            text: "Loss counts against a hop only when the destination confirms it; unconfirmed loss is usually a router deprioritizing probes."
            color: root.secondary
            font.pixelSize: 11
            wrapMode: Text.WordWrap
            width: parent.width
          }
        }

        // History: a state band whose bar height carries severity
        // (ok low, warn mid, crit full, down hollow) and the endpoint
        // series under it — TCP handshake for TCP paths, ping RTT
        // otherwise, never both on one line.
        Column {
          id: secHistory
          width: parent.width
          spacing: 6
          Item {
            width: parent.width
            height: 14
            PwSectionLabel {
              anchors.left: parent.left
              text: {
                var cyc = (pathService && pathService.daemonInfo
                  && pathService.daemonInfo.cycle_seconds) || 60
                var min = Math.round(60 * cyc / 60)
                return "HISTORY \u00b7 LAST " + (min >= 120
                  ? Math.round(min / 60) + " H" : min + " MIN")
              }
            }
            Text {
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              text: root.detailHist().length
                + (root.detailHist().length === 1 ? " sample" : " samples")
              color: root.tertiary
              font.pixelSize: 11
            }
          }
          // The two tracks are named: the band is the path's
          // published health, the line the endpoint time.
          Flow {
            visible: root.detailHist().length >= 2
            width: parent.width
            spacing: 10
            Text {
              text: "Path health"
              color: root.secondary
              font.pixelSize: 11
            }
            Repeater {
              model: [{ s: "ok", w: "healthy" }, { s: "warn", w: "degraded" },
                      { s: "crit", w: "critical" }, { s: "down", w: "down" }]
              Row {
                required property var modelData
                spacing: 4
                PwStateGlyph {
                  anchors.verticalCenter: parent.verticalCenter
                  status: parent.modelData.s
                  size: 8
                }
                Text {
                  anchors.verticalCenter: parent.verticalCenter
                  text: parent.modelData.w
                  color: root.tertiary
                  font.pixelSize: 11
                }
              }
            }
          }
          Text {
            visible: root.detailHist().length < 2
            height: 32
            verticalAlignment: Text.AlignVCenter
            text: "History appears after two cycles · " + root.detailHist().length
              + (root.detailHist().length === 1 ? " sample so far" : " samples so far")
            color: root.secondary
            font.pixelSize: 11
          }
          Canvas {
            id: histCanvas
            visible: root.detailHist().length >= 2
            width: parent.width
            height: 128
            property var hist: root.detailHist()
            property string forId: detailPage.t ? detailPage.t.id : ""
            // Scale memory: grow at once, shrink only when the data
            // falls well below — the chart must not breathe every cycle.
            property real scaleMax: 0
            onForIdChanged: { scaleMax = 0; inspect = -1; requestPaint() }
            onHistChanged: requestPaint()
            onWidthChanged: requestPaint()
            onPaint: {
              var ctx = getContext("2d")
              var W = width, H = height
              ctx.clearRect(0, 0, W, H)
              var hist = root.detailHist()
              var n = hist.length
              if (n < 2) return
              var t = detailPage.t
              var key = root.isTcp(t) ? "tcp_ms" : "rtt_avg_ms"
              var thr = root.effectiveThresholds(t)
              var cyc = (pathService && pathService.daemonInfo
                && pathService.daemonInfo.cycle_seconds) || 60
              var ink = root.ink
              function rgba(c, a) { return Qt.rgba(c.r, c.g, c.b, a).toString() }

              var maxV = 0
              for (var i = 0; i < n; i++) {
                var v0 = hist[i][key]
                if (v0 !== null && v0 !== undefined) maxV = Math.max(maxV, v0)
              }
              var target = root.niceCeil(Math.max(20, maxV * 1.2))
              if (scaleMax <= 0 || target > scaleMax || target < scaleMax * 0.5)
                scaleMax = target
              var top = 38, bottom = H - 18
              function yFor(v) {
                return bottom - Math.min(1, v / scaleMax) * (bottom - top)
              }

              // Gaps in sampling (suspend, daemon down) break the series.
              var gapAfter = []
              for (var g = 0; g < n - 1; g++) {
                var a = Date.parse(hist[g].t), b = Date.parse(hist[g + 1].t)
                gapAfter.push(!isNaN(a) && !isNaN(b) && b - a > 3 * cyc * 1000)
              }

              // Horizontal position is time: 60 cycles of wall time end
              // at the latest snapshot ("now").
              var end = root.histEndMs(), win = root.histWindowMs()
              function xEnd(e) {
                var at = Date.parse(e.t)
                return W * (1 - (end - at) / win)
              }

              // State band: one cell per sample, ending at its time.
              var cellW = W / 60
              var cw = Math.max(1, cellW - 1)
              for (var j = 0; j < n; j++) {
                var x = xEnd(hist[j]) - cellW
                var st = hist[j].state
                var sc = Qt.color(root.stateColor(st))
                if (st === "ok") {
                  ctx.fillStyle = rgba(sc, 0.75)
                  ctx.fillRect(x, 9, cw, 4)
                } else if (st === "warn") {
                  ctx.fillStyle = sc.toString()
                  ctx.fillRect(x, 5, cw, 8)
                } else if (st === "crit") {
                  ctx.fillStyle = sc.toString()
                  ctx.fillRect(x, 0, cw, 13)
                } else if (st === "down") {
                  ctx.strokeStyle = sc.toString()
                  ctx.lineWidth = 1
                  ctx.strokeRect(x + 0.5, 0.5, cw - 1, 12)
                  ctx.fillStyle = sc.toString()
                  ctx.fillRect(x, 5.5, cw, 2)
                } else {
                  ctx.strokeStyle = "rgba(153,153,153,0.7)"
                  ctx.lineWidth = 1
                  ctx.strokeRect(x + 0.5, 9.5, Math.max(1, cw - 1), 3)
                }
              }

              // Series title, scale and baseline, with units.
              ctx.font = "11px sans-serif"
              ctx.fillStyle = rgba(ink, 0.74)
              ctx.fillText(root.isTcp(t) ? "TCP handshake \u00b7 ms"
                : "Endpoint ping \u00b7 ms", 0, 30)
              ctx.fillStyle = rgba(ink, 0.06)
              ctx.fillRect(0, bottom, W, 1)
              ctx.fillRect(0, top, W, 1)
              ctx.fillStyle = rgba(ink, 0.56)
              // The top of the scale is labelled; the baseline is 0
              // (a "0" there collided with the series' first point).
              ctx.fillText(Math.round(scaleMax) + " ms", 0, top + 12)

              // Thresholds, only when they fall inside the scale.
              var lines = []
              if (thr.crit <= scaleMax) lines.push({ v: thr.crit, s: "crit", w: "Critical" })
              if (thr.warn <= scaleMax) lines.push({ v: thr.warn, s: "warn", w: "Warning" })
              var lastLabelY = -100
              for (var li = 0; li < lines.length; li++) {
                var ly = Math.round(yFor(lines[li].v)) + 0.5
                var lc = Qt.color(root.stateColor(lines[li].s))
                ctx.setLineDash([4, 4])
                ctx.lineWidth = 1
                ctx.strokeStyle = rgba(lc, 0.55)
                ctx.beginPath(); ctx.moveTo(0, ly); ctx.lineTo(W, ly); ctx.stroke()
                ctx.setLineDash([])
                if (Math.abs(ly - lastLabelY) >= 11) {
                  var lbl = lines[li].w + " \u00b7 " + Math.round(lines[li].v) + " ms"
                  ctx.fillStyle = root.stateText(lines[li].s).toString()
                  ctx.fillText(lbl, W - ctx.measureText(lbl).width - 2, ly - 3)
                  lastLabelY = ly
                }
              }

              // Series: null samples and sampling gaps break the line.
              ctx.strokeStyle = rgba(ink, 0.85)
              ctx.lineWidth = 1.5
              ctx.beginPath()
              var pen = false, lastX = -1, lastY = -1
              for (var k = 0; k < n; k++) {
                var v = hist[k][key]
                var px = xEnd(hist[k]) - cellW / 2
                if (v === null || v === undefined) { pen = false; continue }
                var py = yFor(v)
                if (!pen) ctx.moveTo(px, py)
                else ctx.lineTo(px, py)
                pen = !gapAfter[k]
                lastX = px; lastY = py
              }
              ctx.stroke()
              if (lastX >= 0) {
                ctx.fillStyle = rgba(ink, 0.95)
                ctx.beginPath()
                ctx.arc(lastX, lastY, 2.5, 0, 2 * Math.PI)
                ctx.fill()
              }

              // Time axis: the window is fixed at 60 cycles, so a short
              // history reads as "not yet collected", not "not drawn".
              ctx.fillStyle = rgba(ink, 0.5)
              var span = Math.round(60 * cyc / 60)
              var leftLbl = span >= 120 ? Math.round(span / 60) + " h ago"
                : span + " min ago"
              ctx.fillText(leftLbl, 0, H - 2)
              ctx.fillText("now", W - ctx.measureText("now").width, H - 2)

              // Pause markers.
              ctx.setLineDash([2, 3])
              ctx.strokeStyle = rgba(ink, 0.35)
              for (var q = 0; q < gapAfter.length; q++) {
                if (!gapAfter[q]) continue
                var gx = Math.round(xEnd(hist[q])) + 0.5
                ctx.beginPath(); ctx.moveTo(gx, 0); ctx.lineTo(gx, bottom); ctx.stroke()
              }
              ctx.setLineDash([])
            }

            // Sample inspection: hover, or focus the chart and
            // use ←/→, to read one sample's time, health and value.
            property int inspect: -1
            Accessible.role: Accessible.Chart
            Accessible.name: "History, last " + root.detailHist().length + " samples"
            Accessible.description: inspect >= 0 ? inspectText()
              : "Use left and right arrows to read samples"
            function sampleX(e) {
              var at = Date.parse(e.t)
              return width * (1 - (root.histEndMs() - at) / root.histWindowMs())
                - width / 120
            }
            function nearest(x) {
              var h = root.detailHist(), best = -1, bd = 1e9
              for (var i = 0; i < h.length; i++) {
                var d = Math.abs(sampleX(h[i]) - x)
                if (d < bd) { bd = d; best = i }
              }
              return best
            }
            function inspectText() {
              var h = root.detailHist()
              if (inspect < 0 || inspect >= h.length) return ""
              var e = h[inspect], t = detailPage.t
              var key = root.isTcp(t) ? "tcp_ms" : "rtt_avg_ms"
              var v = e[key]
              // An unconfirmed sample still has a measured value.
              var health = !e.state || e.state === "unknown"
                ? "health unconfirmed" : root.stateWord(e.state)
              return root.hhmm(e.t) + "  \u00b7  " + health
                + "  \u00b7  " + (root.isTcp(t) ? "TCP " : "ping ")
                + (v === null || v === undefined ? "no measurement"
                   : Math.round(v) + " ms")
            }
            MouseArea {
              anchors.fill: parent
              hoverEnabled: true
              acceptedButtons: Qt.NoButton
              onPositionChanged: function(m) { histCanvas.inspect = histCanvas.nearest(m.x) }
              onExited: histCanvas.inspect = -1
            }
            Rectangle {
              id: crosshair
              visible: histCanvas.inspect >= 0
              x: histCanvas.inspect >= 0
                ? Math.round(histCanvas.sampleX(root.detailHist()[histCanvas.inspect])) : 0
              y: 0
              width: 1
              height: parent.height - 18
              color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.45)
            }
            Rectangle {
              visible: histCanvas.inspect >= 0
              x: Math.max(0, Math.min(parent.width - width, crosshair.x - width / 2))
              y: 16
              width: tipText.implicitWidth + 14
              height: 20
              radius: 4
              color: Color.popups.background
              border.width: 1
              border.color: root.hairlineStrong
              Text {
                id: tipText
                anchors.centerIn: parent
                text: histCanvas.inspectText()
                color: root.ink
                font.pixelSize: 11
              }
            }
            PwFocus {
              focusKey: "ctl:history"
              onActivated: histCanvas.inspect = histCanvas.inspect < 0
                ? root.detailHist().length - 1 : -1
              onAdjusted: function(d) {
                var n = root.detailHist().length
                if (n === 0) return
                var at = histCanvas.inspect < 0 ? n - 1 : histCanvas.inspect + d
                histCanvas.inspect = Math.max(0, Math.min(n - 1, at))
              }
            }
          }
        }

        // Events for this path, in words. Click one for the raw entry.
        Column {
          id: secEvents
          width: parent.width
          spacing: 2
          PwSectionLabel { text: "EVENTS"; bottomPadding: 2 }
          Text {
            visible: root.detailEvents().length === 0
            text: "No route changes or state transitions recorded."
            color: root.secondary
            font.pixelSize: 11
          }
          Repeater {
            model: root.detailEvents()
            Item {
              id: eventRow
              required property var modelData
              property var ev: root.eventView(modelData)
              property bool expanded: false
              width: parent.width
              height: Math.max(18, eventCol.implicitHeight + 4)
              Rectangle {
                anchors.fill: parent
                radius: 3
                color: root.ink
                opacity: evHover.hovered ? 0.04 : 0
              }
              HoverHandler { id: evHover; cursorShape: Qt.PointingHandCursor }
              MouseArea {
                anchors.fill: parent
                onClicked: eventRow.expanded = !eventRow.expanded
              }
              PwFocus {
                inset: 0
                onActivated: eventRow.expanded = !eventRow.expanded
              }
              Text {
                id: evTime
                x: 2
                y: 2
                width: 40
                text: root.hhmm(eventRow.modelData.at)
                color: root.secondary
                font.pixelSize: 11
              }
              Text {
                x: 44
                y: 2
                width: 56
                text: eventRow.ev.label
                color: root.tertiary
                font.pixelSize: 11
                elide: Text.ElideRight
              }
              Column {
                id: eventCol
                x: 104
                y: 2
                width: parent.width - 106
                spacing: 2
                Text {
                  width: parent.width
                  text: eventRow.ev.text
                  color: root.ink
                  font.pixelSize: 11
                  elide: eventRow.expanded ? Text.ElideNone : Text.ElideRight
                  wrapMode: eventRow.expanded ? Text.WrapAnywhere : Text.NoWrap
                }
                Text {
                  visible: eventRow.expanded && eventRow.ev.raw !== eventRow.ev.text
                  width: parent.width
                  text: eventRow.ev.raw
                  color: root.tertiary
                  font.pixelSize: 10
                  font.family: "monospace"
                  wrapMode: Text.WrapAnywhere
                  lineHeight: 1.15
                }
              }
            }
          }
        }
        }
      }

      // ============================ SETTINGS =============================
      Column {
        id: settingsPage
        visible: root.page === "settings"
        anchors.fill: parent
        spacing: 8

        Column {
          id: settingsHeader
          width: parent.width
          spacing: 6

          Item {
            width: parent.width
            height: 24
            Text {
              id: settingsBack
              anchors.left: parent.left
              anchors.verticalCenter: parent.verticalCenter
              text: "‹ Paths"
              color: backHover2.hovered ? root.ink : root.secondary
              font.pixelSize: 12
              HoverHandler { id: backHover2; cursorShape: Qt.PointingHandCursor }
              MouseArea {
                anchors.fill: parent
                anchors.margins: -5
                onClicked: root.showList()
              }
              PwFocus { onActivated: root.showList() }
            }
            Text {
              anchors.left: settingsBack.right
              anchors.leftMargin: 12
              anchors.verticalCenter: parent.verticalCenter
              text: "Settings"
              color: root.ink
              font.pixelSize: 16
              font.weight: Font.DemiBold
            }
            Text {
              anchors.right: parent.right
              anchors.verticalCenter: parent.verticalCenter
              visible: text !== ""
              text: root.saveStatusText()
              color: root.saveError ? root.stateText("crit") : root.secondary
              font.pixelSize: 11
            }
          }

          Text {
            visible: root.saveError
            text: root.saveRetries >= 3
              ? "Settings didn't save. Check that config.json is writable; your changes are kept here."
              : "Settings didn't save \u2014 retrying\u2026"
            color: root.stateText("crit")
            font.pixelSize: 11
            wrapMode: Text.WordWrap
            width: parent.width
          }
          PwButton {
            visible: root.saveError && root.saveRetries >= 3
            label: "Retry save"
            focusKey: "ctl:retrysave"
            onClicked: root.retrySave()
          }

          Text {
            visible: root.draftConfig === null
            text: pathService && pathService.daemonInfo
                && pathService.daemonInfo.config_error
              ? "config.json has an error, so these settings can't be edited here. Fix the file in a text editor; editing unlocks as soon as it's valid."
              : "Loading configuration\u2026 editing unlocks as soon as it loads. If this persists, the config file could not be read."
            color: root.secondary
            font.pixelSize: 11
            wrapMode: Text.WordWrap
            width: parent.width
          }
          PwButton {
            visible: root.draftConfig === null && !!pathService
              && !!pathService.daemonInfo && !!pathService.daemonInfo.config_error
            label: "Open config.json"
            focusKey: "ctl:opencfg"
            onClicked: root.openConfigFile()
          }
        }

        PwScroll {
          id: settingsScroll
          width: parent.width
          maxHeight: root.maxBodyH - settingsHeader.height - settingsPage.spacing - 6

          Column {
            id: settingsCol
            width: parent.width
            spacing: 8
            enabled: root.draftConfig !== null
            opacity: root.draftConfig !== null ? 1 : 0.45

            Text {
              text: "PATHS"
              color: root.tertiary
              font.pixelSize: 10
              font.weight: Font.Medium
              font.letterSpacing: 0.6
            }

            Repeater {
              model: root.draftConfig ? (root.draftConfig.targets || []) : []
              Item {
                id: cfgRow
                required property var modelData
                required property int index
                property var entry: modelData
                width: settingsCol.width
                height: 36

                // Inline remove confirmation.
                Row {
                  visible: cfgRow.entry.id !== "" && root.confirmingRemoveId === cfgRow.entry.id
                    && cfgRow.entry.id !== ""
                  width: parent.width
                  spacing: 8
                  anchors.verticalCenter: parent.verticalCenter
                  Text {
                    // The prompt takes what the two buttons leave;
                    // unconstrained, a long path name pushed Remove
                    // and Cancel past the panel edge.
                    width: parent.width - 64 - 56 - 16
                    elide: Text.ElideRight
                    text: "Remove \"" + cfgRow.entry.name + "\"?"
                    color: root.ink
                    font.pixelSize: 12
                    anchors.verticalCenter: parent.verticalCenter
                  }
                  Rectangle {
                    width: 64; height: 24; radius: 4
                    color: "#D55E00"
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                      anchors.centerIn: parent
                      text: "Remove"
                      color: "#ffffff"
                      font.pixelSize: 11
                    }
                    PwFocus {
                      focusKey: "confirm-remove:" + cfgRow.entry.id
                      onActivated: removeArea.clicked(null)
                    }
                    MouseArea {
                      id: removeArea
                      anchors.fill: parent
                      onClicked: {
                        var d = root.clone(root.draftConfig)
                        var kept = []
                        for (var i = 0; i < d.targets.length; i++)
                          if (d.targets[i].id !== cfgRow.entry.id)
                            kept.push(d.targets[i])
                        d.targets = kept
                        root.confirmingRemoveId = ""
                        root.setDraft(d)
                      }
                    }
                  }
                  Rectangle {
                    width: 56; height: 24; radius: 4
                    color: "transparent"
                    border.width: 1
                    border.color: root.hairlineStrong
                    anchors.verticalCenter: parent.verticalCenter
                    Text {
                      anchors.centerIn: parent
                      text: "Cancel"
                      color: root.ink
                      font.pixelSize: 11
                    }
                    MouseArea {
                      anchors.fill: parent
                      onClicked: {
                        root.confirmingRemoveId = ""
                        root.focusOn("remove:" + cfgRow.entry.id)
                      }
                    }
                    PwFocus {
                      focusKey: "cancel-remove:" + cfgRow.entry.id
                      onActivated: {
                        root.confirmingRemoveId = ""
                        root.focusOn("remove:" + cfgRow.entry.id)
                      }
                    }
                  }
                }

                Row {
                  visible: !(cfgRow.entry.id !== "" && root.confirmingRemoveId === cfgRow.entry.id)
                  width: parent.width
                  spacing: 8
                  anchors.verticalCenter: parent.verticalCenter

                  // Enable mini-toggle — same 30 x 18 geometry as
                  // PwToggle so every switch in the panel
                  // reads as the same control.
                  Rectangle {
                    width: 30
                    height: 18
                    radius: 9
                    anchors.verticalCenter: parent.verticalCenter
                    color: cfgRow.entry.enabled !== false
                      ? "#009E73"
                      : Qt.rgba(root.muted.r, root.muted.g, root.muted.b, 0.45)
                    Rectangle {
                      width: 12; height: 12; radius: 6
                      y: 3
                      x: cfgRow.entry.enabled !== false ? 15 : 3
                      color: "#ffffff"
                    }
                    MouseArea {
                      id: enableArea
                      anchors.fill: parent
                      cursorShape: Qt.PointingHandCursor
                      onClicked: {
                        var d = root.clone(root.draftConfig)
                        d.targets[cfgRow.index].enabled
                          = !(d.targets[cfgRow.index].enabled !== false)
                        root.setDraft(d)
                      }
                    }
                    PwFocus {
                      focusKey: "enable:" + cfgRow.entry.id
                      onActivated: enableArea.clicked(null)
                      onAdjusted: function(delta) {
                        if ((delta > 0) !== (cfgRow.entry.enabled !== false))
                          enableArea.clicked(null)
                      }
                    }
                  }

                  // Name + host is the Edit target; the switch and the
                  // remove button keep their own hit areas.
                  Rectangle {
                    width: parent.width - 30 - 28 - 16
                    height: 30
                    radius: 4
                    anchors.verticalCenter: parent.verticalCenter
                    color: editHover.hovered
                      ? Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.05)
                      : "transparent"
                    HoverHandler { id: editHover; cursorShape: Qt.PointingHandCursor }
                    MouseArea {
                      anchors.fill: parent
                      onClicked: root.openTargetEdit(cfgRow.entry.id)
                    }
                    PwFocus {
                      inset: 0
                      focusKey: "edit:" + cfgRow.entry.id
                      onActivated: root.openTargetEdit(cfgRow.entry.id)
                    }
                    Row {
                      anchors.fill: parent
                      anchors.leftMargin: 6
                      anchors.rightMargin: 22
                      spacing: 8
                      Text {
                        id: cfgName
                        width: Math.min(implicitWidth, parent.width * 0.6)
                        anchors.verticalCenter: parent.verticalCenter
                        text: cfgRow.entry.name
                        color: root.ink
                        opacity: cfgRow.entry.enabled !== false ? 1 : 0.55
                        font.pixelSize: 12
                        font.weight: Font.Medium
                        elide: Text.ElideRight
                      }
                      Text {
                        width: Math.max(0, parent.width - cfgName.width - 8)
                        anchors.verticalCenter: parent.verticalCenter
                        text: cfgRow.entry.host
                          + (cfgRow.entry.protocol === "tcp"
                             ? " · tcp/" + (cfgRow.entry.port || 443) : "")
                        color: root.secondary
                        opacity: cfgRow.entry.enabled !== false ? 1 : 0.55
                        font.pixelSize: 12
                        elide: Text.ElideRight
                      }
                    }
                    Text {
                      anchors.right: parent.right
                      anchors.rightMargin: 6
                      anchors.verticalCenter: parent.verticalCenter
                      text: "›"
                      color: editHover.hovered ? root.ink : root.tertiary
                      font.pixelSize: 14
                    }
                  }
                  Rectangle {
                    width: 28
                    height: 28
                    radius: 4
                    anchors.verticalCenter: parent.verticalCenter
                    color: rmHover.hovered
                      ? root.stateColorA("crit", 0.12) : "transparent"
                    Text {
                      anchors.centerIn: parent
                      text: "×"
                      color: rmHover.hovered ? root.stateText("crit") : root.secondary
                      font.pixelSize: 15
                    }
                    HoverHandler { id: rmHover; cursorShape: Qt.PointingHandCursor }
                    MouseArea {
                      anchors.fill: parent
                      onClicked: {
                        root.confirmingRemoveId = cfgRow.entry.id
                        root.focusOn("cancel-remove:" + cfgRow.entry.id)
                      }
                    }
                    PwFocus {
                      inset: 0
                      focusKey: "remove:" + cfgRow.entry.id
                      onActivated: {
                        // Keyboard lands on Cancel: the safe default.
                        root.confirmingRemoveId = cfgRow.entry.id
                        root.focusOn("cancel-remove:" + cfgRow.entry.id)
                      }
                    }
                  }
                }
              }
            }

            Rectangle {
              width: parent.width
              height: 32
              radius: 4
              color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.04)
              border.width: 1
              border.color: root.hairlineStrong
              opacity: root.draftConfig
                && (root.draftConfig.targets || []).length >= 10 ? 0.35 : 1
              Text {
                anchors.centerIn: parent
                text: "+ Add path"
                color: root.ink
                font.pixelSize: 12
              }
              MouseArea {
                anchors.fill: parent
                enabled: root.draftConfig
                  && (root.draftConfig.targets || []).length < 10
                cursorShape: Qt.PointingHandCursor
                onClicked: root.openTargetEdit("")
              }
              PwFocus {
                inset: 0
                focusKey: "ctl:addpath"
                onActivated: if (root.draftConfig
                  && (root.draftConfig.targets || []).length < 10)
                  root.openTargetEdit("")
              }
            }
            Text {
              visible: root.draftConfig
                && (root.draftConfig.targets || []).length >= 10
              text: "10 of 10 paths — remove one to add another"
              color: root.tertiary
              font.pixelSize: 10
            }

            Rectangle {
              width: parent.width
              height: 1
              color: root.hairline
            }
            Text {
              text: "PROBING"
              color: root.tertiary
              font.pixelSize: 10
              font.weight: Font.Medium
              font.letterSpacing: 0.6
              topPadding: 2
            }
            PwStepper {
              onEditActive: function(on) {
                root.inputActive = on
                if (on) root.focusField("ctl:" + label)
              }
              onReleased: function(direction) { root.releaseInput(direction) }
              width: parent.width
              label: "Cycle"
              value: root.draftConfig ? root.draftConfig.cycle_seconds : 60
              min: 15; max: 600; step: 5; suffix: "s"
              onChanged: function(v) {
                var d = root.clone(root.draftConfig)
                d.cycle_seconds = v
                root.setDraft(d)
              }
            }
            PwStepper {
              onEditActive: function(on) {
                root.inputActive = on
                if (on) root.focusField("ctl:" + label)
              }
              onReleased: function(direction) { root.releaseInput(direction) }
              width: parent.width
              label: "Pings per cycle"
              // The consequence, not the formula.
              hint: "Each cycle's ping loss changes in "
                + Math.round(100 / Math.max(1, value)) + "% steps"
              value: root.draftConfig ? root.draftConfig.ping_count : 10
              min: 1; max: 20; step: 1
              onChanged: function(v) {
                var d = root.clone(root.draftConfig)
                d.ping_count = v
                root.setDraft(d)
              }
            }
            PwStepper {
              onEditActive: function(on) {
                root.inputActive = on
                if (on) root.focusField("ctl:" + label)
              }
              onReleased: function(direction) { root.releaseInput(direction) }
              width: parent.width
              label: "History kept"
              hint: {
                var cyc = root.draftConfig ? root.draftConfig.cycle_seconds || 60 : 60
                var min = Math.round(value * cyc / 60)
                return "Cycles \u2014 about " + (min >= 120
                  ? Math.round(min / 60) + " hours" : min + " minutes")
                  + " at the current interval"
              }
              value: root.draftConfig ? root.draftConfig.history_cycles : 120
              min: 10; max: 500; step: 10; suffix: "cy"
              onChanged: function(v) {
                var d = root.clone(root.draftConfig)
                d.history_cycles = v
                root.setDraft(d)
              }
            }

            Rectangle {
              width: parent.width
              height: 1
              color: root.hairline
            }
            Text {
              text: "THRESHOLDS"
              color: root.tertiary
              font.pixelSize: 10
              font.weight: Font.Medium
              font.letterSpacing: 0.6
              topPadding: 2
            }
            Text {
              text: "Defaults: 25/100 ms per segment, 5/10% confirmed loss."
              color: root.secondary
              font.pixelSize: 11
              wrapMode: Text.WordWrap
              width: parent.width
            }
            PwStepper {
              onEditActive: function(on) {
                root.inputActive = on
                if (on) root.focusField("ctl:" + label)
              }
              onReleased: function(direction) { root.releaseInput(direction) }
              width: parent.width
              label: "Segment warning"
              value: root.draftConfig ? root.draftConfig.thresholds.segment_warn_ms : 25
              min: 1; max: 1000; step: 5; suffix: "ms"
              onChanged: function(v) {
                var d = root.clone(root.draftConfig)
                d.thresholds.segment_warn_ms = v
                if (d.thresholds.segment_crit_ms < v + 5)
                  d.thresholds.segment_crit_ms = v + 5
                root.setDraft(d)
              }
            }
            PwStepper {
              onEditActive: function(on) {
                root.inputActive = on
                if (on) root.focusField("ctl:" + label)
              }
              onReleased: function(direction) { root.releaseInput(direction) }
              width: parent.width
              label: "Segment critical"
              value: root.draftConfig ? root.draftConfig.thresholds.segment_crit_ms : 100
              min: root.draftConfig
                ? root.draftConfig.thresholds.segment_warn_ms + 5 : 30
              max: 5000; step: 5; suffix: "ms"
              onChanged: function(v) {
                var d = root.clone(root.draftConfig)
                d.thresholds.segment_crit_ms = v
                root.setDraft(d)
              }
            }
            PwStepper {
              onEditActive: function(on) {
                root.inputActive = on
                if (on) root.focusField("ctl:" + label)
              }
              onReleased: function(direction) { root.releaseInput(direction) }
              width: parent.width
              label: "Loss warning"
              value: root.draftConfig ? root.draftConfig.thresholds.loss_warn_pct : 5
              min: 1; max: 99; step: 1; suffix: "%"
              onChanged: function(v) {
                var d = root.clone(root.draftConfig)
                d.thresholds.loss_warn_pct = v
                if (d.thresholds.loss_crit_pct < v + 1)
                  d.thresholds.loss_crit_pct = v + 1
                root.setDraft(d)
              }
            }
            PwStepper {
              onEditActive: function(on) {
                root.inputActive = on
                if (on) root.focusField("ctl:" + label)
              }
              onReleased: function(direction) { root.releaseInput(direction) }
              width: parent.width
              label: "Loss critical"
              value: root.draftConfig ? root.draftConfig.thresholds.loss_crit_pct : 10
              min: root.draftConfig
                ? root.draftConfig.thresholds.loss_warn_pct + 1 : 6
              max: 100; step: 1; suffix: "%"
              onChanged: function(v) {
                var d = root.clone(root.draftConfig)
                d.thresholds.loss_crit_pct = v
                root.setDraft(d)
              }
            }
            PwStepper {
              onEditActive: function(on) {
                root.inputActive = on
                if (on) root.focusField("ctl:" + label)
              }
              onReleased: function(direction) { root.releaseInput(direction) }
              width: parent.width
              label: "Endpoint warning"
              value: root.draftConfig ? root.draftConfig.thresholds.endpoint_warn_ms : 100
              min: 10; max: 5000; step: 10; suffix: "ms"
              onChanged: function(v) {
                var d = root.clone(root.draftConfig)
                d.thresholds.endpoint_warn_ms = v
                if (d.thresholds.endpoint_crit_ms < v + 5)
                  d.thresholds.endpoint_crit_ms = v + 5
                root.setDraft(d)
              }
            }
            PwStepper {
              onEditActive: function(on) {
                root.inputActive = on
                if (on) root.focusField("ctl:" + label)
              }
              onReleased: function(direction) { root.releaseInput(direction) }
              width: parent.width
              label: "Endpoint critical"
              value: root.draftConfig ? root.draftConfig.thresholds.endpoint_crit_ms : 250
              min: root.draftConfig
                ? root.draftConfig.thresholds.endpoint_warn_ms + 5 : 105
              max: 10000; step: 10; suffix: "ms"
              onChanged: function(v) {
                var d = root.clone(root.draftConfig)
                d.thresholds.endpoint_crit_ms = v
                root.setDraft(d)
              }
            }

            Rectangle {
              width: parent.width
              height: 1
              color: root.hairline
            }
            Text {
              text: "LIST DISPLAY"
              color: root.tertiary
              font.pixelSize: 10
              font.weight: Font.Medium
              font.letterSpacing: 0.6
              topPadding: 2
            }
            PwToggle {
              width: parent.width
              label: "Endpoint latency"
              checked: root.draftConfig && root.draftConfig.listMetrics
                ? root.draftConfig.listMetrics.endpointMs !== false : true
              onToggled: function(v) {
                var d = root.clone(root.draftConfig)
                if (!d.listMetrics) d.listMetrics = {}
                d.listMetrics.endpointMs = v
                root.setDraft(d)
              }
            }
            PwToggle {
              width: parent.width
              label: "Endpoint loss / failed connections"
              checked: root.draftConfig && root.draftConfig.listMetrics
                ? root.draftConfig.listMetrics.endpointLoss !== false : true
              onToggled: function(v) {
                var d = root.clone(root.draftConfig)
                if (!d.listMetrics) d.listMetrics = {}
                d.listMetrics.endpointLoss = v
                root.setDraft(d)
              }
            }
            PwToggle {
              width: parent.width
              label: "Diagnosis under each path"
              checked: root.draftConfig && root.draftConfig.listMetrics
                ? root.draftConfig.listMetrics.worstHop !== false : true
              onToggled: function(v) {
                var d = root.clone(root.draftConfig)
                if (!d.listMetrics) d.listMetrics = {}
                d.listMetrics.worstHop = v
                root.setDraft(d)
              }
            }
            PwToggle {
              width: parent.width
              label: "Incident duration"
              checked: root.draftConfig && root.draftConfig.listMetrics
                ? root.draftConfig.listMetrics.since === true : false
              onToggled: function(v) {
                var d = root.clone(root.draftConfig)
                if (!d.listMetrics) d.listMetrics = {}
                d.listMetrics.since = v
                root.setDraft(d)
              }
            }
            PwToggle {
              width: parent.width
              label: "Worst endpoint latency in bar tooltip"
              checked: root.draftConfig && root.draftConfig.bar
                ? root.draftConfig.bar.showWorstMs === true : false
              onToggled: function(v) {
                var d = root.clone(root.draftConfig)
                if (!d.bar) d.bar = {}
                d.bar.showWorstMs = v
                root.setDraft(d)
              }
            }

            Rectangle {
              width: parent.width
              height: 1
              color: root.hairline
            }
            Text {
              text: "INCIDENT EXPORT"
              color: root.tertiary
              font.pixelSize: 10
              font.weight: Font.Medium
              font.letterSpacing: 0.6
              topPadding: 2
            }
            Text {
              text: "Save a JSON report with measurements, configuration and recent history \u2014 ready to send to your ISP."
              color: root.secondary
              font.pixelSize: 11
              wrapMode: Text.WordWrap
              width: parent.width
            }
            // A button, not a link-styled label: outlined
            // secondary action with progress and an explicit result.
            PwButton {
              busy: !!pathService && !!pathService.exporting
              label: busy ? "Exporting\u2026" : "\u2913  Export incident"
              focusKey: "ctl:export"
              onClicked: {
                root.exportNote = ""
                if (pathService) pathService.exportIncident()
              }
            }
            Text {
              visible: root.exportNote !== ""
              text: root.exportNote
              color: root.exportNote.indexOf("failed") >= 0
                ? root.stateText("crit") : root.secondary
              font.pixelSize: 11
              wrapMode: Text.WrapAnywhere
              width: parent.width
            }

            Column {
              width: parent.width
              spacing: 2
              topPadding: 8
              Text {
                id: advToggle
                property bool open: false
                text: (open ? "\u25be" : "\u25b8") + "  Advanced"
                color: advHover.hovered ? root.ink : root.secondary
                font.pixelSize: 11
                HoverHandler { id: advHover; cursorShape: Qt.PointingHandCursor }
                MouseArea {
                  anchors.fill: parent
                  anchors.margins: -4
                  onClicked: advToggle.open = !advToggle.open
                }
                PwFocus {
                  focusKey: "ctl:advanced"
                  onActivated: advToggle.open = !advToggle.open
                }
              }
              Text {
                visible: advToggle.open
                width: parent.width
                text: "Configuration file\n" + (pathService ? pathService.configPath : "")
                color: root.secondary
                font.pixelSize: 11
                wrapMode: Text.WrapAnywhere
                lineHeight: 1.2
              }
              Text {
                visible: pathService && pathService.daemonInfo
                  && !!pathService.daemonInfo.config_error
                text: pathService ? (pathService.daemonInfo.config_error || "") : ""
                color: "#D55E00"
                font.pixelSize: 10
                wrapMode: Text.WordWrap
                width: parent.width
              }
            }
          }
        }
      }

      // ========================== TARGET EDIT ============================
      Column {
        id: targetEditPage
        visible: root.page === "targetEdit"
        anchors.fill: parent
        spacing: 10

        Row {
          width: parent.width
          spacing: 10
          Text {
            text: root.editReturnPage === "list" ? "\u2039 Paths" : "\u2039 Settings"
            color: backHover3.hovered ? root.ink : root.secondary
            font.pixelSize: 12
            HoverHandler { id: backHover3; cursorShape: Qt.PointingHandCursor }
            MouseArea {
              anchors.fill: parent
              anchors.margins: -5
              onClicked: root.page = root.editReturnPage
            }
            PwFocus { onActivated: root.page = root.editReturnPage }
          }
          Text {
            text: root.editingNew ? "Add path" : "Edit path"
            color: root.ink
            font.pixelSize: 16
            font.weight: Font.DemiBold
          }
        }

        PwScroll {
          id: editScroll
          width: parent.width
          maxHeight: Math.max(160, root.maxBodyH - y - 6)
          spacing: 10

          PwTextField {
            id: hostField
            width: parent.width
            label: "Destination"
            placeholder: "Hostname or IP, e.g. example.com"
            maxLength: 253
            error: root.hostError
            text: root.editTarget ? (root.editTarget.host || "") : ""
            onInputActiveFocusChanged: {
              root.inputActive = inputActiveFocus
              if (inputActiveFocus) root.focusField("field:" + label)
            }
            onReleased: function(direction) { root.releaseInput(direction) }
            // An error clears as soon as the input becomes valid, so it
            // never blocks the commit that fixes it.
            onInputTextChanged: if (root.hostError !== ""
                && root.validHost(inputText.trim())) root.hostError = ""
            onCommitted: function(v) {
              root.setEditField("host", v)
              root.hostError = root.validHost(v)
                ? "" : "Enter a hostname or IP address, or use the gateway."
            }
          }

          Rectangle {
            visible: root.editingNew
            width: 160
            height: 28
            radius: 4
            color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.04)
            border.width: 1
            border.color: root.hairlineStrong
            Text {
              anchors.centerIn: parent
              text: "Use gateway (auto)"
              color: root.ink
              font.pixelSize: 11
            }
            MouseArea {
              anchors.fill: parent
              cursorShape: Qt.PointingHandCursor
              onClicked: {
                root.setEditField("host", "auto")
                root.hostError = ""
              }
            }
            PwFocus {
              inset: 0
              onActivated: {
                root.setEditField("host", "auto")
                root.hostError = ""
              }
            }
          }

          PwTextField {
            id: nameField
            width: parent.width
            label: "Name (optional)"
            placeholder: "Defaults to the destination"
            maxLength: 40
            text: root.editTarget ? (root.editTarget.name || "") : ""
            onInputActiveFocusChanged: {
              root.inputActive = inputActiveFocus
              if (inputActiveFocus) root.focusField("field:" + label)
            }
            onReleased: function(direction) { root.releaseInput(direction) }
            onCommitted: function(v) { root.setEditField("name", v) }
          }

          PwToggle {
            width: parent.width
            label: "Enabled"
            checked: root.editTarget ? root.editTarget.enabled !== false : true
            onToggled: function(v) { root.setEditField("enabled", v) }
          }

          Column {
            width: parent.width
            spacing: 4
            Text {
              text: "Protocol"
              color: root.tertiary
              font.pixelSize: 10
              font.weight: Font.Medium
              font.letterSpacing: 0.6
            }
            // One segmented control. The chosen segment is an
            // inset plate with its own border; neutral, so a
            // protocol choice never borrows a health color.
            Rectangle {
              width: 168; height: 32; radius: 5
              color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.03)
              border.width: 1
              border.color: root.hairlineStrong
              Row {
                anchors.fill: parent
                anchors.margins: 2
                spacing: 2
                Repeater {
                  model: [{ p: "icmp", w: "ICMP" }, { p: "tcp", w: "TCP" }]
                  Rectangle {
                    id: protoSeg
                    required property var modelData
                    property bool chosen: (modelData.p === "tcp")
                      === !!(root.editTarget && root.editTarget.protocol === "tcp")
                    width: 81; height: 28; radius: 4
                    Accessible.role: Accessible.RadioButton
                    Accessible.name: modelData.w
                    Accessible.checkable: true
                    Accessible.checked: chosen
                    Accessible.onPressAction: choose()
                    color: chosen
                      ? Qt.rgba(root.ink.r, root.ink.g, root.ink.b,
                                protoArea.pressed ? 0.20 : 0.16)
                      : Qt.rgba(root.ink.r, root.ink.g, root.ink.b,
                                protoArea.pressed ? 0.10
                                : protoHover.hovered ? 0.06 : 0)
                    border.width: chosen ? 1 : 0
                    border.color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.35)
                    Behavior on color { ColorAnimation { duration: 100 } }
                    Text {
                      anchors.centerIn: parent
                      text: (protoSeg.chosen ? "\u2713 " : "") + protoSeg.modelData.w
                      color: protoSeg.chosen ? root.ink : root.secondary
                      font.pixelSize: 13
                      font.weight: protoSeg.chosen ? Font.DemiBold : Font.Normal
                    }
                    HoverHandler { id: protoHover; cursorShape: Qt.PointingHandCursor }
                    MouseArea {
                      id: protoArea
                      anchors.fill: parent
                      onClicked: protoSeg.choose()
                    }
                    function choose() {
                      var e = root.clone(root.editTarget || {})
                      if (modelData.p === "tcp") {
                        e.protocol = "tcp"
                        if (!e.port) e.port = 443
                      } else {
                        delete e.protocol
                        delete e.port
                      }
                      root.editTarget = e
                    }
                    PwFocus {
                      inset: 0
                      focusKey: "proto:" + protoSeg.modelData.p
                      onActivated: protoSeg.choose()
                    }
                  }
                }
              }
            }
            Text {
              // What the choice does, in plain words.
              text: root.editTarget && root.editTarget.protocol === "tcp"
                ? "Checks whether the destination port accepts connections each cycle. Per-hop TCP tracing needs Trippy."
                : "Pings the destination each cycle and traces the route hop by hop."
              color: root.secondary
              font.pixelSize: 11
              wrapMode: Text.WordWrap
              width: parent.width
            }
          }

          PwStepper {
            onEditActive: function(on) {
              root.inputActive = on
              if (on) root.focusField("ctl:" + label)
            }
            onReleased: function(direction) { root.releaseInput(direction) }
            visible: root.editTarget && root.editTarget.protocol === "tcp"
            width: parent.width
            label: "Port"
            value: root.editTarget && root.editTarget.port
              ? root.editTarget.port : 443
            min: 1; max: 65535; step: 1
            onChanged: function(v) { root.setEditField("port", v) }
          }

          Text {
            id: editAdvToggle
            property bool open: root.editAdvanced
            text: (open ? "\u25be" : "\u25b8") + "  Advanced \u00b7 endpoint thresholds"
            color: editAdvHover.hovered ? root.ink : root.secondary
            font.pixelSize: 12
            topPadding: 4
            HoverHandler { id: editAdvHover; cursorShape: Qt.PointingHandCursor }
            MouseArea {
              anchors.fill: parent
              anchors.margins: -4
              onClicked: root.editAdvanced = !editAdvToggle.open
            }
            PwFocus {
              focusKey: "ctl:editadvanced"
              onActivated: root.editAdvanced = !editAdvToggle.open
            }
          }
          PwToggle {
            visible: editAdvToggle.open
            width: parent.width
            label: "Use global endpoint thresholds"
            checked: !(root.editTarget && root.editTarget.thresholds)
            onToggled: function(v) {
              var e = root.clone(root.editTarget || {})
              if (v) {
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
          PwStepper {
            onEditActive: function(on) {
              root.inputActive = on
              if (on) root.focusField("ctl:" + label)
            }
            onReleased: function(direction) { root.releaseInput(direction) }
            visible: root.editTarget && !!root.editTarget.thresholds
            width: parent.width
            label: "Endpoint warning"
            value: root.editTarget && root.editTarget.thresholds
              ? root.editTarget.thresholds.warn_ms : 100
            min: 10; max: 5000; step: 10; suffix: "ms"
            onChanged: function(v) {
              var e = root.clone(root.editTarget || {})
              if (!e.thresholds) e.thresholds = { "warn_ms": 100, "crit_ms": 250 }
              e.thresholds.warn_ms = v
              if (e.thresholds.crit_ms < v + 5) e.thresholds.crit_ms = v + 5
              root.editTarget = e
            }
          }
          PwStepper {
            onEditActive: function(on) {
              root.inputActive = on
              if (on) root.focusField("ctl:" + label)
            }
            onReleased: function(direction) { root.releaseInput(direction) }
            visible: root.editTarget && !!root.editTarget.thresholds
            width: parent.width
            label: "Endpoint critical"
            value: root.editTarget && root.editTarget.thresholds
              ? root.editTarget.thresholds.crit_ms : 250
            min: root.editTarget && root.editTarget.thresholds
              ? root.editTarget.thresholds.warn_ms + 5 : 105
            max: 10000; step: 10; suffix: "ms"
            onChanged: function(v) {
              var e = root.clone(root.editTarget || {})
              if (!e.thresholds) e.thresholds = { "warn_ms": 100, "crit_ms": 250 }
              e.thresholds.crit_ms = v
              root.editTarget = e
            }
          }

          Rectangle {
            width: parent.width
            height: 34
            radius: 4
            color: "#009E73"
            Text {
              anchors.centerIn: parent
              text: "Save path"
              color: "#ffffff"
              font.pixelSize: 13
              font.bold: true
            }
            PwFocus { inset: 0; onActivated: saveArea.clicked(null) }
            MouseArea {
              id: saveArea
              anchors.fill: parent
              onClicked: {
                var hostVal = hostField.inputText.trim()
                if (!root.validHost(hostVal)) {
                  root.hostError = "Enter a hostname or IP address, or use the gateway."
                  return
                }
                root.hostError = ""
                var entry = root.clone(root.editTarget || {})
                entry.name = nameField.inputText.trim() || hostVal
                entry.host = hostVal
                entry.enabled = entry.enabled !== false
                var d = root.clone(root.draftConfig)
                if (!d.targets) d.targets = []
                if (root.editingNew) {
                  if (d.targets.length >= 10) return
                  // Stamp the daemon-compatible id NOW: the
                  // new row needs its real identity in the draft
                  // itself: a blank id would collide with the remove
                  // confirmation's default state and with every other
                  // unsaved row. The ids are computed over the whole
                  // list and assigned back, the same pattern
                  // normalizeConfig uses.
                  d.targets.push(entry)
                  var newIds = root.daemonTargetIds(d.targets)
                  for (var ni = 0; ni < d.targets.length; ni++) {
                    var nrow = d.targets[ni]
                    if (nrow && typeof nrow === "object" && newIds[ni])
                      nrow.id = newIds[ni]
                  }
                } else {
                  var replaced = false
                  for (var i = 0; i < d.targets.length; i++) {
                    if (d.targets[i].id === root.selectedTargetId) {
                      entry.id = root.selectedTargetId
                      d.targets[i] = entry
                      replaced = true
                      break
                    }
                  }
                  if (!replaced) d.targets.push(entry)
                }
                root.setDraft(d)
                root.page = root.editReturnPage
              }
            }
          }
          Text {
            text: "Save path saves this path. General settings save automatically. Monitoring applies changes on the next cycle."
            color: root.secondary
            font.pixelSize: 11
            wrapMode: Text.WordWrap
            width: parent.width
          }
        }
      }
      }
    }
  }
}
