import QtQuick
import qs.Commons
import qs.Commons as Commons

// The panel's secondary action button: 32 px, outlined, with
// hover and pressed feedback and keyboard activation.
Rectangle {
  id: btn

  property string label: ""
  property string focusKey: ""
  property bool busy: false
  signal clicked()

  readonly property color ink: Commons.Color.popups.text

  Accessible.role: Accessible.Button
  Accessible.name: label
  Accessible.onPressAction: if (!busy) clicked()

  implicitWidth: btnText.implicitWidth + 28
  implicitHeight: 32
  width: implicitWidth
  height: implicitHeight
  radius: 5
  color: Qt.rgba(ink.r, ink.g, ink.b,
    area.pressed ? 0.12 : hover.hovered ? 0.07 : 0.03)
  border.width: 1
  border.color: Qt.rgba(ink.r, ink.g, ink.b, 0.16)
  opacity: busy ? 0.7 : 1
  Behavior on color { ColorAnimation { duration: 100 } }

  Text {
    id: btnText
    anchors.centerIn: parent
    text: btn.label
    color: btn.ink
    font.pixelSize: 13
    font.weight: Font.Medium
  }
  HoverHandler { id: hover; cursorShape: Qt.PointingHandCursor }
  MouseArea {
    id: area
    anchors.fill: parent
    enabled: !btn.busy
    onClicked: btn.clicked()
  }
  PwFocus {
    focusKey: btn.focusKey
    onActivated: if (!btn.busy) btn.clicked()
  }
}
