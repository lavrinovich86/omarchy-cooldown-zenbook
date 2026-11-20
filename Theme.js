.pragma library

// Pure logic for the Theme panel and engine. Nothing here runs a command.
// Names are the display names `omarchy-theme-list` prints ("Tokyo Night"),
// which is also what `omarchy-theme-set` accepts.

// A name that is safe to show, store as a pref (80 chars) and pass as one argv
// element: no control characters, no leading dash, at most 60 characters.
function validName(n) {
  return typeof n === "string" && n.length > 0 && n.length <= 60 &&
    !/[\u0000-\u001f\u007f-\u009f\u2028\u2029]/.test(n) && n.charAt(0) !== "-" && n.trim() === n
}

// "#rrggbb" or "0xrrggbb" -> {r,g,b} (0..255), else null.
function parseHex(s) {
  var m = /^(?:#|0x)([0-9a-fA-F]{6})$/.exec(String(s === undefined || s === null ? "" : s).trim())
  if (!m) return null
  var v = parseInt(m[1], 16)
  return { r: (v >> 16) & 255, g: (v >> 8) & 255, b: v & 255 }
}

function lin(c8) {
  var c = c8 / 255
  return c <= 0.04045 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4)
}

// WCAG relative luminance: 0 = black, 1 = white. Light output is what an OLED
// pays for, so this tracks panel power for a flat color.
function luminance(rgb) {
  if (!rgb) return null
  return 0.2126 * lin(rgb.r) + 0.7152 * lin(rgb.g) + 0.0722 * lin(rgb.b)
}

// Percent of full-white luminance, short: "0.0", "1.0", "14".
function pctText(lum) {
  if (lum === null || lum === undefined) return "?"
  var p = lum * 100
  return p < 10 ? (Math.round(p * 10) / 10).toFixed(1) : String(Math.round(p))
}

// Names from `omarchy-theme-list` output, one per line. Bad names are dropped.
function parseNames(raw) {
  var out = [], seen = {}
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var n = lines[i]
    if (validName(n) && !seen[n]) { seen[n] = true; out.push(n) }
  }
  return out
}

function isInstalled(name, names) {
  if (!validName(name)) return false
  for (var i = 0; i < names.length; i++) if (names[i] === name) return true
  return false
}

// Output of scripts/theme-scan: "@current\tName" then "Name\t#rrggbb\tsys|user" lines.
// -> { current, themes: [{ name, hex, lum, shipped }] }, lum null when unknown.
function parseScan(raw) {
  var res = { current: "", themes: [] }, seen = {}
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var parts = lines[i].split("\t")
    if (parts.length < 2 || parts.length > 3) continue
    if (parts[0] === "@current") { if (validName(parts[1])) res.current = parts[1]; continue }
    if (!validName(parts[0]) || seen[parts[0]]) continue
    seen[parts[0]] = true
    var rgb = parseHex(parts[1])
    res.themes.push({ name: parts[0], hex: rgb ? parts[1].trim() : "", lum: luminance(rgb), shipped: parts[2] === "sys" })
  }
  return res
}

// Darkest first. Equal luminance: themes shipped with Omarchy first, then by name.
// Themes without a known color go last.
function rank(themes) {
  var list = themes.slice()
  list.sort(function(a, b) {
    var au = a.lum === null || a.lum === undefined, bu = b.lum === null || b.lum === undefined
    if (au !== bu) return au ? 1 : -1
    if (!au && a.lum !== b.lum) return a.lum - b.lum
    if (!!a.shipped !== !!b.shipped) return a.shipped ? -1 : 1
    return a.name < b.name ? -1 : (a.name > b.name ? 1 : 0)
  })
  return list
}

// Dropdown rows: { value: name, label: "Name  ·  bg 1.0%" }.
function options(ranked, bgWord) {
  var out = []
  for (var i = 0; i < ranked.length; i++) {
    var t = ranked[i]
    out.push({ value: t.name, label: t.name + "  ·  " + bgWord + " " + (t.lum === null || t.lum === undefined ? "?" : pctText(t.lum) + "%") })
  }
  return out
}

function find(themes, name) {
  for (var i = 0; i < themes.length; i++) if (themes[i].name === name) return themes[i]
  return null
}

// The darkest theme with a known color, or "".
function darkest(ranked) {
  return ranked.length > 0 && ranked[0].lum !== null && ranked[0].lum !== undefined ? ranked[0].name : ""
}

// ---- Decisions (the engine only carries these out) -----------------------
// s: { saver, current, active, previous, applied, installed: [names] }
//   saver     pref theme.saver     the battery theme
//   current   what omarchy-theme-current says now
//   active    pref theme.active    saver mode is on
//   previous  pref theme.previous  the theme to go back to
//   applied   pref theme.applied   the theme saver mode last set
// -> { action: "none" | "apply" | "restore" | "clear", target, setPrevious, reason }

function decideApply(s) {
  if (!isInstalled(s.saver, s.installed)) return { action: "none", reason: s.saver ? "saver-missing" : "no-saver" }
  if (!isInstalled(s.current, s.installed)) return { action: "none", reason: "current-unknown" }
  if (s.current === s.saver) return { action: "none", reason: "already" }   // reselecting would cycle the wallpaper
  // Remember where to go back to only when saver mode is not already on.
  return { action: "apply", target: s.saver, setPrevious: !s.active, reason: "ok" }
}

function decideRestore(s) {
  if (!s.active) return { action: "none", reason: "inactive" }
  if (!isInstalled(s.previous, s.installed)) return { action: "clear", reason: "previous-gone" }
  if (!isInstalled(s.current, s.installed)) return { action: "clear", reason: "current-unknown" }
  // The user picked another theme by hand since saver mode set one: keep their choice.
  var mine = s.applied !== "" ? s.applied : s.saver
  if (s.current !== mine) return { action: "clear", reason: "changed-by-hand" }
  if (s.current === s.previous) return { action: "clear", reason: "already" }
  return { action: "restore", target: s.previous, reason: "ok" }
}

// Which way to follow the power source. Unknown battery state does nothing.
// f: { auto, owner, batStatus, onBattery }
function followAction(f) {
  if (!f.auto || !f.owner || !f.batStatus) return "none"
  return f.onBattery ? "saver" : "restore"
}
