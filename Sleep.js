.pragma library

// Sleep feature: pure logic. No QML types, so it runs under plain node
// (see test-sleep.js).
//
// The idle settings belong to the Sandman plugin (lgse.sandman). Its values are
// seconds, 0 = off, and one lid action. This file never touches a file: it
// decides WHAT the new values are and WHICH Sandman commands apply them. The
// QML engine runs those commands.
//
// Values object (the same shape Sandman reports from `status`):
//   screensaver, display, lock, sleep, hibernate   whole seconds, 0 = off
//   lid   "system" | "nothing" | "display" | "sleep" | "hibernate"
// All times count from the start of inactivity, except hibernate, which is the
// wait after the laptop has gone to sleep.

var MAX_SECONDS = 7 * 24 * 60 * 60
var LIDS = ["system", "nothing", "display", "sleep", "hibernate"]
var TIME_KEYS = ["screensaver", "display", "lock", "sleep", "hibernate"]
// Lid actions for which Sandman keeps a sleep inhibitor, which also blocks the
// idle sleep timer (systemd reports CanSuspend "inhibited" while it is held).
var SLEEP_BLOCKING_LIDS = ["nothing", "display"]
var NEVER_HOURS = [1, 4]
var HIBERNATE_WAIT = 900

// ---- Validation --------------------------------------------------------

// Whole seconds in [0, MAX_SECONDS], or -1. Never coerces junk to 0, because 0
// means "off".
function validSeconds(v) {
  if (typeof v !== "number" && typeof v !== "string") return -1
  if (typeof v === "string" && v.trim() === "") return -1
  var n = Number(v)
  if (!isFinite(n)) return -1
  n = Math.round(n)
  if (n < 0 || n > MAX_SECONDS) return -1
  return n
}

function validLid(v) {
  return typeof v === "string" && LIDS.indexOf(v) >= 0 ? v : ""
}

// Returns a clean values object or null when any field is unusable.
function cleanValues(o) {
  if (!o || typeof o !== "object") return null
  var out = {}
  for (var i = 0; i < TIME_KEYS.length; i++) {
    var s = validSeconds(o[TIME_KEYS[i]])
    if (s < 0) return null
    out[TIME_KEYS[i]] = s
  }
  var lid = validLid(o.lid)
  if (lid === "") return null
  out.lid = lid
  return out
}

// Parses the JSON that `omarchy-shell lgse.sandman status` prints. Returns
// null when it is not usable (plugin off, shell not running, garbage).
function parseStatus(text) {
  var d
  // Take the JSON object only: a launcher may print a locale warning before it.
  var raw = String(text || "")
  var i = raw.indexOf("{")
  var j = raw.lastIndexOf("}")
  if (i < 0 || j < i) return null
  try { d = JSON.parse(raw.substring(i, j + 1)) } catch (e) { return null }
  var values = cleanValues(d)
  if (!values) return null
  return {
    values: values,
    lidPresent: d.lidPresent === true,
    stayAwake: d.stayAwake === true,
    saving: d.saving === true,
    sthAvailable: d.suspendThenHibernateAvailable === true,
    error: typeof d.error === "string" ? d.error.substring(0, 120) : ""
  }
}

function sameValues(a, b) {
  if (!a || !b) return false
  for (var i = 0; i < TIME_KEYS.length; i++) if (a[TIME_KEYS[i]] !== b[TIME_KEYS[i]]) return false
  return a.lid === b.lid
}

// ---- Snapshots stored in a pref ---------------------------------------
// Prefs keep at most 80 characters, so a snapshot is a compact array:
// [screensaver, display, lock, sleep, hibernate, "lid"]. The longest possible
// form is 70 characters (see the test).

function encodeSnapshot(values) {
  var v = cleanValues(values)
  if (!v) return ""
  return JSON.stringify([v.screensaver, v.display, v.lock, v.sleep, v.hibernate, v.lid])
}

function decodeSnapshot(text) {
  var a
  try { a = JSON.parse(String(text || "")) } catch (e) { return null }
  if (!Array.isArray(a) || a.length !== 6) return null
  return cleanValues({ screensaver: a[0], display: a[1], lock: a[2], sleep: a[3], hibernate: a[4], lid: a[5] })
}

// ---- Capabilities ------------------------------------------------------
// caps: { lidPresent, sthAvailable, helperOk }
//   sthAvailable  logind supports suspend-then-hibernate (from Sandman status)
//   helperOk      Sandman's root helper exists, which it needs to set the
//                 systemd hibernate delay (without it a hibernate value would
//                 be written but systemd would ignore the wait)

function canHibernate(caps) {
  return !!caps && caps.sthAvailable === true && caps.helperOk === true
}

// ---- Presets -----------------------------------------------------------
// presetTarget returns only the keys the preset sets. A missing key means
// "leave it alone", and it also means "ignored when matching".

var PRESET_IDS = ["battery", "balanced", "never"]

function presetTarget(id, caps) {
  caps = caps || {}
  if (id === "battery") {
    var t = { screensaver: 0, display: 60, lock: 120, sleep: 300 }
    if (caps.lidPresent !== false) t.lid = "sleep"
    if (canHibernate(caps)) t.hibernate = HIBERNATE_WAIT
    return t
  }
  if (id === "balanced") return { display: 300, lock: 300, sleep: 900 }
  if (id === "never") return { screensaver: 0, display: 0, lock: 0, sleep: 0 }
  return null
}

function matchesTarget(values, target) {
  if (!values || !target) return false
  for (var k in target) if (values[k] !== target[k]) return false
  return true
}

// "never" | "battery" | "balanced" | "custom". Never is checked first because
// it is the most specific.
function activePreset(values, caps) {
  if (!values) return "custom"
  var order = ["never", "battery", "balanced"]
  for (var i = 0; i < order.length; i++)
    if (matchesTarget(values, presetTarget(order[i], caps))) return order[i]
  return "custom"
}

// ---- Plan: values -> Sandman commands ----------------------------------
// Returns { steps, skipped }. steps run one after another:
//   { type: "cli", args: ["set-display", "60"] }   python3 sandman.py <args>
//   { type: "ipc", method: "setHibernate", arg: "900" }
// A step is only listed when the value really changes. Hibernate goes last and
// through IPC, because only the running service asks for administrator
// authorization and sets the systemd delay. When it cannot be applied it is
// listed in `skipped` instead of being written half way.

var CLI_ORDER = [
  ["lid", "set-lid"],
  ["screensaver", "set-screensaver"],
  ["display", "set-display"],
  ["lock", "set-lock"],
  ["sleep", "set-sleep"]
]

function plan(current, target, caps) {
  var steps = []
  var skipped = []
  if (!current || !target) return { steps: steps, skipped: skipped }
  for (var i = 0; i < CLI_ORDER.length; i++) {
    var key = CLI_ORDER[i][0]
    if (target[key] === undefined || target[key] === current[key]) continue
    if (key === "lid") {
      if (validLid(target.lid) === "") continue
      steps.push({ type: "cli", args: ["set-lid", target.lid] })
    } else {
      var s = validSeconds(target[key])
      if (s < 0) continue
      steps.push({ type: "cli", args: [CLI_ORDER[i][1], String(s)] })
    }
  }
  if (target.hibernate !== undefined && target.hibernate !== current.hibernate) {
    var h = validSeconds(target.hibernate)
    if (h >= 0) {
      if (canHibernate(caps) || (h === 0 && caps && caps.helperOk === true))
        steps.push({ type: "ipc", method: "setHibernate", arg: String(h) })
      else skipped.push("hibernate")
    }
  }
  return { steps: steps, skipped: skipped }
}

// Full command line for a cli step. `python` and `script` come from the caller.
function cliArgv(python, script, step) {
  return [python, script].concat(step.args)
}

// ---- Never sleep: automatic return --------------------------------------

function validNeverHours(h) {
  var n = Number(h)
  return NEVER_HOURS.indexOf(n) >= 0 ? n : 0
}

function deadlineFor(nowSec, hours) {
  var h = validNeverHours(hours)
  return h > 0 ? Math.floor(nowSec) + h * 3600 : 0
}

// What to return to when Never sleep ends. `current` are the live values before
// Never sleep was applied. If they already look like Never sleep (nothing to
// go back to), fall back to the saved snapshot and then to Balanced.
function returnTarget(current, original, caps) {
  if (current && !matchesTarget(current, presetTarget("never", caps))) return cleanValues(current)
  if (original) return cleanValues(original)
  var b = presetTarget("balanced", caps)
  return {
    screensaver: current ? current.screensaver : 150, display: b.display, lock: b.lock,
    sleep: b.sleep, hibernate: current ? current.hibernate : 0, lid: current ? current.lid : "system"
  }
}

// Milliseconds a Timer should wait. 0 means due now. A deadline is never more
// than 4 h ahead, so anything further is junk (-1).
function timerMs(deadlineSec, nowSec) {
  var d = Number(deadlineSec)
  if (!isFinite(d) || d <= 0) return -1
  var left = Math.floor(d - nowSec)
  if (left > 4 * 3600 + 60) return -1
  return left <= 0 ? 0 : left * 1000
}

// ---- Words for the panel -----------------------------------------------
// Structured so the QML can translate. Each item: { key, a, b } where key is
// an i18n key suffix and a, b are the %1 and %2 text parts.

function durationParts(sec) {
  var s = Math.round(Number(sec))
  if (!isFinite(s) || s <= 0) return { key: "dur.s", a: "0" }
  if (s < 60) return { key: "dur.s", a: String(s) }
  if (s < 3600) {
    var m = Math.round(s / 60)
    if (m < 60) return { key: "dur.min", a: String(m) }
  }
  var h = Math.floor(s / 3600)
  var rest = Math.round((s - h * 3600) / 60)
  if (rest === 60) { h += 1; rest = 0 }
  if (rest === 0) return { key: "dur.h", a: String(h) }
  return { key: "dur.hmin", a: String(h), b: String(rest) }
}

// Lines for the "what is set now" list, in plain words.
//   [{ key: "line.display", dur: {key,a,b} | null }]
function describe(values) {
  var v = cleanValues(values)
  if (!v) return []
  function line(name, secs) {
    return secs > 0 ? { key: "line." + name, dur: durationParts(secs) } : { key: "line." + name + ".off", dur: null }
  }
  var out = [line("display", v.display), line("lock", v.lock), line("sleep", v.sleep), line("screensaver", v.screensaver)]
  out.push(v.hibernate > 0 ? { key: "line.hibernate", dur: durationParts(v.hibernate) } : { key: "line.hibernate.off", dur: null })
  var lidKey = "line.lid." + v.lid
  if (v.lid === "sleep" && v.hibernate > 0) lidKey = "line.lid.sleephib"
  out.push({ key: lidKey, dur: null })
  return out
}

// True when the idle sleep timer is set but Sandman's own lid inhibitor stops it.
function sleepBlockedByLid(values) {
  return !!values && values.sleep > 0 && SLEEP_BLOCKING_LIDS.indexOf(values.lid) >= 0
}

// Remaining time text parts for the Never sleep countdown.
function remainingParts(deadlineSec, nowSec) {
  var left = Math.floor(Number(deadlineSec) - nowSec)
  if (!isFinite(left) || left <= 0) return null
  return durationParts(Math.max(60, Math.round(left / 60) * 60))
}

// Plain-words result of an apply: which wanted keys are not set in `values`.
function unmet(values, target, caps) {
  var bad = []
  for (var k in target) {
    if (k === "hibernate" && !canHibernate(caps) && target.hibernate > 0) continue
    if (values[k] !== target[k]) bad.push(k)
  }
  return bad
}
