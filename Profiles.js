.pragma library

// Profile definitions, validation and comparison. No QML types here, so the
// logic can be tested with plain node (see test-profiles.js).
//
// A profile bundles the settings that make a laptop cooler or longer-lived:
//   fan        "auto" | "max"
//   boost      true | false            CPU turbo boost
//   cap        0 | kHz                 CPU max-frequency cap, 0 = none
//   platform   "Quiet" | "Balanced" | "Performance"   asusd throttle policy
//   refresh    0 | Hz                  0 = leave the display alone
//   kbd        "" | "off" | "low" | "med" | "high"    "" = leave alone
//   brightness -1 | 5..100             panel percent, -1 = leave alone
//   squeeze      true | false            runtime power tweaks (Wi-Fi, PCIe, PCI, audio, ...)
//   tdp          0 | 8..28               CPU power limit in watts through RyzenAdj, 0 = firmware
//   theme        true | false            switch to the battery (dark OLED) theme
//   sleep        "" | "battery" | "balanced"   idle and sleep preset, "" = leave alone
//   epp          "" | "power" | "balance_power" | "balance_performance" | "performance"
//   noAnimations true | false            turn off Hyprland animations & blur
// The battery charge limit is deliberately not part of a profile: it is a
// battery-health choice, not a mode.

var FANS = ["auto", "max"]
var PLATFORMS = ["Quiet", "Balanced", "Performance"]
var KBDS = ["", "off", "low", "med", "high"]
var SLEEPS = ["", "battery", "balanced"]
var EPPS = ["", "power", "balance_power", "balance_performance", "performance"]
var MAX_CUSTOM = 12
var MAX_NAME = 24

var BUILTIN = [
  { id: "extreme",     fan: "auto", boost: false, cap: 0, platform: "Quiet",       refresh: 60,  kbd: "off", brightness: 30,  squeeze: true,  tdp: 10, theme: true,  sleep: "battery", epp: "power",               noAnimations: true  },
  { id: "saver",       fan: "auto", boost: false, cap: 0, platform: "Quiet",       refresh: 60,  kbd: "off", brightness: 40,  squeeze: false, tdp: 0,  theme: false, sleep: "",        epp: "power",               noAnimations: false },
  { id: "balanced",    fan: "auto", boost: true,  cap: 0, platform: "Balanced",    refresh: 120, kbd: "",    brightness: -1,  squeeze: false, tdp: 0,  theme: false, sleep: "",        epp: "balance_performance", noAnimations: false },
  { id: "performance", fan: "auto", boost: true,  cap: 0, platform: "Performance", refresh: 120, kbd: "",    brightness: -1,  squeeze: false, tdp: 0,  theme: false, sleep: "",        epp: "performance",         noAnimations: false },
  { id: "cooldown",    fan: "max",  boost: false, cap: 0, platform: "Quiet",       refresh: 60,  kbd: "",    brightness: -1,  squeeze: false, tdp: 0,  theme: false, sleep: "",        epp: "power",               noAnimations: false }
]

function clampInt(v, lo, hi, fallback) {
  var n = parseInt(v, 10)
  if (isNaN(n)) return fallback
  return Math.max(lo, Math.min(hi, n))
}

function pick(list, v, fallback) {
  return list.indexOf(v) >= 0 ? v : fallback
}

// Strips control and markup characters and trims. Returns "" for an unusable name.
function cleanName(raw) {
  var s = String(raw === undefined || raw === null ? "" : raw)
  // Control, markup and format characters become spaces: names reach kit
  // components and string templates.
  s = s.replace(/[\u0000-\u001f\u007f<>&"%]/g, " ").replace(/\s+/g, " ").trim()
  return s.substring(0, MAX_NAME).trim()
}

// Returns a clean settings object. Unknown keys are dropped, bad values fall
// back to the neutral "leave alone" value.
function sanitize(p) {
  p = p || {}
  var cap = clampInt(p.cap, 0, 9999999, 0)
  if (cap !== 0 && cap < 1200000) cap = 1200000
  var refresh = clampInt(p.refresh, 0, 360, 0)
  var tdp = clampInt(p.tdp, 0, 28, 0)
  if (tdp !== 0 && tdp < 8) tdp = 8
  var bright = clampInt(p.brightness, -1, 100, -1)
  if (bright >= 0 && bright < 5) bright = 5
  return {
    fan: pick(FANS, p.fan, "auto"),
    boost: p.boost !== false,
    cap: cap,
    platform: pick(PLATFORMS, p.platform, "Balanced"),
    refresh: refresh,
    kbd: pick(KBDS, p.kbd, ""),
    brightness: bright,
    squeeze: p.squeeze === true,
    tdp: tdp,
    theme: p.theme === true,
    sleep: pick(SLEEPS, p.sleep, ""),
    epp: pick(EPPS, p.epp, ""),
    noAnimations: p.noAnimations === true
  }
}

function builtin(id) {
  for (var i = 0; i < BUILTIN.length; i++) if (BUILTIN[i].id === id) return BUILTIN[i]
  return null
}

// Parses the profiles.json text into [{ id: "c:<name>", name, ...settings }].
function parseCustom(text) {
  var out = []
  var data
  try { data = JSON.parse(String(text || "")) } catch (e) { return out }
  var list = data && Array.isArray(data.profiles) ? data.profiles : []
  var seen = {}
  for (var i = 0; i < list.length && out.length < MAX_CUSTOM; i++) {
    var name = cleanName(list[i] && list[i].name)
    if (name === "" || seen[name]) continue
    seen[name] = true
    var p = sanitize(list[i])
    p.id = "c:" + name
    p.name = name
    out.push(p)
  }
  return out
}

// What gets written to profiles.json.
function serializeCustom(list) {
  var items = []
  for (var i = 0; i < list.length; i++) {
    var p = sanitize(list[i])
    p.name = cleanName(list[i].name)
    if (p.name !== "") items.push(p)
  }
  return JSON.stringify({ profiles: items })
}

// Adds or replaces a custom profile by name. Returns the new list, or the old
// one unchanged when the name is unusable or the list is full.
function upsert(list, name, settings) {
  var n = cleanName(name)
  if (n === "") return list
  var p = sanitize(settings)
  p.name = n
  p.id = "c:" + n
  var out = []
  var replaced = false
  for (var i = 0; i < list.length; i++) {
    if (list[i].id === p.id) { out.push(p); replaced = true } else out.push(list[i])
  }
  if (!replaced) {
    if (out.length >= MAX_CUSTOM) return list
    out.push(p)
  }
  return out
}

function remove(list, id) {
  return list.filter(function(p) { return p.id !== id })
}

// Free-form preferences for feature panels. Keys are short lowercase names,
// values are booleans, numbers or short strings, so a panel can remember a
// setting without the state format changing for every feature.
function sanitizePrefs(obj) {
  var out = {}
  if (!obj || typeof obj !== "object") return out
  var n = 0
  for (var k in obj) {
    if (n >= 60) break
    if (!/^[a-z0-9_.]{1,40}$/.test(k)) continue
    var v = obj[k]
    if (typeof v === "boolean") out[k] = v
    else if (typeof v === "number" && isFinite(v)) out[k] = v
    else if (typeof v === "string") out[k] = v.replace(/[\u0000-\u001f\u007f]/g, " ").substring(0, 80)
    else continue
    n++
  }
  return out
}

// Plugin state: which profile is active, auto-cool flags, boot the profile was
// last applied in, and the feature panels' preferences.
function parseState(text) {
  var s = { active: "", autoCool: false, autoEngaged: false, autoSwitch: false, boot: "", prefs: {} }
  var d
  try { d = JSON.parse(String(text || "")) } catch (e) { return s }
  if (!d || typeof d !== "object") return s
  if (typeof d.active === "string") s.active = d.active.substring(0, 40)
  s.autoCool = d.autoCool === true
  s.autoEngaged = d.autoEngaged === true
  s.autoSwitch = d.autoSwitch === true
  if (typeof d.boot === "string" && /^[0-9a-f-]{8,40}$/.test(d.boot)) s.boot = d.boot
  s.prefs = sanitizePrefs(d.prefs)
  return s
}

function serializeState(s) {
  return JSON.stringify({
    active: String(s.active || ""),
    autoCool: s.autoCool === true,
    autoEngaged: s.autoEngaged === true,
    autoSwitch: s.autoSwitch === true,
    boot: String(s.boot || ""),
    prefs: sanitizePrefs(s.prefs)
  })
}

// True when the live settings no longer match the profile. Fields a profile
// leaves alone are ignored.
//   live: { fan, boost, capKhz, platform, onBattery, refresh, kbd, brightness }
function differs(p, live) {
  if (!p || !live) return false
  if (live.fan !== undefined && p.fan !== live.fan) return true
  if (live.boost !== undefined && p.boost !== live.boost) return true
  if (live.capKhz !== undefined && live.boost) {
    if ((p.cap > 0) !== (live.capKhz > 0)) return true
    if (p.cap > 0 && Math.abs(p.cap - live.capKhz) > 50000) return true
  }
  var wantPlatform = live.onBattery === true ? batteryPlatform(p.platform) : p.platform
  if (live.platform && String(live.platform).toLowerCase() !== wantPlatform.toLowerCase()) return true
  if (p.refresh > 0 && live.refresh > 0 && p.refresh !== live.refresh) return true
  if (p.kbd !== "" && live.kbd && p.kbd !== live.kbd) return true
  if (p.brightness >= 0 && live.brightness >= 0 && Math.abs(p.brightness - live.brightness) > 3) return true
  if (p.epp && live.epp && p.epp !== live.epp) return true
  return false
}

// The helper arguments for the root part of a profile.
function helperArgs(p) {
  var args = ["apply", p.fan, p.boost ? "on" : "off", p.cap > 0 ? String(p.cap) : "reset"]
  if (p.epp) args.push(p.epp)
  return args
}

// asusd keeps a separate profile for AC and for battery. Performance on
// battery would drain it fast and run hot, so the battery side steps down.
function batteryPlatform(platform) {
  return platform === "Performance" ? "Balanced" : platform
}

// Battery maths. All inputs in watts and watt-hours.
function hoursLeft(energyNowWh, avgWatts) {
  if (!(avgWatts > 0.5) || !(energyNowWh > 0)) return -1
  return energyNowWh / avgWatts
}

function hoursToLimit(energyNowWh, energyFullWh, limitPct, chargeWatts) {
  if (!(chargeWatts > 0.5)) return -1
  var target = energyFullWh * limitPct / 100
  if (target <= energyNowWh) return 0
  return (target - energyNowWh) / chargeWatts
}

function fmtDuration(hours) {
  if (hours < 0) return ""
  var mins = Math.round(hours * 60)
  var h = Math.floor(mins / 60)
  var m = mins % 60
  if (h === 0) return m + " min"
  return h + " h " + (m < 10 ? "0" : "") + m + " min"
}
