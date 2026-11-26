import QtQuick

// A small filled line chart. The kit has no chart component, so this draws the
// last samples on a Canvas using colors the caller passes in from the theme.
Canvas {
  id: root

  property var values: []
  property color lineColor: "#ffffff"
  // Fixed floor and a minimum span keep a flat signal from filling the box.
  property real floorValue: 0
  property real minSpan: 10

  onValuesChanged: requestPaint()
  onLineColorChanged: requestPaint()
  onFloorValueChanged: requestPaint()
  onMinSpanChanged: requestPaint()
  onWidthChanged: requestPaint()
  onHeightChanged: requestPaint()

  onPaint: {
    var ctx = getContext("2d")
    ctx.reset()
    var v = root.values
    if (!v || v.length < 2 || width <= 0 || height <= 0) return

    var hi = root.floorValue + root.minSpan
    var lo = root.floorValue
    for (var i = 0; i < v.length; i++) {
      if (v[i] > hi) hi = v[i]
      if (v[i] < lo) lo = v[i]
    }
    var pad = 2
    var span = hi - lo
    var stepX = (width - pad * 2) / (v.length - 1)

    function px(i) { return pad + i * stepX }
    function py(val) { return height - pad - ((val - lo) / span) * (height - pad * 2) }

    var c = root.lineColor
    ctx.beginPath()
    ctx.moveTo(px(0), height)
    for (var a = 0; a < v.length; a++) ctx.lineTo(px(a), py(v[a]))
    ctx.lineTo(px(v.length - 1), height)
    ctx.closePath()
    ctx.fillStyle = Qt.rgba(c.r, c.g, c.b, 0.18)
    ctx.fill()

    ctx.beginPath()
    ctx.moveTo(px(0), py(v[0]))
    for (var b = 1; b < v.length; b++) ctx.lineTo(px(b), py(v[b]))
    ctx.strokeStyle = Qt.rgba(c.r, c.g, c.b, 1)
    ctx.lineWidth = 1.5
    ctx.lineJoin = "round"
    ctx.stroke()
  }
}
