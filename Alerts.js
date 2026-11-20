.pragma library

// Trigger logic for the alerts. No QML types and no clock reads here: every
// function takes the time as an argument, so node can test all of it
// (see test-alerts.js). The engine feeds one sample every 10 s and carries out
// the returned action.
//
//   heatStep(state, sample, cfg, now)  -> { state, action }
//   drainStep(state, sample, cfg, now) -> { state, action }
//
// `now` is in seconds. `state` is never changed, a new object is returned.
// `action` is null or { type: "heat", temp, minutes } / { type: "drain", watts, minutes }.
//
// Heat sample:  { temp }              whole degrees, -1 = unknown
// Drain sample: { status, watts }     host.batStatus and host.batW (-1 = unknown)
//
// Rules shared by both alerts:
//  - A notification latches the alert. It re-arms only after the value has
//    stayed low for 2 minutes (heat: below the threshold minus 8 degrees,
//    drain: below the threshold).
//  - A rate limit applies on top (heat 10 min, drain 15 min), counted from the
//    last notification, also across re-arms. A trigger held back by the limit
//    is not lost: it fires when the limit ends if the condition still holds.
//  - An unknown value, a gap of more than 30 s between samples (suspend, stalled
//    shell) or a clock that went backwards restarts the "for how long" timers.
//    It never fires on missing data.
//  - Thresholds are read from `cfg` on every call, so changing them live takes
//    effect at once. A lowered threshold counts from the first sample that meets
//    the new one.

var DEFAULTS = {
  heat: { on: true, temp: 90, minutes: 3 },
  drain: { on: true, watts: 15, minutes: 3 }
}

var HEAT_HYSTERESIS = 8        // degrees below the threshold needed to re-arm
var HEAT_REARM_SEC = 120
var HEAT_MIN_GAP_SEC = 600
var DRAIN_REARM_SEC = 120
var DRAIN_MIN_GAP_SEC = 900
var MAX_SAMPLE_GAP_SEC = 30
var WINDOW_SLACK_SEC = 12      // the oldest sample may be one interval younger than the duration
var MIN_DRAIN_SAMPLES = 3
var NAMED_CPU_MIN = 5          // below this CPU percent no app is named

function num(v, lo, hi, fallback) {
  var n = typeof v === "string" && v.trim() !== "" ? Number(v) : v
  if (typeof n !== "number" || !isFinite(n) || n < lo || n > hi) return fallback
  return n
}

function flag(v, fallback) {
  if (v === true || v === "true" || v === 1) return true
  if (v === false || v === "false" || v === 0) return false
  return fallback
}

// Reads the six prefs through get(key, fallback) and returns clean values.
function heatConfig(get) {
  var d = DEFAULTS.heat
  return {
    on: flag(get("alerts.heat.on", d.on), d.on),
    temp: Math.round(num(get("alerts.heat.temp", d.temp), 40, 110, d.temp)),
    minutes: Math.round(num(get("alerts.heat.minutes", d.minutes), 1, 60, d.minutes))
  }
}

function drainConfig(get) {
  var d = DEFAULTS.drain
  return {
    on: flag(get("alerts.drain.on", d.on), d.on),
    watts: num(get("alerts.drain.watts", d.watts), 1, 200, d.watts),
    minutes: Math.round(num(get("alerts.drain.minutes", d.minutes), 1, 60, d.minutes))
  }
}

function heatInit() {
  return { hotSince: null, coolSince: null, latched: false, lastNotify: null, lastSample: null }
}

function drainInit() {
  return { samples: [], belowSince: null, latched: false, lastNotify: null, lastSample: null }
}

function copyHeat(s) {
  var base = heatInit()
  var o = s || {}
  return {
    hotSince: typeof o.hotSince === "number" ? o.hotSince : base.hotSince,
    coolSince: typeof o.coolSince === "number" ? o.coolSince : base.coolSince,
    latched: o.latched === true,
    lastNotify: typeof o.lastNotify === "number" ? o.lastNotify : base.lastNotify,
    lastSample: typeof o.lastSample === "number" ? o.lastSample : base.lastSample
  }
}

function copyDrain(s) {
  var base = drainInit()
  var o = s || {}
  return {
    samples: Array.isArray(o.samples) ? o.samples.slice() : base.samples,
    belowSince: typeof o.belowSince === "number" ? o.belowSince : base.belowSince,
    latched: o.latched === true,
    lastNotify: typeof o.lastNotify === "number" ? o.lastNotify : base.lastNotify,
    lastSample: typeof o.lastSample === "number" ? o.lastSample : base.lastSample
  }
}

function known(v) {
  return typeof v === "number" && isFinite(v) && v >= 0
}

// True when the sample stream is not continuous. Also pulls lastNotify back if
// the clock went backwards, so the rate limit cannot lock the alert for hours.
function brokenStream(s, now) {
  if (s.lastSample === null) return false
  var broken = now < s.lastSample || now - s.lastSample > MAX_SAMPLE_GAP_SEC
  if (broken && s.lastNotify !== null && s.lastNotify > now) s.lastNotify = now
  return broken
}

function heatStep(state, sample, cfg, now) {
  var s = copyHeat(state)
  var c = cfg || DEFAULTS.heat
  var temp = sample ? sample.temp : -1

  if (!c.on) {
    s.hotSince = null; s.coolSince = null; s.latched = false; s.lastSample = null
    return { state: s, action: null }
  }

  var broken = brokenStream(s, now)
  s.lastSample = now
  if (broken) { s.hotSince = null; s.coolSince = null }
  if (!known(temp)) {
    s.hotSince = null
    s.coolSince = null
    return { state: s, action: null }
  }

  if (temp >= c.temp) {
    if (s.hotSince === null) s.hotSince = now
  } else {
    s.hotSince = null
  }

  if (s.latched) {
    if (temp < c.temp - HEAT_HYSTERESIS) {
      if (s.coolSince === null) s.coolSince = now
      if (now - s.coolSince >= HEAT_REARM_SEC) { s.latched = false; s.coolSince = null }
    } else {
      s.coolSince = null
    }
    return { state: s, action: null }
  }
  s.coolSince = null

  var held = s.hotSince !== null && now - s.hotSince >= c.minutes * 60
  var allowed = s.lastNotify === null || now - s.lastNotify >= HEAT_MIN_GAP_SEC
  if (held && allowed) {
    s.latched = true
    s.lastNotify = now
    return { state: s, action: { type: "heat", temp: Math.round(temp), minutes: c.minutes } }
  }
  return { state: s, action: null }
}

function average(samples) {
  var sum = 0
  for (var i = 0; i < samples.length; i++) sum += samples[i].w
  return samples.length ? sum / samples.length : 0
}

function drainStep(state, sample, cfg, now) {
  var s = copyDrain(state)
  var c = cfg || DEFAULTS.drain
  var status = sample && typeof sample.status === "string" ? sample.status : ""
  var watts = sample ? sample.watts : -1

  if (!c.on) {
    s.samples = []; s.belowSince = null; s.latched = false; s.lastSample = null
    return { state: s, action: null }
  }

  var broken = brokenStream(s, now)
  s.lastSample = now
  if (broken) { s.samples = []; s.belowSince = null }

  if (status === "") {                         // not read yet
    s.samples = []; s.belowSince = null
    return { state: s, action: null }
  }

  if (status !== "Discharging") {              // plugged in: nothing is drawn from the battery
    s.samples = []
    if (s.latched) {
      if (s.belowSince === null) s.belowSince = now
      if (now - s.belowSince >= DRAIN_REARM_SEC) { s.latched = false; s.belowSince = null }
    } else {
      s.belowSince = null
    }
    return { state: s, action: null }
  }

  if (!known(watts)) {                         // discharging, but no reading
    s.samples = []; s.belowSince = null
    return { state: s, action: null }
  }

  var dur = c.minutes * 60
  s.samples.push({ t: now, w: watts })
  var kept = []
  for (var i = 0; i < s.samples.length; i++) if (s.samples[i].t >= now - dur) kept.push(s.samples[i])
  s.samples = kept

  if (s.latched) {
    if (watts < c.watts) {
      if (s.belowSince === null) s.belowSince = now
      if (now - s.belowSince >= DRAIN_REARM_SEC) { s.latched = false; s.belowSince = null }
    } else {
      s.belowSince = null
    }
    return { state: s, action: null }
  }
  s.belowSince = null

  var covered = s.samples.length >= MIN_DRAIN_SAMPLES && s.samples[0].t <= now - dur + WINDOW_SLACK_SEC
  var avg = average(s.samples)
  var allowed = s.lastNotify === null || now - s.lastNotify >= DRAIN_MIN_GAP_SEC
  if (covered && avg >= c.watts && allowed) {
    s.latched = true
    s.lastNotify = now
    return { state: s, action: { type: "drain", watts: Math.round(avg * 10) / 10, minutes: c.minutes } }
  }
  return { state: s, action: null }
}

// Reads the output of scripts/top-procs. Returns { name, cpu } for the first row
// or null when the output is bad, the snapshot was cold or the row has no name.
function parseProc(text) {
  var d
  try { d = JSON.parse(String(text)) } catch (e) { return null }
  if (!d || typeof d !== "object" || d.warm !== true || !Array.isArray(d.rows) || d.rows.length === 0) return null
  var r = d.rows[0]
  if (!r || typeof r.name !== "string" || typeof r.cpu !== "number" || !isFinite(r.cpu) || r.cpu < 0) return null
  // The name comes from another program and goes into a notification that may be
  // shown as styled text, and through .arg() which rescans for %1. Keep letters,
  // digits and plain punctuation only.
  var name = r.name.replace(/[\u0000-\u001f\u007f<>&"'%`\\]/g, " ").replace(/\s+/g, " ").trim().substring(0, 28)
  if (name === "") return null
  return { name: name, cpu: Math.round(r.cpu) }
}

// True when the process is busy enough to be named in the notification.
function nameable(proc) {
  return !!proc && proc.cpu >= NAMED_CPU_MIN
}
