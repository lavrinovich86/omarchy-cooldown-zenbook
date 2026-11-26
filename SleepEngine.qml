import QtQuick
import Quickshell
import Quickshell.Io
import "Sleep.js" as Sleep

// Always-on part of the Sleep feature. It owns everything stateful:
//   - reading Sandman's live settings (read only, on demand),
//   - applying a preset through Sandman's own commands, one step at a time,
//   - the "Never sleep" timer that puts the previous settings back.
//
// It is idle until something asks for work. The only timer that can run in the
// background is the Never sleep countdown, and only while a deadline is saved.
//
// How a change reaches Sandman (lgse.sandman), without editing its file here:
//   set-lid / set-screensaver / set-display / set-lock / set-sleep
//        `python3 <sandman>/sandman.py <verb> <value>` : the same script the
//        Sandman service runs. It writes sandman.json atomically, and for lock
//        and screensaver it also updates shell.json and re-arms Omarchy's idle.
//   refresh  (IPC)  tells the running Sandman service to re-read sandman.json
//        now. Its FileView also watches the file, so this is belt and braces.
//   setHibernate  (IPC) only when Sandman's root helper is installed: it asks
//        for administrator authorization and sets the systemd delay first.
Item {
  id: engine
  visible: false
  width: 0
  height: 0

  required property var host

  // Overridable so tests can point at stubs and copies of the config.
  property string sandmanScript: Quickshell.env("HOME") + "/.config/omarchy/plugins/lgse.sandman/sandman.py"
  property string python: "python3"
  property var shellCmd: ["omarchy-shell", "lgse.sandman"]
  property string hibernateHelper: "/usr/local/libexec/sandman-configure-hibernate"
  property var cliEnv: ({})
  property int startupDelayMs: 10000      // first Never sleep check after the shell starts
  property int returnRetryMs: 30000       // retry when the automatic return could not run

  // ---- State the panel reads -----------------------------------------
  property bool busy: false
  property bool available: false          // Sandman answered
  property bool stateKnown: false         // at least one read finished
  property var values: null               // { screensaver, display, lock, sleep, hibernate, lid }
  property bool stayAwake: false
  property bool lidPresent: true
  property bool sthAvailable: false
  property bool helperOk: false
  property string errorKey: ""
  property string errorDetail: ""
  property string resultKey: ""
  property var skipped: []

  readonly property var caps: ({ lidPresent: lidPresent, sthAvailable: sthAvailable, helperOk: helperOk })
  readonly property bool canHibernate: Sleep.canHibernate(caps)
  readonly property string activeId: values ? Sleep.activePreset(values, caps) : "custom"
  readonly property real neverUntil: Number(host.getPref("sleep.never.until", 0)) || 0
  readonly property int neverHours: Sleep.validNeverHours(host.getPref("sleep.never.hours", 0))
  readonly property var originalValues: Sleep.decodeSnapshot(host.getPref("sleep.original", ""))
  readonly property bool hasOriginal: originalValues !== null

  // ---- Public functions (also callable from profiles) ------------------
  function refresh() {
    if (busy) return
    startJob({ kind: "status" })
  }
  function applyBatteryPreset() { startJob({ kind: "preset", id: "battery" }) }
  function applyBalancedPreset() { startJob({ kind: "preset", id: "balanced" }) }
  function applyNeverSleep(hours) {
    var h = Sleep.validNeverHours(hours)
    if (h > 0) startJob({ kind: "never", hours: h })
  }
  function restoreOriginal() { startJob({ kind: "restore" }) }
  function allowSleepOnLidClose() { startJob({ kind: "lid" }) }

  // ---- Job machine -----------------------------------------------------
  property var job: null
  property var queuedJob: null
  property string phase: ""               // "read" | "verify"
  property var status: null
  property var target: null
  property var steps: []
  property int stepIndex: 0
  property var commit: null               // prefs to save once the change is confirmed
  property int pollCount: 0

  function startJob(j) {
    // The "once only" snapshot and the Never sleep prefs need the saved prefs.
    if (j.kind !== "status" && host.stateLoaded === false) {
      errorKey = "err.notready"
      errorDetail = ""
      if (j.kind === "return") retryReturn()
      return
    }
    if (busy) {
      if (j.kind !== "status") queuedJob = j
      return
    }
    busy = true
    job = j
    errorKey = ""
    errorDetail = ""
    resultKey = ""
    skipped = []
    steps = []
    stepIndex = 0
    target = null
    commit = null
    phase = "read"
    statusRun.go(shellCmd.concat(["status"]))
  }

  // The automatic return must not be lost when Sandman or the prefs are not
  // ready yet (right after a shell restart): try again soon.
  function retryReturn() {
    if (neverUntil <= 0 || !host.isOwner()) return
    neverTimer.stop()
    neverTimer.interval = returnRetryMs
    neverTimer.start()
  }

  function finish() {
    if (job && job.kind === "return" && errorKey !== "") retryReturn()
    busy = false
    job = null
    if (queuedJob) {
      var next = queuedJob
      queuedJob = null
      Qt.callLater(function() { engine.startJob(next) })
    }
  }

  function fail(key, detail) {
    errorKey = key
    errorDetail = String(detail || "").substring(0, 120)
    // Show what is really set now, even after a failed change.
    phase = "verify"
    target = null
    statusRun.go(shellCmd.concat(["status"]))
  }

  function takeStatus(text) {
    var s = Sleep.parseStatus(text)
    status = s
    if (!s) {
      available = false
      values = null
      return false
    }
    available = true
    stateKnown = true
    values = s.values
    stayAwake = s.stayAwake
    lidPresent = s.lidPresent
    sthAvailable = s.sthAvailable
    return true
  }

  function firstLine(text) {
    return String(text || "").split("\n")[0].trim()
  }

  // Status read finished, helper check finished: decide what to do.
  function planJob() {
    if (!status) {
      // Not running, or the plugin is off. Nothing to change.
      if (job && job.kind !== "status") { errorKey = "err.unavailable" }
      finish()
      return
    }
    if (job.kind === "status") { finish(); return }

    var cur = status.values
    var orig = originalValues
    var tgt = null
    var c = null

    if (job.kind === "preset") {
      tgt = Sleep.presetTarget(job.id, caps)
      c = { clearNever: true }
    } else if (job.kind === "never") {
      var already = Sleep.activePreset(cur, caps) === "never"
      var prev = Sleep.decodeSnapshot(host.getPref("sleep.prev", ""))
      if (!already || !prev) prev = Sleep.returnTarget(cur, orig, caps)
      tgt = Sleep.presetTarget("never", caps)
      c = { prev: Sleep.encodeSnapshot(prev), until: Sleep.deadlineFor(Date.now() / 1000, job.hours), hours: job.hours }
    } else if (job.kind === "restore") {
      if (!orig) { errorKey = "err.norestore"; finish(); return }
      tgt = orig
      c = { clearNever: true }
    } else if (job.kind === "return") {
      if (Sleep.activePreset(cur, caps) !== "never") {
        // The user changed things since. Leave their settings alone.
        clearNeverPrefs()
        finish()
        return
      }
      tgt = Sleep.decodeSnapshot(host.getPref("sleep.prev", "")) || Sleep.returnTarget(cur, orig, caps)
      c = { clearNever: true, notify: true }
    } else if (job.kind === "lid") {
      tgt = { lid: "sleep" }
      c = {}
    }
    if (!tgt) { finish(); return }

    var p = Sleep.plan(cur, tgt, caps)
    target = tgt
    commit = c
    skipped = p.skipped
    steps = p.steps
    // Save the user's own settings once, before the first change ever made.
    if (steps.length > 0 && !orig) host.setPref("sleep.original", Sleep.encodeSnapshot(cur))
    stepIndex = 0
    runNextStep()
  }

  function runNextStep() {
    if (stepIndex >= steps.length) {
      afterSteps()
      return
    }
    var st = steps[stepIndex]
    if (st.type === "cli") stepRun.go(Sleep.cliArgv(python, sandmanScript, st))
    else stepRun.go(shellCmd.concat([st.method, st.arg]))
  }

  function afterSteps() {
    var hadCli = false
    for (var i = 0; i < steps.length; i++) if (steps[i].type === "cli") hadCli = true
    if (hadCli) {
      phase = "refresh"
      stepRun.go(shellCmd.concat(["refresh"]))
    } else {
      verifyNow()
    }
  }

  function verifyNow() {
    phase = "verify"
    statusRun.go(shellCmd.concat(["status"]))
  }

  function clearNeverPrefs() {
    if (Number(host.getPref("sleep.never.until", 0)) !== 0) host.setPref("sleep.never.until", 0)
    if (String(host.getPref("sleep.prev", "")) !== "") host.setPref("sleep.prev", "")
    if (Number(host.getPref("sleep.never.hours", 0)) !== 0) host.setPref("sleep.never.hours", 0)
  }

  function commitJob() {
    if (!commit) return
    if (commit.clearNever) clearNeverPrefs()
    if (commit.prev !== undefined) {
      host.setPref("sleep.prev", commit.prev)
      host.setPref("sleep.never.hours", commit.hours)
      host.setPref("sleep.never.until", commit.until)
    }
    if (commit.notify)
      host.notify(host.i18n.t("sleep.never.ended.title"), host.i18n.t("sleep.never.ended.body"), "low")
  }

  function afterVerify() {
    // phase "verify": the status was just stored by takeStatus.
    if (errorKey !== "") { finish(); return }
    if (!status) { errorKey = "err.unavailable"; finish(); return }
    var bad = target ? Sleep.unmet(status.values, target, caps) : []
    bad = bad.filter(function(k) { return skipped.indexOf(k) < 0 })
    if (bad.length > 0) {
      errorKey = "err.verify"
      errorDetail = status.error !== "" ? status.error : bad.join(", ")
    } else {
      commitJob()
      resultKey = steps.length === 0 ? "result.nochange" : (skipped.length > 0 ? "result.nohib" : "result.ok")
    }
    finish()
  }

  // One finished command: exit code, stdout, stderr. A command that cannot
  // start never reports an exit, and a hung one never ends, so both are cut
  // off by watchdogs and reported as failures (code -2 and -3).
  component Run: Item {
    id: r
    property var env: ({})
    property string outText: ""
    property string errText: ""
    property int code: -1
    property bool outDone: false
    property bool errDone: false
    property bool exited: false
    property bool started: false
    property bool reported: false
    signal finished(int code, string out, string err)

    function go(argv) {
      outText = ""
      errText = ""
      code = -1
      outDone = false
      errDone = false
      exited = false
      started = false
      reported = false
      proc.command = argv
      proc.environment = env
      proc.running = true
      startWatch.restart()
      endWatch.restart()
    }
    function report(c, o, e) {
      if (reported) return
      reported = true
      startWatch.stop()
      endWatch.stop()
      finished(c, o, e)
    }
    function check() {
      if (outDone && errDone && exited) report(code, outText, errText)
    }

    Process {
      id: proc
      onStarted: { r.started = true; startWatch.stop() }
      stdout: StdioCollector {
        waitForEnd: true
        onStreamFinished: { r.outText = text; r.outDone = true; r.check() }
      }
      stderr: StdioCollector {
        waitForEnd: true
        onStreamFinished: { r.errText = text; r.errDone = true; r.check() }
      }
      onExited: function(exitCode) { r.code = exitCode; r.exited = true; r.check() }
    }
    Timer {
      id: startWatch
      interval: 3000
      onTriggered: if (!r.started && !r.exited) { proc.running = false; r.report(-2, "", "could not start") }
    }
    Timer {
      id: endWatch
      interval: 30000
      onTriggered: { proc.running = false; r.report(-3, "", "timed out") }
    }
  }

  Run {
    id: statusRun
    env: engine.cliEnv
    onFinished: function(code, out, err) {
      var ok = code === 0 && engine.takeStatus(out)
      if (!ok) engine.takeStatus("")
      if (engine.phase === "read") helperRun.go(["test", "-x", engine.hibernateHelper])
      else engine.afterVerify()
    }
  }

  Run {
    id: helperRun
    env: engine.cliEnv
    onFinished: function(code, out, err) {
      engine.helperOk = code === 0
      engine.planJob()
    }
  }

  Run {
    id: stepRun
    env: engine.cliEnv
    onFinished: function(code, out, err) {
      if (engine.phase === "refresh") {
        // A failed refresh is harmless: Sandman's file watcher also sees the change.
        Qt.callLater(engine.verifyNow)
        return
      }
      if (code !== 0) {
        var detail = engine.firstLine(err) !== "" ? engine.firstLine(err) : engine.firstLine(out)
        Qt.callLater(function() { engine.fail("err.step", detail) })
        return
      }
      var st = engine.steps[engine.stepIndex]
      if (st.type === "ipc") {
        if (String(out).trim() !== "true") {
          var ipcDetail = engine.firstLine(out)
          Qt.callLater(function() { engine.fail("err.step", ipcDetail) })
          return
        }
        // Sandman is busy (it may be waiting for the authorization dialog).
        engine.pollCount = 0
        pollTimer.restart()
        return
      }
      engine.stepIndex++
      Qt.callLater(engine.runNextStep)
    }
  }

  // Waits for Sandman's `saving` flag to clear after setHibernate. Runs only
  // inside that step, at most 60 s.
  Run {
    id: pollRun
    env: engine.cliEnv
    onFinished: function(code, out, err) {
      var s = Sleep.parseStatus(out)
      engine.pollCount++
      if (s && !s.saving) {
        engine.stepIndex++
        engine.runNextStep()
      } else if (engine.pollCount >= 120) {
        engine.fail("err.timeout", "")
      } else {
        pollTimer.restart()
      }
    }
  }
  Timer {
    id: pollTimer
    interval: 500
    repeat: false
    onTriggered: pollRun.go(engine.shellCmd.concat(["status"]))
  }

  // ---- Never sleep countdown ---------------------------------------------
  // Wakes at most every 5 minutes (a suspended laptop pauses timers), and only
  // while a deadline is saved. Only the owner bar instance acts on it.
  function scheduleNever(minMs) {
    neverTimer.stop()
    if (!host.isOwner()) return
    var ms = Sleep.timerMs(neverUntil, Date.now() / 1000)
    if (ms < 0) return
    neverTimer.interval = Math.max(minMs || 1000, Math.min(ms, 300000))
    neverTimer.start()
  }
  onNeverUntilChanged: scheduleNever()
  // Right after the shell starts, Sandman and the prefs may not be ready.
  Component.onCompleted: scheduleNever(startupDelayMs)

  Timer {
    id: neverTimer
    repeat: false
    onTriggered: {
      var ms = Sleep.timerMs(engine.neverUntil, Date.now() / 1000)
      if (ms < 0) return
      if (ms <= 1000) engine.startJob({ kind: "return" })
      else engine.scheduleNever()
    }
  }
}
