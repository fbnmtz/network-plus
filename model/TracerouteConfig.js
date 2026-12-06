.pragma library

// Pure configuration normalization, target-ID derivation, and validation
// helpers for the embedded Traceroute (Pathwatch) settings tab.
// Mirrors vendor/traceroute/daemon/pathwatchd.py's normalize_config contract.

function clone(o) {
  return o ? JSON.parse(JSON.stringify(o)) : {}
}

function defaultTargets() {
  return [
    { "id": "gateway", "name": "Gateway", "host": "auto", "enabled": true },
    { "id": "cloudflare", "name": "Cloudflare", "host": "1.1.1.1", "enabled": true },
    { "id": "google", "name": "Google DNS", "host": "8.8.8.8", "enabled": true },
    { "id": "quad9", "name": "Quad9", "host": "9.9.9.9", "enabled": true }
  ]
}

function defaultConfig() {
  return {
    "version": 1,
    "cycle_seconds": 60,
    "ping_count": 10,
    "ping_timeout_s": 2,
    "tracepath_every_cycles": 5,
    "max_ttl": 30,
    "history_cycles": 120,
    "thresholds": {
      "segment_warn_ms": 25,
      "segment_crit_ms": 100,
      "loss_warn_pct": 5,
      "loss_crit_pct": 10,
      "endpoint_warn_ms": 100,
      "endpoint_crit_ms": 250
    },
    "targets": [],
    "listMetrics": {
      "endpointMs": true,
      "endpointLoss": true,
      "worstHop": true,
      "since": false
    },
    "bar": { "showWorstMs": false }
  }
}

function slugifyId(text, fallback) {
  var s = String(text === undefined || text === null ? "" : text)
    .toLowerCase().replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
  return s || fallback
}

function daemonTargetIds(list) {
  var seen = Object.create(null)
  var out = []
  for (var i = 0; i < list.length; i++) {
    var t = list[i]
    if (i >= 10 || !t || typeof t !== "object" || !t.host) {
      out.push("")
      continue
    }
    var tid = slugifyId(t.id || t.name || t.host, "t" + i)
    var base = tid
    var suffix = 2
    while (seen[tid]) {
      tid = base + "-" + suffix
      suffix++
    }
    seen[tid] = true
    out.push(tid)
  }
  return out
}

function normalizeConfig(cfg) {
  var d = defaultConfig()
  if (!cfg || typeof cfg !== "object" || Array.isArray(cfg)) {
    d.targets = defaultTargets()
    return d
  }
  for (var k in d) {
    if (k === "thresholds" || k === "listMetrics" || k === "bar" || k === "targets")
      continue
    if (cfg[k] === undefined) cfg[k] = d[k]
  }
  var subs = ["thresholds", "listMetrics", "bar"]
  for (var s = 0; s < subs.length; s++) {
    var key = subs[s]
    if (!cfg[key] || typeof cfg[key] !== "object" || Array.isArray(cfg[key]))
      cfg[key] = {}
    for (var sk in d[key])
      if (cfg[key][sk] === undefined) cfg[key][sk] = d[key][sk]
  }
  if (!Array.isArray(cfg.targets)) {
    cfg.targets = defaultTargets()
  }
  var ids = daemonTargetIds(cfg.targets)
  var keptTargets = []
  for (var ti = 0; ti < cfg.targets.length; ti++) {
    var row = cfg.targets[ti]
    if (row && typeof row === "object" && ids[ti]) {
      row.id = ids[ti]
      keptTargets.push(row)
    }
  }
  cfg.targets = keptTargets
  return cfg
}

function validHost(h) {
  if (!h) return false
  var v = String(h).trim()
  if (v === "auto") return true
  return v.length > 0 && v.length <= 253 && v.charAt(0) !== "-"
    && /^[A-Za-z0-9._:\-]+$/.test(v)
}
