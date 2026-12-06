import QtQuick
import qs.Commons
import qs.Commons as Commons

// Small-caps section label used across every Pathwatch page.
Text {
  color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g,
                 Commons.Color.popups.text.b, 0.56)
  font.pixelSize: 10
  font.weight: Font.Medium
  font.letterSpacing: 0.6
}
