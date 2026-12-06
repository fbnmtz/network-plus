import QtQuick
import qs.Commons
import qs.Commons as Commons

// Drop inside any control to make it keyboard-operable: the panel's Tab
// handler collects every visible PwFocus in page order, draws this ring
// on the focused one, and routes Enter/Space to `activated` and ←/→ to
// `adjusted`.
Rectangle {
  id: ring

  readonly property bool pwFocusable: true
  property bool kbFocused: false
  // Stable identity ("edit:cloudflare", "ctl:Cycle") so focus survives
  // delegate rebuilds and layout changes; "" falls back to position.
  property string focusKey: ""
  property real inset: -3

  signal activated()
  signal adjusted(int delta)

  function pwActivate() { activated() }
  function pwAdjust(delta) { adjusted(delta) }

  anchors.fill: parent
  anchors.margins: inset
  radius: 5
  color: "transparent"
  border.width: kbFocused ? 2 : 0
  border.color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g,
                        Commons.Color.popups.text.b, 0.75)
}
