import QtQuick
import "PwStates.js" as PwStates

// The one state glyph: filled circle ok, diamond warn, filled square
// crit, hollow square down, hollow circle unknown. Hue never travels
// alone.
Item {
  id: root

  property string status: "unknown"
  property real size: 10

  readonly property bool hollow: status !== "ok" && status !== "warn"
    && status !== "crit"
  readonly property bool round: status !== "warn" && status !== "crit"
    && status !== "down"

  // Decorative beside its state word; the words are read.
  Accessible.ignored: true

  implicitWidth: size
  implicitHeight: size

  Rectangle {
    anchors.centerIn: parent
    // A rotated square's diagonal is √2 wider: shrink the diamond so
    // every glyph occupies the same visual box.
    width: root.status === "warn" ? Math.round(root.size * 0.74) : root.size
    height: width
    rotation: root.status === "warn" ? 45 : 0
    radius: root.round ? width / 2 : 1
    color: root.hollow ? "transparent" : PwStates.color(root.status)
    border.width: root.hollow ? Math.max(1.5, root.size / 5) : 1
    border.color: root.hollow ? PwStates.color(root.status) : Qt.rgba(0, 0, 0, 0.45)
    Behavior on color { ColorAnimation { duration: 100 } }
  }
}
