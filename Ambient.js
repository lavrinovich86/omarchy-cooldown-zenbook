.pragma library

// Pure logic for ambient-light auto-brightness (HID ALS via Linux IIO).
// No QML types and no clock reads here so node can test every rule.
//
//   luxFrom(raw, scale, offset) -> lux (>= 0) or -1 when invalid
//   targetBrightness(lux, minPct, maxPct) -> 5..100
//   step(state, sample, cfg, nowSec) -> { state, targetPct }   (-1 = no change)

var DEFAULTS = { on: false, minPct: 15, maxPct: 100 }
var DEADBAND_PCT = 5           // ignore tiny fluctuations so the panel does not flicker
var MANUAL_DIFF_PCT = 6        // difference from our last write that counts as a manual override
var PAUSE_SEC = 900            // 15 min backoff after manual brightness adjustment
var LUX_FULL = 1000            // lux at which target reaches maxPct
var LUX_BREAK_RATIO = 3.0      // dramatic light shift that resumes early from manual pause
var LUX_BREAK_DELTA = 15

function finite(v) {
  return typeof v === "number" && isFinite(v)
}

function clamp(v, lo, hi) {
  return Math.max(lo, Math.min(hi, v))
}

function luxFrom(raw, scale, offset) {
  var r = Number(raw)
  var s = scale === undefined || scale === "" || scale === null ? 1 : Number(scale)
  var o = offset === undefined || offset === "" || offset === null ? 0 : Number(offset)
  if (!isFinite(r) || !isFinite(s) || !isFinite(o) || s <= 0) return -1
  var lux = (r + o) * s
  if (!isFinite(lux) || lux < 0 || lux > 200000) return -1
  return Math.round(lux * 10) / 10
}

function config(get) {
  var on = get("als.auto", DEFAULTS.on) === true
  var rawMin = Number(get("als.min", DEFAULTS.minPct))
  var rawMax = Number(get("als.max", DEFAULTS.maxPct))
  var minPct = isFinite(rawMin) ? clamp(Math.round(rawMin), 5, 60) : DEFAULTS.minPct
  var maxPct = isFinite(rawMax) ? clamp(Math.round(rawMax), minPct + 10, 100) : DEFAULTS.maxPct
  return { on: on, minPct: minPct, maxPct: maxPct }
}

function init() {
  return { lastApplied: -1, lastLux: -1, pausedUntil: 0, lastApplyAt: 0 }
}

function copy(s) {
  var o = s || {}
  return {
    lastApplied: finite(o.lastApplied) ? o.lastApplied : -1,
    lastLux: finite(o.lastLux) ? o.lastLux : -1,
    pausedUntil: finite(o.pausedUntil) ? o.pausedUntil : 0,
    lastApplyAt: finite(o.lastApplyAt) ? o.lastApplyAt : 0
  }
}

// Smooth logarithmic lux -> brightness curve.
//   0 lux -> minPct (15%), 5 lux -> ~37%, 50 lux -> ~63%, 250 lux -> ~83%, 1000+ lux -> maxPct.
function targetBrightness(lux, minPct, maxPct) {
  var lo = clamp(Math.round(finite(minPct) ? minPct : DEFAULTS.minPct), 5, 90)
  var hi = clamp(Math.round(finite(maxPct) ? maxPct : DEFAULTS.maxPct), lo, 100)
  if (!finite(lux) || lux <= 0) return lo
  var norm = Math.log(1 + lux) / Math.log(1 + LUX_FULL)
  return clamp(Math.round(lo + (hi - lo) * clamp(norm, 0, 1)), lo, hi)
}

function bigLightShift(prevLux, curLux) {
  if (!finite(prevLux) || prevLux < 0 || !finite(curLux) || curLux < 0) return false
  if (Math.abs(curLux - prevLux) < LUX_BREAK_DELTA) return false
  var hi = Math.max(prevLux, curLux) + 1
  var lo = Math.min(prevLux, curLux) + 1
  return hi / lo >= LUX_BREAK_RATIO
}

// Evaluates one sample { lux, blPct } at unix time `nowSec`.
function step(state, sample, cfg, nowSec) {
  var s = copy(state)
  var c = cfg || DEFAULTS
  var now = finite(nowSec) ? nowSec : 0
  if (!c.on) {
    return { state: init(), targetPct: -1 }
  }
  var lux = sample && finite(sample.lux) ? sample.lux : -1
  var blPct = sample && finite(sample.blPct) ? sample.blPct : -1
  if (lux < 0 || blPct < 0) {
    return { state: s, targetPct: -1 }
  }

  // Clock went backwards: clear any future pause.
  if (s.pausedUntil > now + PAUSE_SEC + 60) s.pausedUntil = 0

  // Detect manual brightness override (after our previous write had time to land).
  if (s.lastApplied >= 0 && now - s.lastApplyAt >= 4 && Math.abs(blPct - s.lastApplied) >= MANUAL_DIFF_PCT) {
    s.pausedUntil = now + PAUSE_SEC
    s.lastApplied = -1
    s.lastLux = lux
    return { state: s, targetPct: -1 }
  }

  if (s.pausedUntil > now) {
    if (!bigLightShift(s.lastLux, lux)) {
      return { state: s, targetPct: -1 }
    }
    s.pausedUntil = 0
  }

  var want = targetBrightness(lux, c.minPct, c.maxPct)
  if (Math.abs(want - blPct) < DEADBAND_PCT) {
    s.lastLux = lux
    return { state: s, targetPct: -1 }
  }

  s.lastApplied = want
  s.lastLux = lux
  s.lastApplyAt = now
  s.pausedUntil = 0
  return { state: s, targetPct: want }
}

function formatLux(lux) {
  if (!finite(lux) || lux < 0) return "—"
  if (lux < 10) return (Math.round(lux * 10) / 10).toFixed(1) + " lux"
  return Math.round(lux) + " lux"
}
