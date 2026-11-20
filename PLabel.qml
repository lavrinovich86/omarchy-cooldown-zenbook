import QtQuick
import qs.Commons
import qs.Commons as Commons

// Plain-text label in the panel's text color. Always PlainText: text can come
// from files, processes and user input.
Text {
  textFormat: Text.PlainText
  color: Commons.Color.popups.text
  font.family: Style.font.family
  font.pixelSize: Style.font.body
  wrapMode: Text.WordWrap
}
