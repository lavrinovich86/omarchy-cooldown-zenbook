import QtQuick
import Quickshell.Wayland

// Turns the ASUS keyboard backlight off after user inactivity and restores the
// prior brightness level when activity resumes. Uses Quickshell's Wayland
// IdleMonitor so nothing polls in the background.
Item {
  id: engine
  visible: false
  required property var host

  readonly property bool enabledOn: host.getPref("kbd.idle.on", false) === true
  readonly property int timeoutSec: {
    var n = Number(host.getPref("kbd.idle.sec", 30))
    return isFinite(n) && n >= 10 && n <= 600 ? Math.round(n) : 30
  }

  property int savedLevel: 0
  property bool dimmedByIdle: false

  function rearm() {
    var sec = timeoutSec
    if (idleMonitor.isIdle || idleMonitor.timeout === sec) return
    idleMonitor.timeout = sec
    if (enabledOn && host.isOwner()) rearmTimer.restart()
  }

  onTimeoutSecChanged: rearm()
  onEnabledOnChanged: {
    if (!enabledOn && dimmedByIdle) {
      dimmedByIdle = false
      if (savedLevel > 0 && host.kbdLevel === 0) host.setKbdAuto(savedLevel)
      savedLevel = 0
    }
    if (enabledOn) rearm()
  }

  Component.onCompleted: idleMonitor.timeout = timeoutSec

  Timer {
    id: rearmTimer
    interval: 150
    repeat: false
  }

  IdleMonitor {
    id: idleMonitor
    enabled: engine.enabledOn && engine.host.isOwner() && engine.host.stateLoaded && !rearmTimer.running
    // Turning off keyboard LEDs should still happen while watching video.
    respectInhibitors: false
    onIsIdleChanged: {
      if (!engine.enabledOn || !engine.host.isOwner()) return
      if (isIdle) {
        if (engine.host.kbdLevel > 0) {
          engine.savedLevel = engine.host.kbdLevel
          engine.dimmedByIdle = true
          engine.host.setKbdAuto(0)
        }
      } else {
        if (engine.dimmedByIdle) {
          var lvl = engine.savedLevel
          engine.dimmedByIdle = false
          engine.savedLevel = 0
          if (lvl > 0 && engine.host.kbdLevel === 0) engine.host.setKbdAuto(lvl)
        }
        engine.rearm()
      }
    }
  }
}
