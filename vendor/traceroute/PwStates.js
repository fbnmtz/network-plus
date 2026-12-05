.pragma library
// Shared state vocabulary for the bar, panel and components: one
// palette (colorblind-safe), one set of words, one ranking.
// Shape always travels with color (see PwStateGlyph.qml).

var OK = "#009E73"
var WARN = "#E69F00"
var CRIT = "#D55E00"
var NEUTRAL = "#999999"
var SOURCE = "#0072B2"

// Text in a state's colour on a LIGHT surface: the palette's
// amber and orange fall to ~2:1 against light themes, so words take
// these darker shades there (each >= 4.5:1 on #eff1f5). Fills, glyphs
// and lines keep the palette.
function textOnLight(state) {
  switch (state) {
  case "ok": return "#00704F"
  case "warn": return "#8A5A00"
  case "crit": return "#B03F00"
  case "down": return "#B03F00"
  default: return "#5F5F5F"
  }
}

function color(state) {
  switch (state) {
  case "ok": return OK
  case "warn": return WARN
  case "crit": return CRIT
  case "down": return CRIT
  default: return NEUTRAL
  }
}

function word(state) {
  switch (state) {
  case "ok": return "healthy"
  case "warn": return "degraded"
  case "crit": return "critical"
  case "down": return "down"
  default: return "no data"
  }
}

function rank(state) {
  switch (state) {
  case "down": return 4
  case "crit": return 3
  case "warn": return 2
  case "unknown": return 1
  default: return 0
  }
}

function isIncident(state) {
  return state === "warn" || state === "crit" || state === "down"
}
