// Run: node test-theme.js   (loads Theme.js without its QML-only pragma line)
// Also runs scripts/theme-scan and a fake omarchy-theme-set flow against fakes in a temp dir.
const fs = require("fs"), vm = require("vm"), assert = require("assert"), os = require("os"), path = require("path")
const cp = require("child_process")
const src = fs.readFileSync(__dirname + "/Theme.js", "utf8").replace(/^\.pragma library\s*$/m, "")
const ctx = {}; vm.createContext(ctx); vm.runInContext(src, ctx)
const T = ctx
const plain = v => JSON.parse(JSON.stringify(v))
const near = (a, b, e = 1e-4) => assert.ok(Math.abs(a - b) < e, a + " vs " + b)

// colors and luminance
assert.deepStrictEqual(plain(T.parseHex("#1a1b26")), { r: 26, g: 27, b: 38 })
assert.deepStrictEqual(plain(T.parseHex("0x001C2B")), { r: 0, g: 28, b: 43 })
for (const bad of ["", "red", "#fff", "#12345", "#1234567", "1a1b26", "#gggggg", null, undefined]) assert.strictEqual(T.parseHex(bad), null)
near(T.luminance(T.parseHex("#000000")), 0)
near(T.luminance(T.parseHex("#ffffff")), 1)
near(T.luminance(T.parseHex("#ff0000")), 0.2126)
near(T.luminance(T.parseHex("#00ff00")), 0.7152)
near(T.luminance(T.parseHex("#808080")), 0.2159, 1e-3)
assert.strictEqual(T.luminance(null), null)
assert.strictEqual(T.pctText(0), "0.0"); assert.strictEqual(T.pctText(0.0102), "1.0")
assert.strictEqual(T.pctText(0.5), "50"); assert.strictEqual(T.pctText(null), "?")

// names
for (const ok of ["Tokyo Night", "2 Haxorz", "A"]) assert.ok(T.validName(ok))
for (const bad of ["", "-rf", "a\nb", "a\tb", "x".repeat(61), " pad", "pad ", "a\u0000b", null, 5]) assert.ok(!T.validName(bad), JSON.stringify(bad))
assert.deepStrictEqual(plain(T.parseNames("Nord\n\n-bad\nNord\nGruvbox\na\u0007b\n")), ["Nord", "Gruvbox"])
const names = ["Nord", "Tokyo Night", "Vantablack"]
assert.ok(T.isInstalled("Tokyo Night", names)); assert.ok(!T.isInstalled("tokyo night", names)); assert.ok(!T.isInstalled("Tokyo", names))
assert.ok(!T.isInstalled("Nord\n", names)); assert.ok(!T.isInstalled("", names))

// scan parsing and ranking
const scan = T.parseScan("@current\tNord\nTokyo Night\t#1a1b26\nWhite\t#ffffff\nVantablack\t#000000\nAether\t\nOdd\tnotacolor\nSolarized\t0x001c2b\nWhite\t#000000\nbad\tline\textra\tmore\n-evil\t#000000\nGrey\t#808080\n")
assert.strictEqual(scan.current, "Nord")
const ranked = plain(T.rank(scan.themes)).map(t => t.name)
assert.deepStrictEqual(ranked, ["Vantablack", "Solarized", "Tokyo Night", "Grey", "White", "Aether", "Odd"])
assert.strictEqual(T.darkest(T.rank(scan.themes)), "Vantablack")
assert.strictEqual(T.darkest(T.rank([{ name: "A", lum: null }])), "")
assert.strictEqual(T.darkest([]), "")
assert.strictEqual(plain(T.parseScan("")).themes.length, 0)
const opts = plain(T.options(T.rank(scan.themes), "bg"))
assert.deepStrictEqual(opts[0], { value: "Vantablack", label: "Vantablack  \u00b7  bg 0.0%" })
assert.strictEqual(opts[opts.length - 1].label, "Odd  \u00b7  bg ?")
assert.strictEqual(T.rank([]).length, 0)
assert.strictEqual(T.find(scan.themes, "Grey").hex, "#808080")

// ties: equal luminance prefers Omarchy-shipped themes, then name
const tie = plain(T.rank(T.parseScan("Anonymous\t#000000\tuser\nVantablack\t#000000\tsys\nAyaka\t#000000\tuser\nMatte\t#121212\tsys\n").themes)).map(t => t.name)
assert.deepStrictEqual(tie, ["Vantablack", "Anonymous", "Ayaka", "Matte"])
assert.strictEqual(plain(T.parseScan("A\t#000000\tsys").themes)[0].shipped, true)
assert.strictEqual(plain(T.parseScan("A\t#000000").themes)[0].shipped, false)

// decisions
const inst = ["Nord", "Gruvbox", "Vantablack"]
const S = o => Object.assign({ saver: "Vantablack", current: "Nord", active: false, previous: "", applied: "", installed: inst }, o)
let d = plain(T.decideApply(S({})))
assert.deepStrictEqual(d, { action: "apply", target: "Vantablack", setPrevious: true, reason: "ok" })
d = plain(T.decideApply(S({ active: true, current: "Gruvbox", previous: "Nord", applied: "Vantablack" })))
assert.strictEqual(d.action, "apply"); assert.strictEqual(d.setPrevious, false)       // keeps the first previous
assert.strictEqual(T.decideApply(S({ current: "Vantablack" })).action, "none")        // already the saver
assert.strictEqual(T.decideApply(S({ saver: "" })).reason, "no-saver")
assert.strictEqual(T.decideApply(S({ saver: "Deleted" })).reason, "saver-missing")
assert.strictEqual(T.decideApply(S({ current: "Unknown" })).reason, "current-unknown")
assert.strictEqual(T.decideApply(S({ saver: "-x" })).action, "none")

assert.strictEqual(T.decideRestore(S({ active: false, previous: "Nord", current: "Vantablack" })).action, "none")
d = plain(T.decideRestore(S({ active: true, previous: "Nord", current: "Vantablack", applied: "Vantablack" })))
assert.deepStrictEqual(d, { action: "restore", target: "Nord", reason: "ok" })
assert.strictEqual(T.decideRestore(S({ active: true, previous: "Gone", current: "Vantablack", applied: "Vantablack" })).action, "clear")
assert.strictEqual(T.decideRestore(S({ active: true, previous: "Nord", current: "Gruvbox", applied: "Vantablack" })).reason, "changed-by-hand")
assert.strictEqual(T.decideRestore(S({ active: true, previous: "Nord", current: "Vantablack", applied: "" })).action, "restore")   // falls back to saver
assert.strictEqual(T.decideRestore(S({ active: true, previous: "Nord", current: "Nord", applied: "Nord" })).reason, "already")

// following the power source
const F = o => Object.assign({ auto: true, owner: true, batStatus: "Discharging", onBattery: true }, o)
assert.strictEqual(T.followAction(F({})), "saver")
assert.strictEqual(T.followAction(F({ onBattery: false, batStatus: "Charging" })), "restore")
assert.strictEqual(T.followAction(F({ auto: false })), "none")
assert.strictEqual(T.followAction(F({ owner: false })), "none")
assert.strictEqual(T.followAction(F({ batStatus: "" })), "none")

// scripts/theme-scan against a fake theme tree and fake omarchy commands (HOME and PATH are the temp dir)
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "theme-test-"))
const fake = path.join(tmp, "fakebin"), sys = path.join(tmp, "sys", "themes"), usr = path.join(tmp, ".config", "omarchy", "themes")
fs.mkdirSync(fake); fs.mkdirSync(sys, { recursive: true }); fs.mkdirSync(usr, { recursive: true })
const mk = (dir, name, files) => { fs.mkdirSync(path.join(dir, name), { recursive: true }); for (const f in files) fs.writeFileSync(path.join(dir, name, f), files[f]) }
mk(sys, "tokyo-night", { "colors.toml": 'mode = "dark"\nbackground = "#1a1b26"\ndark_background = "#13141c"\n' })
mk(sys, "vantablack", { "colors.toml": "# c\nbackground = '#000000'   # black\n" })
mk(sys, "white", { "colors.toml": 'dark_background = "#111111"\nbackground="#ffffff"\n' })
mk(usr, "tokyo-night", { "colors.toml": 'background = "#222222"\n' })                       // user overlay wins
mk(usr, "white", { "colors.toml": 'accent = "#00ff00"\n' })                               // partial user overlay falls back to sys
mk(usr, "old-alacritty", { "alacritty.toml": '[colors.normal]\nbackground = "#999999"\n[colors.primary]\nforeground = "#ffffff"\nbackground = "0x101010"\n' })
mk(usr, "empty-one", {})
mk(usr, "weird;rm", { "colors.toml": 'background = "$(touch pwned)"\n' })
const w = (n, body) => fs.writeFileSync(path.join(fake, n), "#!/bin/bash\n" + body, { mode: 0o755 })
w("omarchy-theme-current", "echo Tokyo Night")
w("omarchy-theme-list", `printf '%s\\n' "Empty One" "Old Alacritty" "Tokyo Night" "Vantablack" "White" "Weird;rm"`)
const env = { PATH: fake + ":/usr/bin:/bin", HOME: tmp, OMARCHY_PATH: path.join(tmp, "sys") }
for (const n of ["omarchy-theme-current", "omarchy-theme-list"]) {
  const p = cp.execFileSync("/bin/bash", ["-c", "command -v " + n], { env }).toString().trim()
  assert.ok(p.startsWith(fake + "/"), n + " must resolve to the fake dir")
}
const out = cp.execFileSync(__dirname + "/scripts/theme-scan", { env }).toString()
const r = plain(T.parseScan(out))
assert.strictEqual(r.current, "Tokyo Night")
const byName = {}, bySrc = {}; r.themes.forEach(t => { byName[t.name] = t.hex; bySrc[t.name] = t.shipped })
assert.deepStrictEqual(byName, { "Empty One": "", "Old Alacritty": "0x101010", "Tokyo Night": "#222222", "Vantablack": "#000000", "White": "#ffffff", "Weird;rm": "" })
assert.ok(!fs.existsSync(path.join(tmp, "pwned")))
assert.deepStrictEqual(bySrc, { "Empty One": false, "Old Alacritty": false, "Tokyo Night": true, "Vantablack": true, "White": true, "Weird;rm": false })
assert.deepStrictEqual(plain(T.rank(r.themes)).map(t => t.name), ["Vantablack", "Old Alacritty", "Tokyo Night", "White", "Empty One", "Weird;rm"])

// Fake omarchy-theme-set: the engine's argv is [cmd, name]; the name must arrive as ONE argument.
w("omarchy-theme-set", `printf '%s\\n' "$#:$1" >> ${tmp}/set.log`)
const setPath = path.join(fake, "omarchy-theme-set")
cp.execFileSync(setPath, ["Tokyo Night"], { env })
cp.execFileSync(setPath, ["Weird;rm"], { env })
assert.deepStrictEqual(fs.readFileSync(path.join(tmp, "set.log"), "utf8").trim().split("\n"), ["1:Tokyo Night", "1:Weird;rm"])

fs.rmSync(tmp, { recursive: true })
console.log("test-theme: all passed")
