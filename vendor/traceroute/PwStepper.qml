import QtQuick
import qs.Commons
import qs.Commons as Commons

// Pathwatch settings stepper: label left, − value + right. One click is
// one step and holding a button repeats; the button at min/max dims and
// stops. The value is directly editable: click it, or press
// Enter with keyboard focus, type, then Enter commits (clamped to the
// range), Esc restores, Tab commits and moves on, ↑/↓ step while
// typing. With keyboard focus, ← and → step the value.
Item {
  id: root

  property string label: ""
  property string hint: ""
  property real value: 0
  property real min: 0
  property real max: 100
  property real step: 1
  property string suffix: ""

  signal changed(real newValue)
  // Typing started/stopped: the panel's key catcher steps aside while
  // the value is edited, as for text fields.
  signal editActive(bool on)
  signal released(int direction)

  readonly property color ink: Commons.Color.popups.text
  readonly property bool editing: input.activeFocus

  // Long labels and hints wrap and set the row height.
  implicitHeight: Math.max(36, labelColumn.implicitHeight + 12)

  // Screen readers: a spin box with its value and unit.
  Accessible.role: Accessible.SpinBox
  Accessible.name: label
  Accessible.description: String(Math.round(value)) + (suffix ? " " + suffix : "")
    + (hint ? ". " + hint : "")
  Accessible.onIncreaseAction: stepBy(1)
  Accessible.onDecreaseAction: stepBy(-1)

  function stepBy(n) {
    var v = Math.max(min, Math.min(max, value + n * step))
    if (v === value) return false
    changed(v)
    return true
  }

  // Invalid or empty input restores the last committed value.
  function commitText() {
    var v = parseInt(input.text, 10)
    if (!isNaN(v)) {
      v = Math.max(min, Math.min(max, v))
      if (v !== value) changed(v)
    }
    input.text = String(Math.round(value))
  }

  function beginEdit() {
    input.forceActiveFocus()
    input.selectAll()
  }

  onEditingChanged: editActive(editing)
  onValueChanged: if (!editing) input.text = String(Math.round(value))

  Column {
    id: labelColumn
    anchors.left: parent.left
    anchors.verticalCenter: parent.verticalCenter
    width: parent.width - 150
    spacing: 1

    Text {
      width: parent.width
      wrapMode: Text.WordWrap
      text: root.label
      color: root.ink
      font.pixelSize: 13
    }
    Text {
      visible: root.hint !== ""
      text: root.hint
      color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.56)
      font.pixelSize: 11
      wrapMode: Text.WordWrap
      width: parent.width
    }
  }

  // Hold-to-repeat: a short delay, then a steady pace; stops on
  // release, cancel, or a bound.
  Timer {
    id: repeater
    property int dir: 0
    interval: 380
    repeat: true
    onTriggered: {
      interval = 70
      if (!root.stepBy(dir)) stop()
    }
  }

  component StepButton: Rectangle {
    id: btn
    property int dir: 1
    width: 28
    height: 28
    radius: 4
    color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b,
      area.pressed ? 0.14 : hover.hovered ? 0.09 : 0.04)
    border.width: 1
    border.color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.16)
    opacity: (dir < 0 ? root.value <= root.min : root.value >= root.max) ? 0.35 : 1
    Text {
      anchors.centerIn: parent
      text: btn.dir < 0 ? "−" : "+"
      color: root.ink
      font.pixelSize: 14
    }
    HoverHandler { id: hover; cursorShape: Qt.PointingHandCursor }
    MouseArea {
      id: area
      anchors.fill: parent
      onPressed: {
        if (root.stepBy(btn.dir)) {
          repeater.dir = btn.dir
          repeater.interval = 380
          repeater.restart()
        }
      }
      onReleased: repeater.stop()
      onCanceled: repeater.stop()
    }
  }

  Row {
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    spacing: 6

    StepButton { dir: -1; anchors.verticalCenter: parent.verticalCenter }

    // Value and unit as one cell: the number is an input, the unit
    // stays beside it (28 + 6 + 64 + 6 + 28 cluster).
    Rectangle {
      width: 64
      height: 28
      radius: 4
      anchors.verticalCenter: parent.verticalCenter
      color: root.editing ? Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.05)
        : "transparent"
      border.width: root.editing || valueHover.hovered ? 1 : 0
      border.color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b,
                            root.editing ? 0.6 : 0.16)

      Row {
        anchors.centerIn: parent
        spacing: 3
        TextInput {
          id: input
          anchors.verticalCenter: parent.verticalCenter
          width: Math.max(10, contentWidth)
          color: root.ink
          font.pixelSize: 13
          selectByMouse: true
          inputMethodHints: Qt.ImhDigitsOnly
          validator: RegularExpressionValidator { regularExpression: /[0-9]{0,5}/ }
          text: String(Math.round(root.value))
          onEditingFinished: root.commitText()
          Keys.onPressed: function(event) {
            var dir = event.key === Qt.Key_Backtab
              || (event.key === Qt.Key_Tab && (event.modifiers & Qt.ShiftModifier)) ? -1
              : event.key === Qt.Key_Tab ? 1 : 0
            if (event.key === Qt.Key_Up || event.key === Qt.Key_Down) {
              root.commitText()
              root.stepBy(event.key === Qt.Key_Up ? 1 : -1)
              input.text = String(Math.round(root.value))
              input.selectAll()
              event.accepted = true
              return
            }
            if (event.key === Qt.Key_Escape) {
              // Restore first, so the editingFinished fired by losing
              // focus commits nothing.
              input.text = String(Math.round(root.value))
            } else if (event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab
                       && event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter) {
              return
            }
            input.focus = false
            root.released(dir)
            event.accepted = true
          }
        }
        Text {
          visible: root.suffix !== ""
          anchors.verticalCenter: parent.verticalCenter
          text: root.suffix
          color: Qt.rgba(root.ink.r, root.ink.g, root.ink.b, 0.74)
          font.pixelSize: 12
        }
      }
      HoverHandler { id: valueHover; cursorShape: Qt.IBeamCursor }
      MouseArea {
        anchors.fill: parent
        enabled: !root.editing
        onClicked: root.beginEdit()
      }
    }

    StepButton { dir: 1; anchors.verticalCenter: parent.verticalCenter }
  }

  PwFocus {
    focusKey: "ctl:" + root.label
    onActivated: root.beginEdit()
    onAdjusted: function(delta) { root.stepBy(delta) }
  }
}
