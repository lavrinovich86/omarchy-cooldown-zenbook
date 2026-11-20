import QtQuick
import qs.Commons
import qs.Commons as Commons

// Small dimmed explanatory text. Always PlainText.
Text {
  textFormat: Text.PlainText
  color: Qt.darker(Commons.Color.popups.text, 1.5)
  font.family: Style.font.family
  font.pixelSize: Style.font.bodySmall
  wrapMode: Text.WordWrap
}
