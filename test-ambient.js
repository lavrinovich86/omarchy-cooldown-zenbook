// Run: node test-ambient.js   (loads Ambient.js without its QML-only pragma line)
const fs = require("fs"), vm = require("vm"), assert = require("assert")
const src = fs.readFileSync(__dirname + "/Ambient.js", "utf8").replace(/^\.pragma library\s*$/m, "")
const ctx = {}; vm.createContext(ctx); vm.runInContext(src, ctx)
const A = ctx

// luxFrom: (raw + offset) * scale
assert.strictEqual(A.luxFrom("50", "0.100000000", "0"), 5)
assert.strictEqual(A.luxFrom("0", "0.1", "0"), 0)
assert.strictEqual(A.luxFrom("100", "1", "10"), 110)
assert.strictEqual(A.luxFrom("bad", "0.1", "0"), -1)
assert.strictEqual(A.luxFrom("50", "0", "0"), -1)
assert.strictEqual(A.luxFrom("-5", "1", "0"), -1)

// targetBrightness monotonic logarithmic curve
const t0 = A.targetBrightness(0, 15, 100)
const t5 = A.targetBrightness(5, 15, 100)
const t50 = A.targetBrightness(50, 15, 100)
const t500 = A.targetBrightness(500, 15, 100)
const t2000 = A.targetBrightness(2000, 15, 100)
assert.strictEqual(t0, 15)
assert.ok(t0 < t5 && t5 < t50 && t50 < t500 && t500 <= t2000)
assert.strictEqual(t2000, 100)

// formatLux
assert.strictEqual(A.formatLux(-1), "—")
assert.strictEqual(A.formatLux(5), "5.0 lux")
assert.strictEqual(A.formatLux(125.4), "125 lux")

// step: disabled does nothing
let r = A.step(A.init(), { lux: 50, blPct: 10 }, { on: false, minPct: 15, maxPct: 100 }, 1000)
assert.strictEqual(r.targetPct, -1)

// step: applies when outside deadband, ignores small jitter inside deadband
const cfg = { on: true, minPct: 15, maxPct: 100 }
r = A.step(A.init(), { lux: 50, blPct: 10 }, cfg, 1000)
assert.strictEqual(r.targetPct, t50)
let r2 = A.step(r.state, { lux: 52, blPct: t50 }, cfg, 1010)
assert.strictEqual(r2.targetPct, -1)

// step: manual override pauses auto-brightness for 15 min
let r3 = A.step(r.state, { lux: 50, blPct: 90 }, cfg, 1010)
assert.strictEqual(r3.targetPct, -1)
assert.ok(r3.state.pausedUntil > 1010)
// stays paused on modest light changes
let r4 = A.step(r3.state, { lux: 60, blPct: 90 }, cfg, 1100)
assert.strictEqual(r4.targetPct, -1)
// resumes early on a dramatic light shift (e.g. walking outdoors)
let r5 = A.step(r4.state, { lux: 800, blPct: 30 }, cfg, 1200)
assert.ok(r5.targetPct > 80)

// resumes normally once pause expires
let r6 = A.step(r3.state, { lux: 50, blPct: 90 }, cfg, 2000)
assert.strictEqual(r6.targetPct, t50)

console.log("test-ambient: all passed")
