// Run: node test-profiles.js   (loads Profiles.js without its QML-only pragma line)
const fs = require("fs"), vm = require("vm"), assert = require("assert")
const src = fs.readFileSync(__dirname + "/Profiles.js", "utf8").replace(/^\.pragma library\s*$/m, "")
const ctx = {}; vm.createContext(ctx); vm.runInContext(src, ctx)
const P = ctx

// sanitize: bad input falls back to neutral values and is clamped
let s = P.sanitize({ fan: "turbo", boost: "x", cap: 5, refresh: 9999, platform: "x", kbd: "neon", brightness: 2, epp: "turbo", noAnimations: "yes" })
assert.deepStrictEqual(JSON.parse(JSON.stringify(s)), { fan: "auto", boost: true, cap: 1200000, platform: "Balanced", refresh: 360, kbd: "", brightness: 5, squeeze: false, tdp: 0, theme: false, sleep: "", epp: "", noAnimations: false })
assert.strictEqual(P.sanitize({ epp: "power" }).epp, "power"); assert.strictEqual(P.sanitize({ noAnimations: true }).noAnimations, true)
assert.strictEqual(P.builtin("extreme").noAnimations, true); assert.strictEqual(P.builtin("extreme").epp, "power")
assert.strictEqual(P.sanitize({ tdp: 3 }).tdp, 8); assert.strictEqual(P.sanitize({ tdp: 99 }).tdp, 28); assert.strictEqual(P.sanitize({ tdp: "x" }).tdp, 0)
assert.strictEqual(P.sanitize({ sleep: "weird" }).sleep, ""); assert.strictEqual(P.sanitize({ sleep: "battery" }).sleep, "battery")
assert.strictEqual(P.sanitize({ squeeze: "yes" }).squeeze, false); assert.strictEqual(P.builtin("extreme").tdp, 10); assert.strictEqual(P.builtin("extreme").squeeze, true)
assert.strictEqual(P.sanitize({ cap: 0 }).cap, 0)
assert.strictEqual(P.sanitize({ brightness: -1 }).brightness, -1)

// names
assert.strictEqual(P.cleanName("  a\u0000b\n c  "), "a b c")
assert.strictEqual(P.cleanName("x".repeat(40)).length, 24)
assert.strictEqual(P.cleanName(null), "")
assert.strictEqual(P.cleanName("<b>&\"x\""), "b x")
assert.strictEqual(P.cleanName("100%1 Work"), "100 1 Work")

// parse / serialize round trip, duplicate and bad names dropped
let list = P.parseCustom(JSON.stringify({ profiles: [{ name: "Work", fan: "max" }, { name: "Work" }, { name: "  " }, { name: "<img src=x>", boost: false }] }))
assert.strictEqual(list.length, 2)
assert.strictEqual(list[0].id, "c:Work"); assert.strictEqual(list[0].fan, "max")
assert.strictEqual(list[1].name, "img src=x")   // markup characters are stripped from names
assert.strictEqual(P.parseCustom("not json").length, 0)
assert.strictEqual(P.parseCustom("").length, 0)
let again = P.parseCustom(P.serializeCustom(list))
assert.deepStrictEqual(JSON.parse(JSON.stringify(again)), JSON.parse(JSON.stringify(list)))

// upsert / remove / limit
let l2 = P.upsert([], "A", { fan: "max" }); assert.strictEqual(l2.length, 1)
l2 = P.upsert(l2, "A", { fan: "auto" }); assert.strictEqual(l2.length, 1); assert.strictEqual(l2[0].fan, "auto")
assert.strictEqual(P.upsert(l2, "   ", {}).length, 1)
let full = []; for (let i = 0; i < 20; i++) full = P.upsert(full, "p" + i, {}); assert.strictEqual(full.length, 12)
assert.strictEqual(P.remove(l2, "c:A").length, 0)

// state
let st = P.parseState('{"active":"c:Work","autoCool":true,"boot":"4bad2db0-1d36-47a9-bbcc-cf4e86cbd6bf","evil":1}')
assert.strictEqual(st.active, "c:Work"); assert.strictEqual(st.autoCool, true); assert.strictEqual(st.autoEngaged, false)
assert.strictEqual(P.parseState('{"boot":"../../etc"}').boot, "")
assert.strictEqual(P.parseState("garbage").active, "")
assert.deepStrictEqual(JSON.parse(P.serializeState(st)), { active: "c:Work", autoCool: true, autoEngaged: false, autoSwitch: false, boot: st.boot, prefs: {} })
// prefs: whitelisted keys, scalar values only
let pr = P.parseState(JSON.stringify({ prefs: { "alert.on": true, "n": 5, "s": "x\u0001y", "Bad Key": 1, "obj": {}, "arr": [1], "nan": null } })).prefs
assert.deepStrictEqual(JSON.parse(JSON.stringify(pr)), { "alert.on": true, n: 5, s: "x y" })
assert.deepStrictEqual(JSON.parse(JSON.stringify(P.parseState('{"prefs":"no"}').prefs)), {})

// differs
const perf = P.builtin("performance")
const live = { fan: "auto", boost: true, capKhz: 0, platform: "performance", refresh: 120, kbd: "low", brightness: 80 }
assert.strictEqual(P.differs(perf, live), false)
assert.strictEqual(P.differs(perf, Object.assign({}, live, { platform: "quiet" })), true)
assert.strictEqual(P.differs(perf, Object.assign({}, live, { refresh: 60 })), true)
assert.strictEqual(P.differs(perf, Object.assign({}, live, { fan: "max" })), true)
assert.strictEqual(P.differs(P.builtin("saver"), Object.assign({}, live, { platform: "quiet", boost: false, refresh: 60, kbd: "off", brightness: 41 })), false)
assert.strictEqual(P.differs(P.builtin("saver"), Object.assign({}, live, { platform: "quiet", boost: false, refresh: 60, kbd: "off", brightness: 80 })), true)
// Performance on battery steps down to Balanced and should not show as modified
assert.strictEqual(P.differs(perf, Object.assign({}, live, { platform: "balanced", onBattery: true })), false)
assert.strictEqual(P.differs(perf, Object.assign({}, live, { platform: "balanced", onBattery: false })), true)
// Changing between two different non-zero CPU caps must count as modified
const capped = P.sanitize({ fan: "auto", boost: true, cap: 3500000, platform: "Balanced", refresh: 120 })
assert.strictEqual(P.differs(capped, Object.assign({}, live, { platform: "balanced", capKhz: 3500000 })), false)
assert.strictEqual(P.differs(capped, Object.assign({}, live, { platform: "balanced", capKhz: 3490000 })), false)
assert.strictEqual(P.differs(capped, Object.assign({}, live, { platform: "balanced", capKhz: 2000000 })), true)

// helper args and battery rule
assert.deepStrictEqual(Array.from(P.helperArgs(P.builtin("cooldown"))), ["apply", "max", "off", "reset", "power"])
assert.deepStrictEqual(Array.from(P.helperArgs(P.sanitize({ cap: 3000000 }))), ["apply", "auto", "on", "3000000"])
assert.deepStrictEqual(Array.from(P.helperArgs(P.sanitize({ cap: 3000000, epp: "balance_power" }))), ["apply", "auto", "on", "3000000", "balance_power"])
assert.strictEqual(P.differs(P.builtin("balanced"), Object.assign({}, live, { platform: "balanced", epp: "power" })), true)
assert.strictEqual(P.differs(P.builtin("balanced"), Object.assign({}, live, { platform: "balanced", epp: "balance_performance" })), false)
assert.strictEqual(P.batteryPlatform("Performance"), "Balanced"); assert.strictEqual(P.batteryPlatform("Quiet"), "Quiet")

// battery maths: 41.5 Wh at 9.4 W -> 4h 25m ; charging 41.5 -> 80% of 70.161 = 56.13 Wh, gap 14.61 Wh at 25 W = 35.05 min
assert.strictEqual(P.fmtDuration(P.hoursLeft(41.523, 9.4)), "4 h 25 min")
assert.strictEqual(P.hoursLeft(41.5, 0.2), -1)
assert.strictEqual(P.fmtDuration(P.hoursToLimit(41.523, 70.161, 80, 25)), "35 min")
assert.strictEqual(P.hoursToLimit(60, 70, 60, 25), 0)
assert.strictEqual(P.fmtDuration(-1), "")
console.log("all profile tests passed")
