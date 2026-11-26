import QtQuick
import "Ambient.js" as Ambient

// Always-on, zero-overhead ambient-light controller. Reacts to host.alsLux
// samples from read-state; runs no extra processes or timers when disabled.
Item {
  id: engine
  visible: false
  required property var host

  property var state: Ambient.init()
  readonly property var cfg: Ambient.config(host.getPref)
  readonly property bool enabled: cfg.on
  readonly property bool paused: state.pausedUntil > Date.now() / 1000

  function reset() {
    state = Ambient.init()
  }

  function noteManual() {
    if (!enabled) return
    var s = Ambient.copy(state)
    s.pausedUntil = Date.now() / 1000 + Ambient.PAUSE_SEC
    s.lastApplied = -1
    s.lastLux = host.alsLux
    state = s
  }

  function evaluate() {
    if (!host.isOwner() || !host.stateLoaded) return
    var r = Ambient.step(state, { lux: host.alsLux, blPct: host.blPct }, cfg, Date.now() / 1000)
    state = r.state
    if (r.targetPct >= 0) host.setBrightnessAuto(r.targetPct)
  }

  onEnabledChanged: {
    state = Ambient.init()
    if (enabled) evaluate()
  }

  Connections {
    target: engine.host
    function onStateRead() {
      if (engine.enabled) engine.evaluate()
    }
  }
}
