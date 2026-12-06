import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

// A column that grows with its content up to maxHeight, then scrolls.
// When it scrolls, the bar is always visible and the bottom edge fades
// while more content waits below — a cut-off page must never pass for
// the end of the page.
Item {
  id: root

  default property alias content: column.data
  property alias spacing: column.spacing
  property real maxHeight: 560
  readonly property bool scrollable: column.implicitHeight > maxHeight + 1
  readonly property bool atStart: !scrollable || flick.atYBeginning
  readonly property bool atEnd: !scrollable || flick.atYEnd

  implicitHeight: Math.min(column.implicitHeight, maxHeight)
  readonly property real contentY: flick.contentY
  readonly property real contentHeight: column.implicitHeight
  // An item's y inside the scrolled column (for current-section marks).
  function yOf(item) { return item ? item.mapToItem(column, 0, 0).y : 0 }

  function scrollToTop() { flick.contentY = 0 }
  // Scroll just enough to show `item` (a descendant of this view).
  function ensureVisible(item) {
    var a = item
    while (a && a !== column) a = a.parent
    if (!a) return
    var p = item.mapToItem(column, 0, 0)
    var top = p.y - 8, bottom = p.y + item.height + 8
    var maxY = Math.max(0, flick.contentHeight - flick.height)
    if (top < flick.contentY) flick.contentY = Math.max(0, top)
    else if (bottom > flick.contentY + flick.height)
      flick.contentY = Math.min(maxY, bottom - flick.height)
  }

  // Bring `item` to the top of the view (clamped at the end).
  function scrollToItem(item) {
    var a = item
    while (a && a !== column) a = a.parent
    if (!a) return
    var p = item.mapToItem(column, 0, 0)
    var maxY = Math.max(0, flick.contentHeight - flick.height)
    flick.contentY = Math.max(0, Math.min(maxY, p.y - 4))
  }

  function scrollBy(dy) {
    var maxY = Math.max(0, flick.contentHeight - flick.height)
    flick.contentY = Math.max(0, Math.min(maxY, flick.contentY + dy))
  }

  Flickable {
    id: flick
    anchors.fill: parent
    contentWidth: width
    contentHeight: column.implicitHeight
    clip: true
    boundsBehavior: Flickable.StopAtBounds
    interactive: root.scrollable

    ScrollBar.vertical: ScrollBar {
      policy: root.scrollable ? ScrollBar.AlwaysOn : ScrollBar.AlwaysOff
      width: 6
      contentItem: Rectangle {
        implicitWidth: 4
        radius: 2
        color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g,
                       Commons.Color.popups.text.b, 0.38)
      }
      background: Rectangle {
        implicitWidth: 4
        radius: 2
        color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g,
                       Commons.Color.popups.text.b, 0.06)
      }
    }

    Column {
      id: column
      // Leave the scrollbar its own gutter instead of painting over
      // right-aligned numbers.
      width: flick.width - (root.scrollable ? 12 : 0)
    }
  }

  Rectangle {
    visible: root.scrollable && !flick.atYEnd
    anchors.left: parent.left
    anchors.right: parent.right
    anchors.rightMargin: 12
    anchors.bottom: parent.bottom
    height: 32
    gradient: Gradient {
      GradientStop { position: 0.0; color: Qt.rgba(Commons.Color.popups.background.r, Commons.Color.popups.background.g, Commons.Color.popups.background.b, 0) }
      GradientStop { position: 1.0; color: Commons.Color.popups.background }
    }
  }
}
