import QtQuick
import Quickshell.Io

// Logs one sample every 30 s while the shell runs, from one bar instance only.
// Nothing runs between ticks: the Timer wakes up, and only then a short
// python3 process appends one row (scripts/history-append, which checks every
// field). No sample is written before the host has read the machine state once.
//
// Row: time, tempC, chip watts, battery watts (+ drawn, - charging, 0 idle,
// -999 unknown), fan rpm, battery percent, on battery (0/1).
Item {
  id: engine
  visible: false
  required property var host

  property int intervalMs: 30000      // a plain property only so a test can shorten it
  readonly property string appendScript:
    decodeURIComponent(Qt.resolvedUrl("scripts/history-append").toString().replace(/^file:\/\//, ""))

  // Signed battery watts from the host's status and its unsigned value.
  function signedBatW() {
    var w = Number(host.batW)
    if (!isFinite(w) || w < 0) return -999
    if (host.batStatus === "Discharging") return w
    if (host.batStatus === "Charging") return -w
    if (host.batStatus === "Full" || host.batStatus === "Not charging") return 0
    return -999
  }

  function sampleArgs() {
    function n(v, fallback) { v = Number(v); return isFinite(v) ? v : fallback }
    return [
      String(Math.floor(Date.now() / 1000)),
      String(Math.round(n(host.tempC, -1))),
      n(host.socW, -1).toFixed(1),
      signedBatW().toFixed(1),
      String(Math.round(n(host.fanRpm, -1))),
      String(Math.round(n(host.batPct, -1))),
      host.onBatteryNow === true ? "1" : "0"
    ]
  }

  function tick() {
    if (proc.running || !host.isOwner()) return
    if (host.batStatus === "" && host.tempC < 0) return    // state not read yet
    proc.command = ["python3", "-I", engine.appendScript].concat(engine.sampleArgs())
    proc.running = true
  }

  Timer {
    interval: engine.intervalMs
    repeat: true
    running: true
    onTriggered: engine.tick()
  }

  Process { id: proc }
}
