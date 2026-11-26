import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Theme.js" as Theme

// Dark themes save power on an OLED screen. This ranks the installed Omarchy
// themes by background luminance, lets the user pick a battery theme, and can
// switch to it on battery. The switching itself is done by ThemeEngine; the
// panel only calls it when the user asks (set `engine: themeEngine`).
Column {
  id: panel
  required property var host
  property var engine: null        // the ThemeEngine instance, optional
  width: parent ? parent.width : 300
  spacing: Style.space(5)

  // Visible tab inside an open popup. Nothing runs otherwise.
  readonly property bool shown: panel.visible && host.popupOpen
  readonly property string scanScript: decodeURIComponent(Qt.resolvedUrl("scripts/theme-scan").toString().replace(/^file:\/\//, ""))

  property string current: ""
  property var ranked: []
  readonly property var rows: Theme.options(ranked, t("theme.bg"))
  readonly property string saver: String(host.getPref("theme.saver", ""))
  readonly property bool auto: host.getPref("theme.auto", false) === true
  readonly property bool active: host.getPref("theme.active", false) === true
  readonly property string previous: String(host.getPref("theme.previous", ""))
  readonly property string darkestName: Theme.darkest(ranked)

  function t(key) { return host.i18n.t(key) }
  function fmt(tmpl, a, b) {
    var args = [a, b]
    return String(tmpl).replace(/%([12])/g, function(_, n) {
      var v = args[parseInt(n, 10) - 1]
      return v === undefined ? ("%" + n) : String(v)
    })
  }
  onSaverChanged: if (themeDrop) themeDrop.value = saver
  onRowsChanged: if (themeDrop) themeDrop.value = saver

  function bgOf(name) {
    var e = Theme.find(ranked, name)
    return e && e.lum !== null && e.lum !== undefined ? Theme.pctText(e.lum) + "%" : "?"
  }

  function applyScan(raw) {
    var r = Theme.parseScan(raw)
    current = r.current
    ranked = Theme.rank(r.themes)
  }
  function scanNow() {
    if (scanProc.running) return
    scanProc.command = [panel.scanScript]
    scanProc.running = true
  }

  function setSaver(name) {
    if (Theme.find(ranked, name) === null) return
    host.setPref("theme.saver", name)
  }
  function setAuto(on) {
    // Turning it on with no battery theme picked: use the darkest one.
    if (on && saver === "" && darkestName !== "") host.setPref("theme.saver", darkestName)
    host.setPref("theme.auto", on)
    if (!engine) return
    if (on && host.onBatteryNow) engine.applySaver()
    else if (!on && active) engine.restore()
  }

  // Read the theme list only when the panel opens, and again after a switch.
  onShownChanged: if (shown) scanNow()

  Process {
    id: scanProc
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: panel.applyScan(text) }
  }
  // Rescan as soon as ThemeEngine finishes a switch (however long it took).
  Connections {
    target: panel.engine
    function onBusyChanged() {
      if (panel.engine && !panel.engine.busy && panel.shown) panel.scanNow()
    }
  }

  PanelSectionHeader { width: parent.width; text: panel.t("theme.title").toUpperCase() }

  PHint { width: parent.width; text: panel.t("theme.intro") }

  PLabel {
    width: parent.width
    visible: panel.current !== ""
    text: panel.fmt(panel.t("theme.current"), panel.current, panel.bgOf(panel.current))
  }

  Dropdown {
    id: themeDrop
    width: parent.width
    label: panel.t("theme.saver")
    options: panel.rows
    value: panel.saver
    onChanged: function(v) { panel.setSaver(v) }
  }

  Button {
    text: panel.t("theme.darkest")
    bordered: true
    focusable: false
    visible: panel.darkestName !== "" && panel.saver !== panel.darkestName
    onClicked: panel.setSaver(panel.darkestName)
  }

  SwitchRow {
    width: parent.width
    label: panel.t("theme.auto")
    description: panel.t("theme.auto.desc")
    checked: panel.auto
    onClicked: panel.setAuto(!panel.auto)
  }

  PHint {
    width: parent.width
    visible: panel.active
    text: panel.previous !== "" ? panel.t("theme.active").arg(panel.previous) : panel.t("theme.active.none")
  }

  Row {
    visible: panel.engine !== null && panel.saver !== ""
    spacing: Style.space(6)
    Button {
      text: panel.t("theme.apply")
      bordered: true
      focusable: false
      onClicked: { panel.host.userAction(); panel.engine.applySaver() }
    }
    Button {
      text: panel.t("theme.restore")
      bordered: true
      focusable: false
      visible: panel.active
      onClicked: { panel.host.userAction(); panel.engine.restore() }
    }
  }

  PHint { width: parent.width; text: panel.t("theme.note") }
}
