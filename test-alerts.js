// Run: node test-alerts.js   (loads Alerts.js without its QML-only pragma line)
const fs = require("fs"), vm = require("vm"), assert = require("assert")
const src = fs.readFileSync(__dirname + "/Alerts.js", "utf8").replace(/^\.pragma library\s*$/m, "")
const ctx = {}; vm.createContext(ctx); vm.runInContext(src, ctx)
const A = ctx
const J = (x) => JSON.parse(JSON.stringify(x))   // plain objects from the vm context
let n = 0
function test(name, fn) { fn(); n++ }

const HC = { on: true, temp: 90, minutes: 3 }
const DC = { on: true, watts: 15, minutes: 3 }

// Runs a list of [now, sample] pairs and collects the actions with their time.
function runHeat(seq, cfg, st) {
  let state = st || A.heatInit(), fired = []
  for (const [t, temp] of seq) {
    const r = A.heatStep(state, { temp }, typeof cfg === "function" ? cfg(t) : cfg, t)
    state = r.state
    if (r.action) fired.push([t, J(r.action)])
  }
  return { state, fired }
}
function runDrain(seq, cfg, st) {
  let state = st || A.drainInit(), fired = []
  for (const [t, watts, status] of seq) {
    const r = A.drainStep(state, { status: status === undefined ? "Discharging" : status, watts }, typeof cfg === "function" ? cfg(t) : cfg, t)
    state = r.state
    if (r.action) fired.push([t, J(r.action)])
  }
  return { state, fired }
}
// samples every 10 s from t0 to t1 inclusive
const every = (t0, t1, v, extra) => { const o = []; for (let t = t0; t <= t1; t += 10) o.push(extra === undefined ? [t, typeof v === "function" ? v(t) : v] : [t, typeof v === "function" ? v(t) : v, extra]); return o }

// ---------------------------------------------------------------- config
test("config defaults and clamping", () => {
  const none = (k, f) => f
  assert.deepStrictEqual(J(A.heatConfig(none)), { on: true, temp: 90, minutes: 3 })
  assert.deepStrictEqual(J(A.drainConfig(none)), { on: true, watts: 15, minutes: 3 })
  const bad = { "alerts.heat.on": "nope", "alerts.heat.temp": "hot", "alerts.heat.minutes": 9999,
                "alerts.drain.on": false, "alerts.drain.watts": -5, "alerts.drain.minutes": 0 }
  const get = (k, f) => (k in bad ? bad[k] : f)
  assert.deepStrictEqual(J(A.heatConfig(get)), { on: true, temp: 90, minutes: 3 })
  assert.deepStrictEqual(J(A.drainConfig(get)), { on: false, watts: 15, minutes: 3 })
  const ok = { "alerts.heat.on": false, "alerts.heat.temp": 85, "alerts.heat.minutes": 5, "alerts.drain.watts": "20" }
  const get2 = (k, f) => (k in ok ? ok[k] : f)
  assert.deepStrictEqual(J(A.heatConfig(get2)), { on: false, temp: 85, minutes: 5 })
  assert.strictEqual(A.drainConfig(get2).watts, 20)
})

// ---------------------------------------------------------------- heat
test("heat: sustained heat fires once, after the full duration", () => {
  const r = runHeat(every(0, 600, 91), HC)
  assert.strictEqual(r.fired.length, 1)
  assert.strictEqual(r.fired[0][0], 180)
  assert.deepStrictEqual(r.fired[0][1], { type: "heat", temp: 91, minutes: 3 })
})
test("heat: not before the duration", () => {
  assert.strictEqual(runHeat(every(0, 170, 95), HC).fired.length, 0)
  assert.strictEqual(runHeat(every(0, 180, 95), HC).fired.length, 1)
})
test("heat: exactly at the threshold counts, one degree below does not", () => {
  assert.strictEqual(runHeat(every(0, 200, 90), HC).fired.length, 1)
  assert.strictEqual(runHeat(every(0, 600, 89), HC).fired.length, 0)
})
test("heat: a short spike never fires", () => {
  const seq = every(0, 600, (t) => (t >= 100 && t < 160 ? 99 : 70))
  assert.strictEqual(runHeat(seq, HC).fired.length, 0)
})
test("heat: one dip below the threshold restarts the timer", () => {
  const seq = every(0, 400, (t) => (t === 120 ? 89 : 92))
  const r = runHeat(seq, HC)
  assert.strictEqual(r.fired.length, 1)
  assert.strictEqual(r.fired[0][0], 310)          // restarted at 130, +180
})
test("heat: reports the temperature at the time of firing", () => {
  const r = runHeat(every(0, 200, (t) => 90 + Math.floor(t / 100)), HC)
  assert.strictEqual(r.fired[0][1].temp, 91)
})
test("heat: no repeat while it stays hot (latched), even for hours", () => {
  assert.strictEqual(runHeat(every(0, 7200, 95), HC).fired.length, 1)
})
test("heat: hysteresis. Hovering just under the threshold does not re-arm", () => {
  // fire, then 85 (below 90 but not below 82) for a long time, then hot again
  const seq = [...every(0, 200, 95), ...every(210, 2000, 85), ...every(2010, 2400, 95)]
  assert.strictEqual(runHeat(seq, HC).fired.length, 1)
})
test("heat: re-arms after 2 minutes below threshold minus 8", () => {
  // fire at 180; below 82 from 200; re-armed at 320; hot again 700..; rate limit long over
  const seq = [...every(0, 190, 95), ...every(200, 690, 70), ...every(700, 1000, 95)]
  const r = runHeat(seq, HC)
  assert.strictEqual(r.fired.length, 2)
  assert.strictEqual(r.fired[1][0], 880)
})
test("heat: below by 8 exactly is not enough (needs strictly below)", () => {
  const seq = [...every(0, 190, 95), ...every(200, 600, 82), ...every(610, 1500, 95)]
  assert.strictEqual(runHeat(seq, HC).fired.length, 1)
  const seq2 = [...every(0, 190, 95), ...every(200, 600, 81), ...every(610, 1500, 95)]
  assert.strictEqual(runHeat(seq2, HC).fired.length, 2)
})
test("heat: a warm bounce during the 2 minute cool-down restarts that timer", () => {
  let r = runHeat([...every(0, 190, 95), ...every(200, 300, 70), [310, 85], ...every(320, 430, 70)], HC)
  assert.strictEqual(r.state.latched, true)        // cool again only since 320: 110 s
  r = runHeat([[440, 70]], HC, r.state)
  assert.strictEqual(r.state.latched, false)
  // hot right after the bounce keeps it latched for good
  const seq = [...every(0, 190, 95), ...every(200, 300, 70), ...every(310, 1500, 95)]
  assert.strictEqual(runHeat(seq, HC).fired.length, 1)
})
test("heat: 10 minute rate limit after re-arm; held back, then fires when still hot", () => {
  // fire at 180. Cool 200..320 (below 82 for 120 s -> re-armed at 320). Hot again from 330.
  // Duration met at 510, but the last notification was at 180: allowed from 780.
  const seq = [...every(0, 190, 95), ...every(200, 320, 70), ...every(330, 900, 95)]
  const r = runHeat(seq, HC)
  assert.strictEqual(r.fired.length, 2)
  assert.strictEqual(r.fired[1][0], 780)
})
test("heat: rate limit holds back, and a spike that ended means no late alert", () => {
  const seq = [...every(0, 190, 95), ...every(200, 320, 70), ...every(330, 600, 95), ...every(610, 900, 70)]
  assert.strictEqual(runHeat(seq, HC).fired.length, 1)
})
test("heat: disabled never fires; enabling while hot fires after the duration", () => {
  assert.strictEqual(runHeat(every(0, 600, 99), { ...HC, on: false }).fired.length, 0)
  const r = runHeat(every(0, 600, 99), (t) => ({ ...HC, on: t >= 100 }))
  assert.strictEqual(r.fired.length, 1)
  assert.strictEqual(r.fired[0][0], 280)
})
test("heat: disabling clears progress and latch", () => {
  let r = runHeat(every(0, 100, 99), HC)
  r = runHeat([[110, 99]], { ...HC, on: false }, r.state)
  assert.strictEqual(r.state.hotSince, null)
  assert.strictEqual(r.state.latched, false)
})
test("heat: unknown temperature (-1) never fires and restarts the timer", () => {
  assert.strictEqual(runHeat(every(0, 600, -1), HC).fired.length, 0)
  const r = runHeat(every(0, 300, (t) => (t === 100 ? -1 : 95)), HC)
  assert.strictEqual(r.fired[0][0], 290)         // restarted at 110
  // garbage values
  const g = A.heatStep(A.heatInit(), { temp: NaN }, HC, 0)
  assert.strictEqual(g.action, null)
  assert.strictEqual(A.heatStep(A.heatInit(), null, HC, 0).action, null)
  assert.strictEqual(A.heatStep(A.heatInit(), { temp: "95" }, HC, 0).state.hotSince, null)
})
test("heat: unknown while latched keeps the latch and blocks re-arm progress", () => {
  const seq = [...every(0, 190, 95), ...every(200, 250, 70), [260, -1], ...every(270, 380, 70)]
  const r = runHeat(seq, HC)
  assert.strictEqual(r.state.latched, true)       // cool timer restarted at 270, not yet 120 s
  assert.strictEqual(runHeat([[390, 70]], HC, r.state).state.latched, false)
})
test("heat: threshold raised live. No alert while below the new threshold", () => {
  const r = runHeat(every(0, 600, 91), (t) => ({ ...HC, temp: t >= 100 ? 95 : 90 }))
  assert.strictEqual(r.fired.length, 0)
})
test("heat: threshold lowered live counts from the first sample that meets it", () => {
  const r = runHeat(every(0, 600, 86), (t) => ({ ...HC, temp: t >= 100 ? 85 : 90 }))
  assert.strictEqual(r.fired.length, 1)
  assert.strictEqual(r.fired[0][0], 280)
})
test("heat: duration changed live uses the new duration", () => {
  const r = runHeat(every(0, 300, 95), (t) => ({ ...HC, minutes: t >= 100 ? 1 : 5 }))
  assert.strictEqual(r.fired[0][0], 100)          // hot since 0, now only 60 s needed
  const r2 = runHeat(every(0, 300, 95), (t) => ({ ...HC, minutes: t >= 100 ? 10 : 1 }))
  assert.strictEqual(r2.fired.length, 1)           // 60 s passed before the change? at t=60 it fires
  assert.strictEqual(r2.fired[0][0], 60)
})
test("heat: threshold raised while latched moves the re-arm line", () => {
  // fired at 95 / thr 90. Now thr 100: temp 91 is below 100-8=92 so cool-down counts
  const base = runHeat(every(0, 190, 95), HC)
  const r = runHeat(every(200, 330, 91), { ...HC, temp: 100 }, base.state)
  assert.strictEqual(r.state.latched, false)
})
test("heat: sample gap (suspend) restarts the timer", () => {
  const seq = [...every(0, 100, 95), ...every(5000, 5100, 95)]     // 100 s hot, gap, 100 s hot
  assert.strictEqual(runHeat(seq, HC).fired.length, 0)
  const seq2 = [...every(0, 100, 95), ...every(5000, 5200, 95)]
  const r = runHeat(seq2, HC)
  assert.strictEqual(r.fired.length, 1)
  assert.strictEqual(r.fired[0][0], 5180)
})
test("heat: clock going backwards restarts timers and does not lock the rate limit", () => {
  let r = runHeat(every(100000, 100200, 95), HC)       // fires at 100180
  assert.strictEqual(r.fired.length, 1)
  // clock jumps back one hour, cool for a while (re-arm), then hot
  r = runHeat([...every(96000, 96200, 70), ...every(96210, 96800, 95)], HC, r.state)
  assert.strictEqual(r.fired.length, 1)
  // rate limit restarts from the new clock (96000): hot since 96210, allowed from 96600
  assert.strictEqual(r.fired[0][0], 96600)
})
test("heat: state objects are not mutated", () => {
  const st = A.heatInit(), frozen = JSON.stringify(st)
  A.heatStep(st, { temp: 99 }, HC, 5)
  assert.strictEqual(JSON.stringify(st), frozen)
  const r = A.heatStep(Object.freeze(Object.assign({}, st)), { temp: 99 }, HC, 5)
  assert.strictEqual(r.state.hotSince, 5)
})
test("heat: junk state does not crash", () => {
  for (const bad of [null, undefined, {}, { hotSince: "x", latched: 1 }, 5])
    assert.doesNotThrow(() => A.heatStep(bad, { temp: 95 }, HC, 1))
})

// ---------------------------------------------------------------- drain
test("drain: sustained high draw fires once after the duration with the average", () => {
  const r = runDrain(every(0, 900, 20), DC)
  assert.strictEqual(r.fired.length, 1)
  assert.strictEqual(r.fired[0][0], 170)          // 18 samples of 10 s = 180 s of data
  assert.deepStrictEqual(r.fired[0][1], { type: "drain", watts: 20, minutes: 3 })
})
test("drain: not before the duration; not with too little data", () => {
  assert.strictEqual(runDrain(every(0, 160, 30), DC).fired.length, 0)
  assert.strictEqual(runDrain([[0, 30], [180, 30]], DC).fired.length, 0)    // gap too long and too few
})
test("drain: average below threshold never fires, average at threshold does", () => {
  assert.strictEqual(runDrain(every(0, 900, 14.9), DC).fired.length, 0)
  assert.strictEqual(runDrain(every(0, 900, 15), DC).fired.length, 1)
})
test("drain: it is an average. A brief spike inside a calm window does not fire", () => {
  const seq = every(0, 900, (t) => (t % 180 < 20 ? 40 : 6))
  assert.strictEqual(runDrain(seq, DC).fired.length, 0)
})
test("drain: a long spike that lifts the average over the threshold does fire", () => {
  const seq = every(0, 400, (t) => (t >= 100 ? 40 : 5))
  const r = runDrain(seq, DC)
  assert.strictEqual(r.fired.length, 1)
  assert.ok(r.fired[0][1].watts >= 15)
})
test("drain: window slides, old calm samples drop out", () => {
  const r = runDrain(every(0, 600, (t) => (t < 300 ? 3 : 30)), DC)
  assert.strictEqual(r.fired.length, 1)
  // average of last 180 s must be >= 15: window 300..480 is all 30, but 290..470 etc mix
  assert.ok(r.fired[0][0] > 300 && r.fired[0][0] <= 480)
})
test("drain: only while on battery. Charging, full, not charging never fire", () => {
  for (const status of ["Charging", "Full", "Not charging", "Unknown", ""])
    assert.strictEqual(runDrain(every(0, 900, 30, status), DC).fired.length, 0, status)
})
test("drain: plugging in clears the window; unplugging starts over", () => {
  const seq = [...every(0, 120, 30), ...every(130, 200, 30, "Charging"), ...every(210, 500, 30)]
  const r = runDrain(seq, DC)
  assert.strictEqual(r.fired.length, 1)
  assert.strictEqual(r.fired[0][0], 380)          // 210 + 170
})
test("drain: unknown watts (-1) while discharging never fire and clear the window", () => {
  assert.strictEqual(runDrain(every(0, 900, -1), DC).fired.length, 0)
  const r = runDrain(every(0, 400, (t) => (t === 150 ? -1 : 30)), DC)
  assert.strictEqual(r.fired[0][0], 330)           // restarted at 160 (first sample after the unknown)
  assert.strictEqual(A.drainStep(A.drainInit(), { status: "Discharging", watts: NaN }, DC, 0).action, null)
  assert.strictEqual(A.drainStep(A.drainInit(), null, DC, 0).action, null)
  assert.strictEqual(A.drainStep(A.drainInit(), { status: "Discharging" }, DC, 0).action, null)
})
test("drain: no repeat while the draw stays high", () => {
  assert.strictEqual(runDrain(every(0, 7200, 30), DC).fired.length, 1)
})
test("drain: hysteresis. Dipping below for under 2 minutes does not re-arm", () => {
  const seq = [...every(0, 190, 30), ...every(200, 300, 5), ...every(310, 3000, 30)]
  assert.strictEqual(runDrain(seq, DC).fired.length, 1)
})
test("drain: re-arms after 2 minutes below the threshold, then 15 minute limit applies", () => {
  // fire 170; below 200..320 -> re-armed at 320; high again from 330; window met 500; limit until 1070
  const seq = [...every(0, 190, 30), ...every(200, 320, 5), ...every(330, 1200, 30)]
  const r = runDrain(seq, DC)
  assert.strictEqual(r.fired.length, 2)
  assert.strictEqual(r.fired[1][0], 1070)
})
test("drain: re-arm also happens while plugged in for 2 minutes", () => {
  const seq = [...every(0, 190, 30), ...every(200, 330, 0, "Charging"), ...every(340, 2000, 30)]
  const r = runDrain(seq, DC)
  assert.strictEqual(r.fired.length, 2)
  assert.ok(r.fired[1][0] === 170 + 900)
})
test("drain: plugged in for under 2 minutes does not re-arm", () => {
  const seq = [...every(0, 190, 30), ...every(200, 250, 0, "Charging"), ...every(260, 3000, 30)]
  assert.strictEqual(runDrain(seq, DC).fired.length, 1)
})
test("drain: disabled never fires; clears state", () => {
  assert.strictEqual(runDrain(every(0, 900, 40), { ...DC, on: false }).fired.length, 0)
  const r = runDrain(every(0, 100, 40), { ...DC, on: false })
  assert.deepStrictEqual(J(r.state.samples), [])
})
test("drain: threshold raised live above the average stops the alert", () => {
  const r = runDrain(every(0, 600, 20), (t) => ({ ...DC, watts: t >= 100 ? 25 : 15 }))
  assert.strictEqual(r.fired.length, 0)
})
test("drain: threshold lowered live fires at once if the window already qualifies", () => {
  const r = runDrain(every(0, 600, 12), (t) => ({ ...DC, watts: t >= 200 ? 10 : 15 }))
  assert.strictEqual(r.fired.length, 1)
  assert.strictEqual(r.fired[0][0], 200)
})
test("drain: duration changed live", () => {
  const r = runDrain(every(0, 600, 30), (t) => ({ ...DC, minutes: t >= 50 ? 1 : 3 }))
  assert.strictEqual(r.fired[0][0], 50)
  const r2 = runDrain(every(0, 600, 30), (t) => ({ ...DC, minutes: t >= 100 ? 5 : 3 }))
  assert.strictEqual(r2.fired[0][0], 290)         // longer duration: waits for 5 min of data
})
test("drain: sample gap clears the window", () => {
  const seq = [...every(0, 100, 30), ...every(5000, 5100, 30)]
  assert.strictEqual(runDrain(seq, DC).fired.length, 0)
  const r = runDrain([...every(0, 100, 30), ...every(5000, 5200, 30)], DC)
  assert.strictEqual(r.fired[0][0], 5170)
})
test("drain: window memory stays bounded", () => {
  const r = runDrain(every(0, 100000, 1), DC)
  assert.ok(r.state.samples.length <= 19)
})
test("drain: state is not mutated; junk state does not crash", () => {
  const st = A.drainInit(), frozen = JSON.stringify(st)
  A.drainStep(st, { status: "Discharging", watts: 30 }, DC, 5)
  assert.strictEqual(JSON.stringify(st), frozen)
  for (const bad of [null, undefined, {}, { samples: "x" }, 7])
    assert.doesNotThrow(() => A.drainStep(bad, { status: "Discharging", watts: 30 }, DC, 1))
})
test("alerts are independent", () => {
  // hot and draining together: both fire, each once
  const h = runHeat(every(0, 300, 95), HC)
  const d = runDrain(every(0, 300, 30), DC)
  assert.strictEqual(h.fired.length + d.fired.length, 2)
})

// ---------------------------------------------------------------- top-procs parsing
test("parseProc reads the first row of a warm snapshot", () => {
  const ok = JSON.stringify({ warm: true, totalCpu: 80, rows: [{ name: "firefox", cpu: 34.6, share: 0.4, rssMb: 900, count: 12, killable: true, pids: [1] }, { name: "x", cpu: 1 }] })
  assert.deepStrictEqual(J(A.parseProc(ok)), { name: "firefox", cpu: 35 })
})
test("parseProc rejects cold, empty and malformed output", () => {
  assert.strictEqual(A.parseProc(JSON.stringify({ warm: false, rows: [{ name: "a", cpu: 0 }] })), null)
  assert.strictEqual(A.parseProc(JSON.stringify({ warm: true, rows: [] })), null)
  for (const bad of ["", "nope", "null", "[]", "{", undefined, null, JSON.stringify({ warm: true, rows: [{ name: 5, cpu: 1 }] }),
                     JSON.stringify({ warm: true, rows: [{ name: "a", cpu: "9" }] }),
                     JSON.stringify({ warm: true, rows: [{ name: "a", cpu: -1 }] }),
                     JSON.stringify({ warm: true, rows: [null] }),
                     JSON.stringify({ warm: true, rows: [{ name: "  ", cpu: 3 }] })])
    assert.strictEqual(A.parseProc(bad), null)
})
test("parseProc cleans names", () => {
  const p = A.parseProc(JSON.stringify({ warm: true, rows: [{ name: "a\u0007b\nc" + "x".repeat(60), cpu: 9 }] }))
  assert.strictEqual(p.name.length, 28)
  assert.ok(!/[\u0000-\u001f]/.test(p.name))
})
test("parseProc strips markup and placeholders from names", () => {
  const p = A.parseProc(JSON.stringify({ warm: true, rows: [{ name: "<a href=x>%2 &amp; \"q\"</a>", cpu: 9 }] }))
  assert.ok(!/[<>&"'%]/.test(p.name), p.name)
  assert.strictEqual(A.parseProc(JSON.stringify({ warm: true, rows: [{ name: "<>%&", cpu: 9 }] })), null)
  assert.strictEqual(A.parseProc(JSON.stringify({ warm: true, rows: [{ name: "node app.js", cpu: 9 }] })).name, "node app.js")
})
test("nameable", () => {
  assert.strictEqual(A.nameable({ name: "a", cpu: 5 }), true)
  assert.strictEqual(A.nameable({ name: "a", cpu: 4 }), false)
  assert.strictEqual(A.nameable(null), false)
})

console.log("test-alerts: " + n + " tests passed")
