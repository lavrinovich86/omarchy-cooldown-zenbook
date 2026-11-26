import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Radios.js" as Radios

// Wi-Fi and Bluetooth radio switches. Reads state through scripts/radios-state
// (read-only) while the panel is on screen, every 5 s. Switching goes through
// host.act: `nmcli radio wifi on|off` (polkit lets the logged-in user do it)
// and Omarchy's `omarchy-bluetooth-power on|off`. No root, no shell strings.
Column {
  id: panel
  required property var host
  width: parent ? parent.width : 300
  spacing: Style.space(5)

  // Visible tab inside an open popup. Nothing runs otherwise.
  readonly property bool shown: panel.visible && host.popupOpen
  readonly property string readScript: decodeURIComponent(Qt.resolvedUrl("scripts/radios-state").toString().replace(/^file:\/\//, ""))

  property var st: Radios.parseState("")
  // What the switches show. A click flips them at once; reads are ignored for
  // a moment so the answer from before the command finished cannot flip them back.
  property bool wifiOn: false
  property bool btOn: false
  property double holdUntil: 0
  property bool confirmOffline: false

  function t(key) { return host.i18n.t(key) }

  function applyRead(raw) {
    st = Radios.parseState(raw)
    if (Date.now() >= holdUntil) {
      wifiOn = st.wifi === "on"
      btOn = st.bt === "on"
    }
  }

  function readNow() {
    if (readProc.running) return
    readProc.command = [panel.readScript]
    readProc.running = true
  }

  // Run switch commands as the normal user, one after another.
  function run(cmds) {
    host.userAction()
    var items = []
    for (var i = 0; i < cmds.length; i++) items.push(host.usr(cmds[i]))
    holdUntil = Date.now() + 3000
    host.act(items)
    recheck.restart()
  }

  function setWifi(on) {
    if (st.wifiHard) return
    wifiOn = on
    run([Radios.wifiCmd(on)])
  }
  function setBt(on) {
    if (st.btHard) return
    btOn = on
    run([Radios.btCmd(on)])
  }
  function goOffline() {
    if (!confirmOffline) { confirmOffline = true; confirmReset.restart(); return }
    confirmOffline = false
    wifiOn = false
    btOn = false
    run(Radios.bothOffCmds())
  }

  function fmt(tmpl, a, b) {
    var args = [a, b]
    return String(tmpl).replace(/%([12])/g, function(_, n) {
      var v = args[parseInt(n, 10) - 1]
      return v === undefined ? ("%" + n) : String(v)
    })
  }

  function wifiDesc() {
    if (st.wifiHard) return t("radios.hardware")
    if (st.wifi === "unknown") return t("radios.unknown")
    if (st.wifi === "off") return t("radios.off")
    if (st.ssid === "") return t("radios.wifi.none")
    return st.signal >= 0 ? fmt(t("radios.wifi.link"), st.ssid, st.signal) : st.ssid
  }
  function btDesc() {
    if (st.btHard) return t("radios.hardware")
    if (st.bt === "unknown") return t("radios.unknown")
    if (st.bt === "off") return t("radios.off")
    if (st.btDevices.length === 0) return t("radios.bt.none")
    return fmt(t("radios.bt.link"), st.btDevices.join(", "))
  }

  onShownChanged: {
    if (shown) readNow()
    else confirmOffline = false
  }

  Process {
    id: readProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: panel.applyRead(text)
    }
  }

  // Poll only while the panel shows, and not faster than every 5 s.
  Timer {
    interval: 5000
    running: panel.shown
    repeat: true
    onTriggered: panel.readNow()
  }
  // One extra read just after a switch, to show the real result.
  Timer {
    id: recheck
    interval: 2500
    onTriggered: { panel.holdUntil = 0; panel.readNow() }
  }
  Timer {
    id: confirmReset
    interval: 4000
    onTriggered: panel.confirmOffline = false
  }

  PanelSectionHeader { width: parent.width; text: host.i18n.t("radios.title").toUpperCase() }

  SwitchRow {
    width: parent.width
    label: panel.t("radios.wifi")
    description: panel.wifiDesc()
    checked: panel.wifiOn
    onClicked: panel.setWifi(!panel.wifiOn)
  }
  SwitchRow {
    width: parent.width
    label: panel.t("radios.bt")
    description: panel.btDesc()
    checked: panel.btOn
    onClicked: panel.setBt(!panel.btOn)
  }

  PHint { width: parent.width; text: panel.t("radios.warn") }

  Button {
    text: panel.confirmOffline ? panel.t("radios.offline.confirm") : panel.t("radios.offline")
    bordered: true
    focusable: false
    visible: Radios.canGoOffline(panel.st) || panel.wifiOn || panel.btOn
    onClicked: panel.goOffline()
  }

  PHint { width: parent.width; text: panel.t("radios.tip") }
}
