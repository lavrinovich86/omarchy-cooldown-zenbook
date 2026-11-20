// Run: node test-history.js   (loads History.js without its QML-only pragma line)
const fs = require("fs"), vm = require("vm"), assert = require("assert")
const src = fs.readFileSync(__dirname + "/History.js", "utf8").replace(/^\.pragma library\s*$/m, "")
const ctx = {}; vm.createContext(ctx); vm.runInContext(src, ctx)
const H = ctx
const J = (x) => JSON.parse(JSON.stringify(x))
const eq = (a, b) => assert.deepStrictEqual(J(a), J(b))
let n = 0
function test(name, fn) { fn(); n++ }
const T0 = 1700000000
const out = (rows, extra) => JSON.stringify(Object.assign({ now: T0 + 3600, hours: 1, bucket: 0, rows }, extra || {}))

test("parse: good output, unknown values become null", () => {
  const p = H.parse(out([[T0, 60, 5.5, 8.2, 2300, 80, 1], [T0 + 30, -1, -1, -999, -1, -1, 0]]))
  assert.strictEqual(p.ok, true)
  assert.strictEqual(p.rows.length, 2)
  assert.deepStrictEqual(J(p.rows[0]), { t: T0, temp: 60, soc: 5.5, bat: 8.2, fan: 2300, pct: 80, on: true })
  assert.deepStrictEqual(J(p.rows[1]), { t: T0 + 30, temp: null, soc: null, bat: null, fan: null, pct: null, on: false })
  assert.strictEqual(p.hours, 1)
})
test("parse: charging watts (negative) stay as values", () => {
  const p = H.parse(out([[T0, 60, 5, -12.5, 0, 50, 0]]))
  assert.strictEqual(p.rows[0].bat, -12.5)
})
test("parse: garbage never throws and is not ok", () => {
  for (const bad of ["", "nope", "null", "[]", "{", "{}", '{"rows":5}', undefined, null, 42, '{"rows":"x"}'])
    assert.strictEqual(H.parse(bad).ok, false, String(bad))
  eq(H.parse("").rows, [])
})
test("parse: bad rows are skipped, good ones kept, order fixed", () => {
  const p = H.parse(out([[T0 + 60, 50, 1, 1, 1, 1, 1], "x", [1, 2], [T0, "a", 1, 1, 1, 1, 1], [T0, 50, 1, 1, 1, 1, 2],
                         [5, 50, 1, 1, 1, 1, 1], null, [T0 + 30, 50, 1, 1, 1, 1, 0], [T0, 50, NaN, 1, 1, 1, 1]]))
  assert.deepStrictEqual(J(p.rows.map((r) => r.t)), [T0 + 30, T0 + 60])
})
test("parse: out of range values become unknown", () => {
  const p = H.parse(out([[T0, 999, 9999, 99999, 1, 500, 1]]))
  const r = p.rows[0]
  assert.strictEqual(r.temp, null); assert.strictEqual(r.soc, null); assert.strictEqual(r.bat, null); assert.strictEqual(r.pct, null)
  assert.strictEqual(r.fan, 1)
})
test("parse: row count is capped", () => {
  const rows = []; for (let i = 0; i < 5000; i++) rows.push([T0 + i, 50, 1, 1, 1, 1, 1])
  assert.strictEqual(H.parse(out(rows)).rows.length, 1000)
})
test("parse: empty rows are fine", () => {
  const p = H.parse(out([]))
  assert.strictEqual(p.ok, true); assert.strictEqual(p.rows.length, 0)
})

function mk(n, f) { const a = []; for (let i = 0; i < n; i++) a.push(Object.assign({ t: T0 + i * 30, temp: 60, soc: 5, bat: 8, fan: 0, pct: 50, on: true }, f(i))); return a }

test("bucket: small input is returned as is", () => {
  const r = mk(10, () => ({}))
  assert.deepStrictEqual(J(H.bucket(r, 400)), J(r))
  eq(H.bucket(null, 5), [])
})
test("bucket: averages into at most N points and keeps the overall mean", () => {
  const r = mk(1000, (i) => ({ temp: i % 100, soc: 10, bat: 4 }))
  const b = H.bucket(r, 100)
  assert.ok(b.length <= 100 && b.length >= 90, "len " + b.length)
  const mean = (a, k) => a.reduce((s, x) => s + x[k], 0) / a.length
  assert.ok(Math.abs(mean(b, "temp") - mean(r, "temp")) < 1.5)
  assert.ok(b.every((x, i) => i === 0 || x.t > b[i - 1].t))
  assert.strictEqual(b[0].soc, 10)
})
test("bucket: unknowns are left out; all-unknown stays null", () => {
  const r = mk(40, (i) => ({ temp: i < 20 ? null : 70, bat: null }))
  const b = H.bucket(r, 2)
  assert.strictEqual(b.length, 2)
  assert.strictEqual(b[0].temp, null)
  assert.strictEqual(b[1].temp, 70)
  assert.strictEqual(b[0].bat, null)
  const mixed = mk(40, (i) => ({ temp: i % 2 ? null : 80 }))
  assert.strictEqual(H.bucket(mixed, 2)[0].temp, 80)
})
test("bucket: on-battery by majority (half counts)", () => {
  const b = H.bucket(mk(40, (i) => ({ on: i < 5 || (i >= 20 && i < 30) })), 2)     // 5 of 20, then 10 of 20
  assert.deepStrictEqual(J(b.map((x) => x.on)), [false, true])
  assert.ok(H.bucket(mk(40, () => ({ on: true })), 4).every((x) => x.on))
  assert.ok(H.bucket(mk(40, () => ({ on: false })), 4).every((x) => !x.on))
})
test("bucket: odd inputs", () => {
  assert.strictEqual(H.bucket(mk(100, () => ({})), 0).length, 2)
  assert.strictEqual(H.bucket(mk(100, () => ({})), NaN).length, 2)
  const same = mk(100, () => ({ t: T0 }))
  assert.ok(H.bucket(same, 10).length >= 1)
})

test("series: drops unknowns; draw mode keeps only on-battery positive watts", () => {
  const r = [{ temp: 50, bat: 9, on: true }, { temp: null, bat: -5, on: false }, { temp: 70, bat: null, on: true }, { temp: 60, bat: 0, on: true }, { temp: 60, bat: 7, on: false }]
  eq(H.series(r, "temp"), [50, 70, 60, 60])
  eq(H.series(r, "bat", "draw"), [9, 0])
  eq(H.series(r, "bat"), [9, -5, 0, 7])
  eq(H.series([], "temp"), [])
})
test("stats", () => {
  assert.strictEqual(H.stats([]), null)
  assert.strictEqual(H.stats(null), null)
  assert.deepStrictEqual(J(H.stats([4])), { min: 4, avg: 4, max: 4, n: 1 })
  assert.deepStrictEqual(J(H.stats([1, 2, 6])), { min: 1, avg: 3, max: 6, n: 3 })
  assert.deepStrictEqual(J(H.stats([-3, 3])), { min: -3, avg: 0, max: 3, n: 2 })
})
test("axis", () => {
  assert.deepStrictEqual(J(H.axis({ min: 43, avg: 50, max: 80, n: 3 }, 5, 10)), { floor: 40, span: 10 })
  assert.deepStrictEqual(J(H.axis({ min: -3, avg: 0, max: 3, n: 2 }, 5, 10)), { floor: 0, span: 10 })
  assert.deepStrictEqual(J(H.axis(null, 5, 10)), { floor: 0, span: 10 })
})

test("summary: on battery time, average draw, hottest", () => {
  const r = []
  for (let i = 0; i < 380; i++) r.push({ t: T0 + i * 30, temp: i === 100 ? 87 : 60, soc: 6, bat: i < 380 ? 8.4 : 0, fan: 0, pct: 80, on: i < 381 })
  const s = H.summary(r, 90)
  assert.strictEqual(s.n, 380)
  assert.strictEqual(s.onBatterySec, 379 * 30)                 // the last row adds nothing
  assert.ok(Math.abs(s.avgDrawW - 8.4) < 1e-9)
  assert.strictEqual(s.avgSocW, 6)
  assert.deepStrictEqual(J(s.hottest), { temp: 87, t: T0 + 3000 })
  assert.strictEqual(s.spanSec, 379 * 30)
})
test("summary: plugged in only", () => {
  const r = mk(20, () => ({ on: false, bat: -10 }))
  const s = H.summary(r, 90)
  assert.strictEqual(s.onBatterySec, 0)
  assert.strictEqual(s.avgDrawW, null)
  assert.strictEqual(s.hottest.temp, 60)
})
test("summary: gaps (shell off) do not count as battery time", () => {
  const r = [{ t: T0, on: true, temp: 50, soc: 5, bat: 6 }, { t: T0 + 30, on: true, temp: 50, soc: 5, bat: 6 },
             { t: T0 + 30 + 36000, on: true, temp: 50, soc: 5, bat: 6 }, { t: T0 + 36060, on: true, temp: 50, soc: 5, bat: 6 }]
  const s = H.summary(r, 90)
  assert.strictEqual(s.onBatterySec, 30 + 90 + 30)
})
test("summary: unknowns and empty input", () => {
  const e = H.summary([], 90)
  assert.strictEqual(e.n, 0); assert.strictEqual(e.hottest, null); assert.strictEqual(e.avgDrawW, null); assert.strictEqual(e.onBatterySec, 0)
  assert.strictEqual(H.summary(null).n, 0)
  const u = H.summary([{ t: T0, on: true, temp: null, soc: null, bat: null }, { t: T0 + 30, on: true, temp: null, soc: null, bat: null }], 90)
  assert.strictEqual(u.hottest, null); assert.strictEqual(u.avgDrawW, null); assert.strictEqual(u.avgSocW, null)
  assert.strictEqual(u.onBatterySec, 30)
  assert.strictEqual(H.summary(mk(3, () => ({})), NaN).onBatterySec, 60)
})
test("summary: hottest keeps the first of equal values", () => {
  const r = mk(5, () => ({ temp: 70 }))
  assert.strictEqual(H.summary(r, 90).hottest.t, T0)
})
test("gapLimit grows with bucketed rows", () => {
  assert.strictEqual(H.gapLimit(mk(10, () => ({}))), 90)
  assert.strictEqual(H.gapLimit([]), 90)
  const b = H.bucket(mk(2880, () => ({})), 400)
  assert.ok(H.gapLimit(b) > 200)
  // bucketed 24 h: battery time is still about right
  const s = H.summary(b, H.gapLimit(b))
  assert.ok(Math.abs(s.onBatterySec - 2879 * 30) < 2879 * 30 * 0.02)
})
test("duration, clock, fmt1", () => {
  assert.deepStrictEqual(J(H.duration(3 * 3600 + 10 * 60)), { h: 3, m: 10 })
  assert.deepStrictEqual(J(H.duration(0)), { h: 0, m: 0 })
  assert.deepStrictEqual(J(H.duration(3569)), { h: 0, m: 59 })
  assert.deepStrictEqual(J(H.duration(3570)), { h: 1, m: 0 })
  assert.deepStrictEqual(J(H.duration(-5)), { h: 0, m: 0 })
  const d = new Date(2026, 10, 19, 14, 5, 0)
  assert.strictEqual(H.clock(d.getTime() / 1000), "14:05")
  assert.strictEqual(H.fmt1(8.44), "8.4"); assert.strictEqual(H.fmt1(8), "8"); assert.strictEqual(H.fmt1(0.04), "0"); assert.strictEqual(H.fmt1(12.96), "13")
})
test("end to end with the real scripts' format", () => {
  const p = H.parse('{"now":1795099138,"hours":1.0,"bucket":0,"rows":[[1795099137,55,3.2,8.1,0,80,1],[1795099137,-1,-1.0,-999.0,-1,-1,0]]}')
  assert.strictEqual(p.ok, true); assert.strictEqual(p.rows.length, 2); assert.strictEqual(p.rows[1].temp, null)
})
console.log("test-history: " + n + " tests passed")
