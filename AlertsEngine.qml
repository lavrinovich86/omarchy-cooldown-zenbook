import QtQuick
import Quickshell.Io
import "Alerts.js" as Alerts

// Watches the host every 10 s and sends desktop notifications. All trigger
// rules live in Alerts.js; this file only feeds samples in and carries out the
// returned action. It acts from one bar instance only and its Timer stops when
// both alerts are switched off. The process lookups for the drain alert run
// only when that alert fires (at most once per 15 min).
Item {
  id: engine
  visible: false
  required property var host

  property int sampleMs: 10000        // a plain property only so a test can shorten it
  readonly property bool anyOn: Alerts.heatConfig(host.getPref).on || Alerts.drainConfig(host.getPref).on
  readonly property string topScript:
    decodeURIComponent(Qt.resolvedUrl("scripts/top-procs").toString().replace(/^file:\/\//, ""))

  property var heatState: Alerts.heatInit()
  property var drainState: Alerts.drainInit()
  property bool probing: false
  property real pendingWatts: 0

  function t(key) { return host.i18n.t(key) }

  function tick() {
    if (!host.isOwner()) return
    var now = Date.now() / 1000
    var h = Alerts.heatStep(heatState, { temp: host.tempC }, Alerts.heatConfig(host.getPref), now)
    heatState = h.state
    if (h.action) fireHeat(h.action)
    var d = Alerts.drainStep(drainState, { status: host.batStatus, watts: host.batW }, Alerts.drainConfig(host.getPref), now)
    drainState = d.state
    if (d.action) startDrain(d.action)
  }

  onAnyOnChanged: {
    if (anyOn) return
    // Both switched off: forget progress, keep the rate limit.
    var hs = Alerts.heatInit(), ds = Alerts.drainInit()
    hs.lastNotify = heatState.lastNotify
    ds.lastNotify = drainState.lastNotify
    heatState = hs
    drainState = ds
  }

  function fireHeat(a) {
    host.notify(t("alerts.heat.notify.title").arg(a.temp), t("alerts.heat.notify.body").arg(a.minutes), "normal")
  }

  // The first top-procs run only stores a snapshot; the second, 2 s later, has
  // CPU figures. Its first row is the busiest process group.
  function startDrain(a) {
    if (probing) { fireDrain(a.watts, null); return }
    pendingWatts = a.watts
    probing = true
    warmProc.running = true
    guard.restart()
  }

  function finishDrain(text) {
    if (!probing) return
    probing = false
    guard.stop()
    fireDrain(pendingWatts, Alerts.parseProc(text))
  }

  function fireDrain(watts, proc) {
    var w = Math.round(watts * 10) / 10
    var body = Alerts.nameable(proc)
      ? t("alerts.drain.notify.app").arg(proc.name).arg(proc.cpu).arg(w)
      : t("alerts.drain.notify.noapp").arg(w)
    host.notify(t("alerts.drain.notify.title"), body, "normal")
  }

  Timer {
    interval: engine.sampleMs
    repeat: true
    running: engine.anyOn
    onTriggered: engine.tick()
  }

  Process {
    id: warmProc
    command: ["python3", "-I", engine.topScript, "3"]
    onExited: function(code) {
      if (!engine.probing) return
      if (code === 0) gap.restart()
      else engine.finishDrain("")
    }
  }

  Timer { id: gap; interval: 2000; onTriggered: { if (engine.probing) readProc.running = true } }

  Process {
    id: readProc
    command: ["python3", "-I", engine.topScript, "3"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: engine.finishDrain(text)
    }
    onExited: function(code) { if (code !== 0) engine.finishDrain("") }
  }

  // Never wait for the lookup longer than this: send the notification without a name.
  Timer { id: guard; interval: 15000; onTriggered: engine.finishDrain("") }
}
