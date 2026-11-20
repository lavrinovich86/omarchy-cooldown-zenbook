import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// A compact label + description + switch row. The kit's Toggle is a tall
// bordered card, which made the panel much taller than it needs to be.
// The caller owns `checked`: bind it to real state and flip it in clicked().
Item {
  id: sr
  property string label: ""
  property string description: ""
  property bool checked: false
  signal clicked()
  implicitHeight: Math.max(textCol.implicitHeight, sw.implicitHeight)
  height: implicitHeight

  Column {
    id: textCol
    anchors.left: parent.left
    anchors.right: sw.left
    anchors.rightMargin: Style.space(10)
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.space(1)
    Text {
      width: parent.width
      textFormat: Text.PlainText
      text: sr.label
      color: Commons.Color.popups.text
      font.family: Style.font.family
      font.pixelSize: Style.font.body
      font.bold: true
      wrapMode: Text.WordWrap
    }
    Text {
      width: parent.width
      visible: sr.description !== ""
      textFormat: Text.PlainText
      text: sr.description
      color: Qt.darker(Commons.Color.popups.text, 1.5)
      font.family: Style.font.family
      font.pixelSize: Style.font.caption
      wrapMode: Text.WordWrap
    }
  }
  ToggleSwitch {
    id: sw
    anchors.right: parent.right
    anchors.verticalCenter: parent.verticalCenter
    checked: sr.checked
    onToggled: sr.clicked()
  }
}
