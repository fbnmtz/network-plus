import QtQuick
import qs.Commons
import qs.Commons as Commons

// Pathwatch settings text field: label above, bordered input, error line
// below. Commits on editingFinished (Enter or focus loss) when the text
// changed and no error is set by the parent. Focus belongs to the inner
// TextInput, never to this Item, so the panel watches inputActiveFocus
// (below) — not this component's activeFocus, which never fires — to set
// inputActive so the key catcher steps aside while typing.
Item {
  id: root

  property string label: ""
  property string text: ""
  property alias inputText: input.text
  property alias inputActiveFocus: input.activeFocus
  property string placeholder: ""
  property int maxLength: 64
  property string error: ""

  signal committed(string value)
  // Typing finished: the panel takes keyboard focus back. direction is
  // 1 for Tab, -1 for Shift+Tab (move on), 0 for Return/Esc (stay).
  signal released(int direction)

  implicitHeight: 53 + (error ? errorText.implicitHeight + 3 : 0)

  Text {
    id: labelText
    text: root.label
    color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g,
                   Commons.Color.popups.text.b, 0.56)
    font.pixelSize: 10
    font.weight: Font.Medium
    font.letterSpacing: 0.6
  }

  Rectangle {
    id: box
    anchors.top: labelText.bottom
    anchors.topMargin: 6
    width: parent.width
    height: 34
    radius: 4
    color: "transparent"
    border.width: 1
    border.color: input.activeFocus
      ? Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.6)
      : Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b, 0.16)

    TextInput {
      id: input
      anchors.fill: parent
      anchors.leftMargin: 8
      anchors.rightMargin: 8
      verticalAlignment: TextInput.AlignVCenter
      clip: true
      color: Commons.Color.popups.text
      font.pixelSize: 13
      maximumLength: root.maxLength
      text: root.text
      Accessible.role: Accessible.EditableText
      Accessible.name: root.label
      Accessible.description: root.error
      onEditingFinished: {
        if (text !== root.text && root.error === "") root.committed(text)
      }
      Keys.onPressed: function(event) {
        var dir = event.key === Qt.Key_Backtab
          || (event.key === Qt.Key_Tab && (event.modifiers & Qt.ShiftModifier)) ? -1
          : event.key === Qt.Key_Tab ? 1 : 0
        if (event.key === Qt.Key_Escape) {
          // Esc abandons the edit: restore the saved value first, so
          // the editingFinished fired by losing focus commits nothing.
          input.text = root.text
        } else if (event.key !== Qt.Key_Tab && event.key !== Qt.Key_Backtab
                   && event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter) {
          return
        }
        // Losing focus emits editingFinished, which commits.
        input.focus = false
        root.released(dir)
        event.accepted = true
      }

      Text {
        visible: input.text === "" && !input.activeFocus
        text: root.placeholder
        color: Commons.Color.muted
        font.pixelSize: 13
        anchors.verticalCenter: parent.verticalCenter
      }
    }
  }

  Text {
    id: errorText
    visible: root.error !== ""
    anchors.top: box.bottom
    anchors.topMargin: 3
    width: root.width
    wrapMode: Text.WordWrap
    text: root.error
    color: "#D55E00"
    font.pixelSize: 11
  }

  // Keep the input in sync when the bound text changes externally
  // (e.g. the draft is replaced after a daemon clamp round-trip).
  onTextChanged: if (input.text !== text) input.text = text

  PwFocus {
    focusKey: "field:" + root.label
    anchors.fill: box
    onActivated: input.forceActiveFocus()
  }
}
