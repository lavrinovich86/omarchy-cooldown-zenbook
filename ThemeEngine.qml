import QtQuick
import Quickshell.Io
import "Theme.js" as Theme

// Always-on, no UI. Switches the desktop theme to the battery theme on battery
// and back on AC, but only when the user turned `theme.auto` on, only from one
// bar instance, and only 10 s after the power source settled. Idle otherwise:
// no timers or processes run until something asks.
//
// Prefs: theme.saver (battery theme), theme.auto (follow power), theme.active
// (saver mode is on), theme.previous (theme to go back to), theme.applied
// (theme saver mode last set, to tell a manual change from ours).
//
// Public: applySaver(), restore(), busy, lastError.
Item {
  id: engine
  visible: false
  required property var host

  // Commands, overridable so a test can point them at fakes.
  property string setCmd: "omarchy-theme-set"
  property string listCmd: "omarchy-theme-list"
  property string currentCmd: "omarchy-theme-current"
  property int debounceMs: 10000

  property string kind: ""        // "saver" | "restore" while a request runs
  property string step: ""        // "current" | "list" | "set" | ""
  property string queued: ""      // one request that arrived while busy
  property string curName: ""
  property string prevApplied: ""
  property var decision: null
  property string lastError: ""
  readonly property bool busy: step !== ""

  function t(key) { return host.i18n.t(key) }

  function applySaver() { request("saver") }
  function restore() { request("restore") }

  function request(k) {
    if (busy) { queued = k; return }
    // Cheap exits first, so nothing is spawned for a no-op.
    if (k === "restore" && host.getPref("theme.active", false) !== true) return
    if (k === "saver" && String(host.getPref("theme.saver", "")) === "") { fail(t("theme.err.nosaver")); return }
    kind = k
    lastError = ""
    step = "current"
    watchdog.interval = 15000
    watchdog.restart()
    curProc.command = [engine.currentCmd]
    curProc.running = true
  }

  function fail(msg) {
    lastError = msg
    host.message = msg
    finish()
  }

  function finish() {
    watchdog.stop()
    step = ""
    kind = ""
    var q = queued
    queued = ""
    if (q !== "") Qt.callLater(function() { engine.request(q) })
  }

  // Step 1 answer: the current theme's display name.
  function gotCurrent(text) {
    if (step !== "current") return
    curName = String(text || "").split("\n")[0]
    if (curName === "") { fail(t("theme.err.current")); return }
    step = "list"
    listProc.command = [engine.listCmd]
    listProc.running = true
  }

  // Step 2 answer: installed themes. Every name passed on is checked against this list.
  function gotList(text) {
    if (step !== "list") return
    var names = Theme.parseNames(text)
    if (names.length === 0) { fail(t("theme.err.list")); return }
    var s = {
      saver: String(host.getPref("theme.saver", "")),
      current: curName,
      active: host.getPref("theme.active", false) === true,
      previous: String(host.getPref("theme.previous", "")),
      applied: String(host.getPref("theme.applied", "")),
      installed: names
    }
    var d = kind === "saver" ? Theme.decideApply(s) : Theme.decideRestore(s)
    if (d.action === "none") { finish(); return }
    if (d.action === "clear") {      // nothing to switch back to: just leave saver mode
      host.setPref("theme.active", false)
      finish()
      return
    }
    decision = d
    if (d.action === "apply") {
      // Remember where to return to before changing anything, but only on the way in.
      prevApplied = s.applied
      if (d.setPrevious) host.setPref("theme.previous", curName)
      host.setPref("theme.active", true)
      host.setPref("theme.applied", d.target)
    }
    step = "set"
    watchdog.interval = 90000      // theme-set can wait on its lock and a wallpaper intro
    watchdog.restart()
    setProc.command = [engine.setCmd, d.target]       // one argv element, validated above
    setProc.running = true
  }

  function rollbackApply(d) {
    if (!d || d.action !== "apply") return
    host.setPref("theme.applied", prevApplied)
    if (d.setPrevious) host.setPref("theme.active", false)
  }

  function setExited(code) {
    if (step !== "set") return
    var d = decision
    if (code === 0) {
      if (d.action === "restore") host.setPref("theme.active", false)
      finish()
      return
    }
    // The change failed: undo what apply recorded, keep saver mode as it was.
    rollbackApply(d)
    fail(t("theme.err.set"))
  }

  Process {
    id: curProc
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: engine.gotCurrent(text) }
  }
  Process {
    id: listProc
    stdout: StdioCollector { waitForEnd: true; onStreamFinished: engine.gotList(text) }
  }
  Process {
    id: setProc
    onExited: function(code) { engine.setExited(code) }
  }

  // A command that never answers must not leave the engine stuck busy.
  Timer {
    id: watchdog
    onTriggered: {
      if (!engine.busy) return
      var wasSet = engine.step === "set"
      var d = engine.decision
      curProc.running = false
      listProc.running = false
      setProc.running = false
      if (wasSet) engine.rollbackApply(d)
      engine.fail(engine.t("theme.err.timeout"))
    }
  }

  // Follow the power source. The timer only runs between a change and its 10 s.
  function evaluate() {
    var a = Theme.followAction({
      auto: host.getPref("theme.auto", false) === true,
      owner: host.isOwner(),
      batStatus: String(host.batStatus || ""),
      onBattery: host.onBatteryNow === true
    })
    if (a === "saver") applySaver()
    else if (a === "restore") restore()
  }

  Connections {
    target: engine.host
    function onOnBatteryNowChanged() { follow.restart() }
  }
  Timer { id: follow; interval: engine.debounceMs; onTriggered: engine.evaluate() }
  // One look at start-up: a reboot can leave saver mode on, or start on battery.
  Component.onCompleted: follow.restart()
}
