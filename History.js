.pragma library

// Pure logic for the History panel: parsing the output of scripts/history-read,
// bucketing, min/avg/max and the summary numbers. No QML types, so node can test
// it (see test-history.js).
//
// A row from the script is [time, tempC, socW, batW, fanRpm, batPct, onBattery].
// Unknown values are -1, and -999 for batW. batW is signed: positive is drawn
// from the battery, negative is charging.
//
// A parsed row is an object { t, temp, soc, bat, fan, pct, on } where unknown
// values are null.

var MAX_ROWS = 1000
var BAT_UNKNOWN_BELOW = -900

function finite(v) {
  return typeof v === "number" && isFinite(v)
}

function rowFrom(r) {
  if (!Array.isArray(r) || r.length !== 7) return null
  for (var i = 0; i < 7; i++) if (!finite(r[i])) return null
  if (r[0] < 1e9 || (r[6] !== 0 && r[6] !== 1)) return null
  return {
    t: r[0],
    temp: r[1] >= 0 && r[1] <= 200 ? r[1] : null,
    soc: r[2] >= 0 && r[2] <= 500 ? r[2] : null,
    bat: r[3] > BAT_UNKNOWN_BELOW && r[3] <= 500 ? r[3] : null,
    fan: r[4] >= 0 ? r[4] : null,
    pct: r[5] >= 0 && r[5] <= 100 ? r[5] : null,
    on: r[6] === 1
  }
}

// Parses the script output. Never throws. Returns { ok, now, hours, rows }.
// Rows are sorted by time and limited to MAX_ROWS; bad rows are skipped.
function parse(text) {
  var bad = { ok: false, now: 0, hours: 0, rows: [] }
  var d
  try { d = JSON.parse(String(text)) } catch (e) { return bad }
  if (!d || typeof d !== "object" || !Array.isArray(d.rows)) return bad
  var rows = []
  for (var i = 0; i < d.rows.length && rows.length < MAX_ROWS; i++) {
    var r = rowFrom(d.rows[i])
    if (r) rows.push(r)
  }
  rows.sort(function (a, b) { return a.t - b.t })
  return {
    ok: true,
    now: finite(d.now) ? d.now : (rows.length ? rows[rows.length - 1].t : 0),
    hours: finite(d.hours) ? d.hours : 0,
    rows: rows
  }
}

function mean(list) {
  var s = 0
  for (var i = 0; i < list.length; i++) s += list[i]
  return s / list.length
}

function avgField(group, key) {
  var vals = []
  for (var i = 0; i < group.length; i++) if (group[i][key] !== null) vals.push(group[i][key])
  return vals.length ? mean(vals) : null
}

// Averages rows into at most maxPoints buckets of equal time width. Unknown
// values are left out of the average; a bucket is "on battery" when at least
// half of its rows are. Returns the rows unchanged when they already fit.
function bucket(rows, maxPoints) {
  var max = Math.max(2, Math.floor(maxPoints) || 2)
  if (!rows || rows.length <= max) return rows ? rows.slice() : []
  var t0 = rows[0].t
  var span = rows[rows.length - 1].t - t0
  var width = Math.max(1, span / max)
  var groups = [], idx = {}
  for (var i = 0; i < rows.length; i++) {
    var k = Math.min(max - 1, Math.floor((rows[i].t - t0) / width))
    if (idx[k] === undefined) { idx[k] = groups.length; groups.push([]) }
    groups[idx[k]].push(rows[i])
  }
  var out = []
  for (var g = 0; g < groups.length; g++) {
    var grp = groups[g], on = 0
    for (var j = 0; j < grp.length; j++) if (grp[j].on) on++
    out.push({
      t: mean(grp.map(function (r) { return r.t })),
      temp: avgField(grp, "temp"), soc: avgField(grp, "soc"), bat: avgField(grp, "bat"),
      fan: avgField(grp, "fan"), pct: avgField(grp, "pct"), on: on * 2 >= grp.length
    })
  }
  return out
}

// Values of one field, unknowns dropped. For "bat", `mode` picks what to keep:
//   "draw"   only while on battery, as positive watts (charging counts as 0 draw and is dropped)
//   default  every known value
function series(rows, key, mode) {
  var out = []
  for (var i = 0; i < rows.length; i++) {
    var v = rows[i][key]
    if (v === null) continue
    if (key === "bat" && mode === "draw") {
      if (!rows[i].on || v < 0) continue
    }
    out.push(v)
  }
  return out
}

// { min, avg, max, n } of a list of numbers, or null for an empty list.
function stats(values) {
  if (!values || values.length === 0) return null
  var lo = values[0], hi = values[0], sum = 0
  for (var i = 0; i < values.length; i++) {
    if (values[i] < lo) lo = values[i]
    if (values[i] > hi) hi = values[i]
    sum += values[i]
  }
  return { min: lo, avg: sum / values.length, max: hi, n: values.length }
}

// Chart scale: Sparkline always includes floorValue and grows to fit. The floor
// is rounded down to a multiple of `step` so a flat line does not fill the box.
function axis(st, step, minSpan) {
  if (!st) return { floor: 0, span: minSpan }
  return { floor: Math.max(0, Math.floor(st.min / step) * step), span: minSpan }
}

// Summary numbers for the one-line text.
//   onBatterySec   time spent on battery (each row counts until the next one,
//                  at most `gapSec` so a gap while the shell was off adds nothing)
//   avgDrawW       average battery draw while on battery, null when unknown
//   avgSocW        average chip watts over all rows, null when unknown
//   hottest        { temp, t } of the hottest row, null when unknown
//   spanSec        time between the first and the last row
//   n              row count
function summary(rows, gapSec) {
  var res = { onBatterySec: 0, avgDrawW: null, avgSocW: null, hottest: null, spanSec: 0, n: rows ? rows.length : 0 }
  if (!rows || rows.length === 0) return res
  var cap = finite(gapSec) && gapSec > 0 ? gapSec : 90
  var draw = [], soc = []
  for (var i = 0; i < rows.length; i++) {
    var r = rows[i]
    if (r.on) {
      var dt = i + 1 < rows.length ? rows[i + 1].t - r.t : 0
      res.onBatterySec += Math.max(0, Math.min(dt, cap))
      if (r.bat !== null && r.bat >= 0) draw.push(r.bat)
    }
    if (r.soc !== null) soc.push(r.soc)
    if (r.temp !== null && (res.hottest === null || r.temp > res.hottest.temp)) res.hottest = { temp: r.temp, t: r.t }
  }
  if (draw.length) res.avgDrawW = mean(draw)
  if (soc.length) res.avgSocW = mean(soc)
  res.spanSec = rows[rows.length - 1].t - rows[0].t
  return res
}

// Largest gap that still counts as "the shell was running" for the summary.
// Rows come every 30 s, or less often once they are bucketed.
function gapLimit(rows) {
  if (!rows || rows.length < 2) return 90
  var span = rows[rows.length - 1].t - rows[0].t
  return Math.max(90, 3 * span / (rows.length - 1))
}

// Splits seconds into whole hours and minutes (minutes rounded, 59.5 -> next hour).
function duration(sec) {
  var m = Math.round(Math.max(0, sec) / 60)
  return { h: Math.floor(m / 60), m: m % 60 }
}

function pad2(n) { return (n < 10 ? "0" : "") + n }

// Local clock time "HH:MM" of a unix time in seconds.
function clock(t) {
  var d = new Date(t * 1000)
  return pad2(d.getHours()) + ":" + pad2(d.getMinutes())
}

// Rounds a number to one decimal for display, dropping a trailing ".0".
function fmt1(v) {
  var s = (Math.round(v * 10) / 10).toFixed(1)
  return s.slice(-2) === ".0" ? s.slice(0, -2) : s
}
