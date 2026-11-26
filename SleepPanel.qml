import QtQuick
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Sleep.js" as Sleep

// Sleep and screen presets for battery life. The settings belong to the
// Sandman plugin; SleepEngine applies them. This panel only shows them and
// has the buttons.
Column {
  id: panel
  required property var host          // the BarWidget root
  property var engine: null           // the SleepEngine (always on); set by the lead
  width: parent ? parent.width : 300
  spacing: Style.space(5)

  // The lead's profiles call these. They need `engine` to be set.
  function applyBatteryPreset() { if (engine) engine.applyBatteryPreset() }
  function applyBalancedPreset() { if (engine) engine.applyBalancedPreset() }

  function t(key) { return host.i18n.t("sleep." + key) }
  function tf(key, a, b) {
    var args = [a, b]
    return String(t(key)).replace(/%([12])/g, function(_, n) {
      var v = args[parseInt(n, 10) - 1]
      return v === undefined ? ("%" + n) : String(v)
    })
  }
  function durText(d) { return d ? tf(d.key, d.a, d.b) : "" }
  function lineText(l) { return l.dur ? tf(l.key, durText(l.dur)) : t(l.key) }

  readonly property bool shown: panel.visible && panel.host.popupOpen === true
  readonly property bool ready: engine !== null && engine.available && engine.values !== null
  readonly property string activeId: ready ? engine.activeId : "custom"
  readonly property bool neverOn: ready && engine.activeId === "never"
  property real nowSec: Date.now() / 1000

  // Refresh only while this tab is visible inside an open popup, then every 30 s.
  function refresh() { if (engine) { engine.refresh(); nowSec = Date.now() / 1000 } }
  onShownChanged: if (shown) refresh()
  Timer {
    interval: 30000
    repeat: true
    running: panel.shown && panel.engine !== null
    onTriggered: panel.refresh()   // also moves nowSec on
  }

  readonly property var lines: ready ? Sleep.describe(engine.values) : []
  readonly property var batteryOptions: [
    { value: "battery", label: t("preset.battery") },
    { value: "balanced", label: t("preset.balanced") }
  ]
  readonly property var neverOptions: [
    { value: "1", label: t("never.1h") },
    { value: "4", label: t("never.4h") }
  ]
  readonly property real neverHoursLeft: neverOn && engine.neverUntil > 0 ? engine.neverUntil : 0
  readonly property var neverLeft: neverHoursLeft > 0 ? Sleep.remainingParts(neverHoursLeft, nowSec) : null
  readonly property real liveWatts: (host.batStatus === "Discharging" && host.batW > 0) ? host.batW : -1

  PanelSectionHeader { text: panel.t("title").toUpperCase() }

  // ---- Problems first ------------------------------------------------------
  PLabel {
    width: parent.width
    visible: panel.engine !== null && panel.engine.stateKnown && !panel.engine.available
    color: Commons.Color.urgent
    text: panel.t("err.unavailable")
  }
  PLabel {
    width: parent.width
    visible: panel.engine !== null && panel.engine.errorKey !== "" && panel.engine.errorKey !== "err.unavailable"
    color: Commons.Color.urgent
    text: panel.engine ? panel.tf(panel.engine.errorKey, panel.engine.errorDetail) : ""
  }

  // Never sleep warning: visible while it is on.
  Rectangle {
    width: parent.width
    visible: panel.neverOn
    height: neverCol.implicitHeight + Style.space(8)
    radius: Style.cornerRadius
    color: Qt.rgba(Commons.Color.urgent.r, Commons.Color.urgent.g, Commons.Color.urgent.b, 0.18)
    border.width: Math.max(1, Style.normalBorderWidth)
    border.color: Commons.Color.urgent
    Column {
      id: neverCol
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.margins: Style.space(5)
      spacing: Style.space(2)
      PLabel {
        width: parent.width
        font.bold: true
        text: panel.neverLeft ? panel.tf("never.warn", panel.durText(panel.neverLeft)) : panel.t("never.warn.noclock")
      }
      PHint { width: parent.width; text: panel.t("never.hint") }
    }
  }

  PLabel {
    width: parent.width
    visible: panel.ready && panel.engine.stayAwake
    color: Commons.Color.urgent
    text: panel.t("stayawake")
  }

  // ---- What is set now ---------------------------------------------------
  PLabel {
    width: parent.width
    visible: panel.ready
    font.bold: true
    text: panel.tf("active", panel.t("preset." + panel.activeId))
  }
  Column {
    width: parent.width
    visible: panel.ready
    spacing: Style.space(1)
    Repeater {
      model: panel.lines
      delegate: PLabel {
        required property var modelData
        width: parent.width
        text: panel.lineText(modelData)
      }
    }
  }
  PHint { width: parent.width; visible: panel.ready; text: panel.t("hint.times") }

  Item {
    width: parent.width
    visible: panel.ready && Sleep.sleepBlockedByLid(panel.engine.values)
    height: lidCol.implicitHeight
    Column {
      id: lidCol
      width: parent.width
      spacing: Style.space(3)
      PLabel { width: parent.width; color: Commons.Color.urgent; text: panel.t("lidblock") }
      Button {
        text: panel.t("lidfix")
        bordered: true
        onClicked: if (panel.engine && !panel.engine.busy) panel.engine.allowSleepOnLidClose()
      }
    }
  }

  PanelSeparator {}

  // ---- Presets -----------------------------------------------------------
  PanelSectionHeader { text: panel.t("presets").toUpperCase() }
  ButtonGroup {
    options: panel.batteryOptions
    value: panel.activeId
    focusable: false
    onChanged: function(v) {
      if (!panel.engine || panel.engine.busy) return
      if (v === "battery") panel.engine.applyBatteryPreset()
      else if (v === "balanced") panel.engine.applyBalancedPreset()
    }
  }
  PHint {
    width: parent.width
    text: panel.t("hint.battery")
      + (panel.ready ? (panel.engine.canHibernate ? panel.t("hint.battery.hib")
          : (panel.engine.sthAvailable ? panel.t("hint.battery.nohelper") : panel.t("hint.battery.nosupport"))) : "")
  }
  PHint { width: parent.width; text: panel.t("hint.balanced") }
  PHint {
    width: parent.width
    text: panel.t("hint.why") + (panel.liveWatts > 0 ? " " + panel.tf("hint.watts", (Math.round(panel.liveWatts * 10) / 10).toFixed(1)) : "")
  }

  PanelSeparator {}

  // ---- Never sleep ---------------------------------------------------------
  PanelSectionHeader { text: panel.t("never.title").toUpperCase() }
  Row {
    spacing: Style.spacing.md
    PLabel {
      anchors.verticalCenter: parent.verticalCenter
      text: panel.t("never.for")
    }
    ButtonGroup {
      options: panel.neverOptions
      value: panel.neverOn && panel.engine.neverHours > 0 ? String(panel.engine.neverHours) : ""
      focusable: false
      onChanged: function(v) { if (panel.engine && !panel.engine.busy) panel.engine.applyNeverSleep(Number(v)) }
    }
  }

  PanelSeparator {}

  // ---- Restore -----------------------------------------------------------
  Button {
    text: panel.t("restore")
    bordered: true
    enabled: panel.engine !== null && !panel.engine.busy && panel.engine.hasOriginal
    opacity: panel.engine && panel.engine.hasOriginal ? 1 : 0.4
    onClicked: if (panel.engine && !panel.engine.busy && panel.engine.hasOriginal) panel.engine.restoreOriginal()
  }
  PHint {
    width: parent.width
    text: panel.engine && panel.engine.hasOriginal ? panel.t("restore.hint") : panel.t("restore.none")
  }

  PHint {
    width: parent.width
    visible: panel.engine !== null && (panel.engine.busy || panel.engine.resultKey !== "")
    text: panel.engine ? (panel.engine.busy ? panel.t("busy") : panel.t(panel.engine.resultKey)) : ""
  }
}
