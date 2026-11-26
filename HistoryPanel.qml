import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "History.js" as History

// Last 1, 6 or 24 hours as three small charts and one sentence. The file is
// read only while this panel is visible and the popup is open, once on opening
// and then every 30 s.
Column {
  id: panel
  required property var host
  width: parent ? parent.width : 300
  spacing: Style.space(5)

  property string range: "6"          // hours: "1" | "6" | "24"
  property string battMode: "watts"   // third chart: "watts" | "pct"
  property var hist: History.parse("")
  property bool loaded: false
  property bool reloadPending: false
  property string askedRange: ""

  readonly property bool active: panel.visible && panel.host.popupOpen
  readonly property string readScript:
    decodeURIComponent(Qt.resolvedUrl("scripts/history-read").toString().replace(/^file:\/\//, ""))

  readonly property var rows: History.bucket(hist.rows, 400)
  readonly property var tempVals: History.series(rows, "temp")
  readonly property var socVals: History.series(rows, "soc")
  readonly property var drawVals: History.series(rows, "bat", "draw")
  readonly property var pctVals: History.series(rows, "pct")
  readonly property var tempStats: History.stats(tempVals)
  readonly property var socStats: History.stats(socVals)
  readonly property var drawStats: History.stats(drawVals)
  readonly property var pctStats: History.stats(pctVals)
  readonly property bool hasDraw: drawVals.length >= 3
  readonly property bool hasPct: pctVals.length >= 2
  readonly property string thirdKind: (battMode === "pct" && hasPct) || !hasDraw ? "pct" : "watts"

  function t(key) { return panel.host.i18n.t(key) }

  function reload() {
    if (!panel.active) return
    if (proc.running) { panel.reloadPending = true; return }
    panel.askedRange = panel.range
    proc.command = ["python3", "-I", panel.readScript, panel.range]
    proc.running = true
  }

  function apply(text) {
    if (panel.askedRange !== panel.range) return      // answer to an older range
    panel.hist = History.parse(text)
    panel.loaded = true
  }

  onActiveChanged: if (active) reload()
  onRangeChanged: reload()

  Timer {
    interval: 30000
    repeat: true
    running: panel.active
    onTriggered: panel.reload()
  }

  Process {
    id: proc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: panel.apply(text)
    }
    onExited: {
      if (panel.reloadPending) { panel.reloadPending = false; Qt.callLater(panel.reload) }
    }
  }

  // ---- Text helpers ---------------------------------------------------------
  function fmtTemp(v) { return t("history.value.temp").arg(Math.round(v)) }
  function fmtWatts(v) { return t("history.value.watts").arg(History.fmt1(v)) }
  function fmtPct(v) { return t("history.value.pct").arg(Math.round(v)) }

  function statLine(st, fmt) {
    if (!st) return t("history.nodata")
    return t("history.stat").arg(fmt(st.min)).arg(fmt(st.avg)).arg(fmt(st.max))
  }

  function durText(sec) {
    var d = History.duration(sec)
    if (d.h > 0 && d.m > 0) return t("history.dur.hm").arg(d.h).arg(d.m)
    if (d.h > 0) return t("history.dur.h").arg(d.h)
    return t("history.dur.m").arg(Math.max(1, d.m))
  }

  readonly property string summaryText: {
    if (!loaded) return ""
    if (rows.length === 0) return t("history.sum.empty")
    if (rows.length < 3) return t("history.sum.few")
    var s = History.summary(rows, History.gapLimit(rows))
    var hot = s.hottest
    if (s.onBatterySec < 60) {
      return hot ? t("history.sum.ac").arg(fmtTemp(hot.temp)).arg(History.clock(hot.t)) : t("history.sum.ac.only")
    }
    var dur = durText(s.onBatterySec)
    if (s.avgDrawW !== null && hot)
      return t("history.sum.battery").arg(dur).arg(fmtWatts(s.avgDrawW)).arg(fmtTemp(hot.temp)).arg(History.clock(hot.t))
    if (s.avgDrawW !== null) return t("history.sum.nohot").arg(dur).arg(fmtWatts(s.avgDrawW))
    if (hot) return t("history.sum.battery.nodraw").arg(dur).arg(fmtTemp(hot.temp)).arg(History.clock(hot.t))
    return t("history.sum.battery.only").arg(dur)
  }

  // One captioned chart with its min/avg/max line.
  component ChartBlock: Column {
    id: cb
    property string title: ""
    property string stats: ""
    property var values: []
    property color lineColor: Commons.Color.accent
    property real floorValue: 0
    property real minSpan: 10
    width: parent ? parent.width : 300
    spacing: Style.space(2)
    PLabel { width: parent.width; text: cb.title; font.bold: true }
    Sparkline {
      width: parent.width
      height: Style.space(26)
      values: cb.values
      lineColor: cb.lineColor
      floorValue: cb.floorValue
      minSpan: cb.minSpan
    }
    PHint { width: parent.width; text: cb.stats; font.pixelSize: Style.font.caption }
  }

  // ---- Layout ---------------------------------------------------------------
  PanelSectionHeader { text: panel.t("history.title").toUpperCase() }

  ButtonGroup {
    focusable: false
    options: [
      { value: "1", label: panel.t("history.range.1") },
      { value: "6", label: panel.t("history.range.6") },
      { value: "24", label: panel.t("history.range.24") }
    ]
    value: panel.range
    onChanged: function(v) { panel.range = v }
  }

  PLabel {
    width: parent.width
    visible: panel.summaryText !== ""
    text: panel.summaryText
  }

  ChartBlock {
    visible: panel.loaded && panel.rows.length > 0
    title: panel.t("history.chart.temp")
    stats: panel.statLine(panel.tempStats, panel.fmtTemp)
    values: panel.tempVals
    floorValue: History.axis(panel.tempStats, 5, 10).floor
    minSpan: History.axis(panel.tempStats, 5, 10).span
  }

  ChartBlock {
    visible: panel.loaded && panel.rows.length > 0
    title: panel.t("history.chart.chip")
    stats: panel.statLine(panel.socStats, panel.fmtWatts)
    values: panel.socVals
    floorValue: 0
    minSpan: 5
  }

  ChartBlock {
    visible: panel.loaded && panel.rows.length > 0
    title: panel.t(panel.thirdKind === "pct" ? "history.chart.pct" : "history.chart.draw")
    stats: panel.thirdKind === "pct" ? panel.statLine(panel.pctStats, panel.fmtPct)
                                     : panel.statLine(panel.drawStats, panel.fmtWatts)
    values: panel.thirdKind === "pct" ? panel.pctVals : panel.drawVals
    floorValue: 0
    minSpan: panel.thirdKind === "pct" ? 100 : 5
  }

  ButtonGroup {
    visible: panel.loaded && panel.hasDraw && panel.hasPct
    focusable: false
    options: [
      { value: "watts", label: panel.t("history.mode.watts") },
      { value: "pct", label: panel.t("history.mode.pct") }
    ]
    value: panel.thirdKind
    onChanged: function(v) { panel.battMode = v }
  }

  PHint {
    width: parent.width
    visible: panel.loaded && panel.rows.length > 0
    text: panel.t("history.range.from").arg(History.clock(panel.rows.length ? panel.rows[0].t : 0))
          + "  ·  " + panel.t("history.note")
    font.pixelSize: Style.font.caption
  }
}
