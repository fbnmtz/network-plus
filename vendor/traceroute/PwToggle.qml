import QtQuick
import qs.Commons
import qs.Commons as Commons

// Pathwatch settings toggle: label left, sliding switch right. The whole
// row is the click target.
Item {
  id: root

  property string label: ""
  property string hint: ""
  property bool checked: false

  signal toggled(bool newValue)

  implicitHeight: Math.max(36, labelColumn.implicitHeight + 12)

  // Screen readers: a check box with its label and state.
  Accessible.role: Accessible.CheckBox
  Accessible.name: label
  Accessible.description: hint
  Accessible.checkable: true
  Accessible.checked: checked
  Accessible.onToggleAction: toggled(!checked)
  Accessible.onPressAction: toggled(!checked)

  Column {
    id: labelColumn
    anchors.left: parent.left
    anchors.verticalCenter: parent.verticalCenter
    width: parent.width - 44
    spacing: 1

    Text {
      width: parent.width
      wrapMode: Text.WordWrap
      text: root.label
      color: Commons.Color.popups.text
      font.pixelSize: 13
    }
    Text {
      visible: root.hint !== ""
      text: root.hint
      color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g,
                     Commons.Color.popups.text.b, 0.56)
      font.pixelSize: 11
      wrapMode: Text.WordWrap
      width: parent.width
    }
  }

  Rectangle {
    id: track
    width: 30
    height: 18
    radius: 9
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    color: root.checked ? "#009E73" : Qt.rgba(Commons.Color.muted.r, Commons.Color.muted.g, Commons.Color.muted.b, 0.45)

    Rectangle {
      width: 12
      height: 12
      radius: 6
      y: 3
      x: root.checked ? 15 : 3
      color: "#ffffff"
      Behavior on x { NumberAnimation { duration: 90 } }
    }
  }

  MouseArea {
    anchors.fill: parent
    cursorShape: Qt.PointingHandCursor
    onClicked: root.toggled(!root.checked)
  }

  PwFocus {
    focusKey: "ctl:" + root.label
    onActivated: root.toggled(!root.checked)
    onAdjusted: function(delta) {
      if ((delta > 0) !== root.checked) root.toggled(delta > 0)
    }
  }
}
