import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Power tweaks: runtime power knobs applied through the root helper
// (`tune <knob> on|off`, `tdp set|reset`). Nothing here survives a reboot.
// The shown state is read from `sudo -n <helper> tune status`, only while the
// popup is open and this panel is visible.
Column {
  id: panel
  required property var host          // the BarWidget root
  width: parent ? parent.width : 300
  spacing: Style.space(5)

  // Fixed lists: nothing else is ever sent to the helper.
  readonly property var allKnobs: ["wifi", "aspm", "pci", "audio", "nmi", "writeback"]
  readonly property var shownKnobs: ["wifi", "aspm", "pci", "audio", "nmi", "writeback", "gpu"]
  readonly property var tdpSteps: ["10", "15", "20", "25"]

  // knob -> "0" | "1" | "na"; "" until the first status arrives.
  property var knobState: ({})
  // knob -> true when the helper changed it and can restore it.
  property var knobOwned: ({})
  property bool statusLoaded: false
  property bool tdpAvailable: false
  property string tdpCurrent: "-"     // watts the chip reports now, or "-"
  property string tdpSet: "-"         // watts this helper last set, or "-"
  property string tdpRestore: "-"     // "1" can restore, "0" cannot, "-" nothing set

  readonly property bool usable: host.helperOk === true
  readonly property bool watching: host.popupOpen === true && visible && usable
  readonly property bool squeezed: {
    var any = false
    for (var i = 0; i < allKnobs.length; i++) {
      var s = knobState[allKnobs[i]]
      if (s === "1") any = true
      else if (s === "0") return false
    }
    return any
  }

  function stateOf(k) { var s = knobState[k]; return s === undefined ? "" : s }

  // ---- Called by the lead from a profile, and by the master switch ---------
  function squeezeOn() { if (usable) { host.act([host.hlp(["tune", "all", "on"])]); assume(allKnobs, "1"); refreshSoon() } }
  function squeezeOff() { if (usable) { host.act([host.hlp(["tune", "all", "off"])]); refreshSoon() } }

  function setKnob(k, on) {
    if (shownKnobs.indexOf(k) < 0 || !usable) return
    host.userAction()
    if (!on && stateOf(k) === "1" && knobOwned[k] !== true) {
      host.message = host.i18n.t("tweaks.system")
      return
    }
    host.act([host.hlp(["tune", k, on ? "on" : "off"])])
    if (on) assume([k], "1")
    refreshSoon()
  }

  function setTdp(v) {
    if (!usable || !tdpAvailable) return
    if (v === "default" && tdpSet === "-") return
    if (v === tdpSet) return
    host.userAction()
    if (v === "default") {
      // The original limits cannot be read on every chip, so hand control back
      // to the firmware by re-applying the platform profile, then forget the
      // limit this helper set.
      host.tdpDefault()
      host.act([host.hlp(["tdp", "release"])])
    } else if (tdpSteps.indexOf(v) >= 0) {
      host.act([host.hlp(["tdp", "set", v])])
      host.setPref("tdp.active", true)
    } else {
      return
    }
    refreshSoon()
  }

  // Show the expected state at once; the next status read corrects it.
  function assume(list, value) {
    var m = Object.assign({}, knobState), o = Object.assign({}, knobOwned)
    for (var i = 0; i < list.length; i++) {
      if (m[list[i]] !== "0") continue
      m[list[i]] = value
      o[list[i]] = true
    }
    knobState = m
    knobOwned = o
  }

  function refresh() { if (watching && !statusProc.running) statusProc.running = true }
  function refreshSoon() { soon.left = 2; soon.restart() }

  // Accepts only the exact lines the helper prints; anything else is ignored.
  function parseStatus(text) {
    var lines = String(text || "").split("\n")
    var st = {}, own = {}, avail = false, cur = "-", set = "-", restore = "-", seen = 0
    for (var i = 0; i < lines.length && i < 64; i++) {
      var m = /^(tune|own)_(wifi|aspm|pci|audio|nmi|writeback|gpu)=(0|1|na)$/.exec(lines[i])
      if (m) {
        if (m[1] === "tune") { st[m[2]] = m[3]; seen++ }
        else own[m[2]] = m[3] === "1"
        continue
      }
      m = /^tdp_(available|current|set|restore)=([0-9]{1,3}|-)$/.exec(lines[i])
      if (!m) continue
      if (m[1] === "available") avail = m[2] === "1"
      else if (m[1] === "current") cur = m[2]
      else if (m[1] === "set") set = m[2]
      else restore = m[2]
    }
    if (seen === 0) return
    knobState = st
    knobOwned = own
    tdpAvailable = avail
    tdpCurrent = cur
    tdpSet = set
    tdpRestore = restore
    statusLoaded = true
  }

  Process {
    id: statusProc
    command: ["sudo", "-n", String(panel.host.helper), "tune", "status"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: panel.parseStatus(text)
    }
  }
  Timer {
    interval: 5000
    repeat: true
    triggeredOnStart: true
    running: panel.watching
    onTriggered: panel.refresh()
  }
  // After a change: look again shortly, and once more when the queue is surely done.
  Timer {
    id: soon
    property int left: 0
    interval: 800
    onTriggered: { panel.refresh(); if (--left > 0) restart() }
  }

  // ---- UI ----------------------------------------------------------------
  PanelSectionHeader { text: panel.host.i18n.t("tweaks.title").toUpperCase() }
  PHint { width: parent.width; text: panel.host.i18n.t("tweaks.intro") }
  PHint {
    width: parent.width
    visible: !panel.usable
    color: Commons.Color.urgent
    text: panel.host.i18n.t("tweaks.helper")
  }

  Column {
    width: parent.width
    spacing: panel.spacing
    enabled: panel.usable
    opacity: panel.usable ? 1 : 0.5

    SwitchRow {
      width: parent.width
      label: panel.host.i18n.t("tweaks.all")
      description: panel.host.i18n.t("tweaks.all.desc")
      checked: panel.squeezed
      onClicked: {
        panel.host.userAction()
        if (panel.squeezed) panel.squeezeOff(); else panel.squeezeOn()
      }
    }

    PanelSeparator { width: parent.width }

    Repeater {
      model: panel.shownKnobs
      SwitchRow {
        id: row
        required property string modelData
        readonly property string st: panel.stateOf(modelData)
        width: parent.width
        enabled: st !== "na"
        opacity: st === "na" ? 0.5 : 1
        label: panel.host.i18n.t("tweaks." + modelData)
        description: {
          if (st === "na") return panel.host.i18n.t("tweaks.na")
          var d = panel.host.i18n.t("tweaks." + modelData + ".desc")
          if (st === "1" && panel.statusLoaded && panel.knobOwned[modelData] !== true)
            d += " " + panel.host.i18n.t("tweaks.system")
          return d
        }
        checked: st === "1"
        onClicked: panel.setKnob(modelData, st !== "1")
      }
    }

    PanelSeparator { width: parent.width }

    PanelSectionHeader { text: panel.host.i18n.t("tweaks.tdp.title").toUpperCase() }
    ButtonGroup {
      visible: panel.tdpAvailable
      focusable: false
      options: {
        var list = []
        for (var i = 0; i < panel.tdpSteps.length; i++)
          list.push({ value: panel.tdpSteps[i], label: panel.host.i18n.t("tweaks.tdp.watts").arg(panel.tdpSteps[i]) })
        list.push({ value: "default", label: panel.host.i18n.t("tweaks.tdp.default") })
        return list
      }
      value: panel.tdpSteps.indexOf(panel.tdpSet) >= 0 ? panel.tdpSet : (panel.tdpSet === "-" ? "default" : "")
      onChanged: function(v) { panel.setTdp(v) }
    }
    PHint {
      width: parent.width
      text: {
        if (!panel.tdpAvailable) return panel.host.i18n.t("tweaks.tdp.missing")
        var t = panel.host.i18n.t("tweaks.tdp.hint")
        if (panel.tdpCurrent !== "-") t += " " + panel.host.i18n.t("tweaks.tdp.now").arg(panel.tdpCurrent)
        return t
      }
    }
  }
}
