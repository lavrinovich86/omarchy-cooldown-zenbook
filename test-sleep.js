// node test-sleep.js
// Unit tests for Sleep.js, then an integration test that runs the exact
// commands Sleep.js plans against COPIES of Sandman's files. The real config
// files are only read, never written.
const fs = require("fs")
const os = require("os")
const path = require("path")
const cp = require("child_process")
const assert = require("assert")

// Sleep.js is a QML pragma library; strip the pragma line so node can load it.
const src = fs.readFileSync(path.join(__dirname, "Sleep.js"), "utf8").replace(/^\.pragma library\s*$/m, "")
const S = new Function(src + "\nreturn { MAX_SECONDS, LIDS, validSeconds, validLid, cleanValues, parseStatus, sameValues, encodeSnapshot, decodeSnapshot, canHibernate, presetTarget, matchesTarget, activePreset, plan, cliArgv, validNeverHours, deadlineFor, returnTarget, timerMs, durationParts, describe, sleepBlockedByLid, remainingParts, unmet }")()

let passed = 0
function t(name, fn) {
  try { fn(); passed++ } catch (e) { console.error("FAIL " + name + "\n  " + e.message); process.exitCode = 1 }
}

const CUR = { screensaver: 60, display: 300, lock: 300, sleep: 40500, hibernate: 0, lid: "display" }
const CAPS = { lidPresent: true, sthAvailable: true, helperOk: true }
const NOHELPER = { lidPresent: true, sthAvailable: true, helperOk: false }

// ---- validation ----
t("validSeconds accepts 0 and the cap, rejects junk", () => {
  assert.strictEqual(S.validSeconds(0), 0)
  assert.strictEqual(S.validSeconds("300"), 300)
  assert.strictEqual(S.validSeconds(S.MAX_SECONDS), S.MAX_SECONDS)
  for (const bad of [-1, S.MAX_SECONDS + 1, NaN, Infinity, "abc", "", null, undefined, true, false, {}, []])
    assert.strictEqual(S.validSeconds(bad), -1, String(bad))
})
t("validLid", () => {
  for (const l of ["system", "nothing", "display", "sleep", "hibernate"]) assert.strictEqual(S.validLid(l), l)
  for (const l of ["", "never", "Sleep", null, 3, "sleep;rm"]) assert.strictEqual(S.validLid(l), "")
})
t("cleanValues rejects incomplete or bad objects", () => {
  assert.deepStrictEqual(S.cleanValues(CUR), CUR)
  assert.strictEqual(S.cleanValues(null), null)
  assert.strictEqual(S.cleanValues(Object.assign({}, CUR, { lock: -5 })), null)
  assert.strictEqual(S.cleanValues(Object.assign({}, CUR, { lid: "x" })), null)
  const o = Object.assign({}, CUR); delete o.sleep
  assert.strictEqual(S.cleanValues(o), null)
})

// ---- status parsing (the real status text of this machine) ----
const STATUS = '{"screensaver":60,"display":300,"lock":300,"sleep":40500,"hibernate":0,"lid":"display","lidPresent":true,"lidClosed":false,"internalDisplay":"eDP-1","hibernateAvailable":true,"suspendThenHibernateAvailable":true,"idle":false,"stayAwake":true,"saving":false,"error":""}'
t("parseStatus reads Sandman status", () => {
  const s = S.parseStatus(STATUS)
  assert.deepStrictEqual(s.values, CUR)
  assert.strictEqual(s.stayAwake, true)
  assert.strictEqual(s.sthAvailable, true)
  assert.strictEqual(s.lidPresent, true)
  assert.strictEqual(s.saving, false)
})
t("parseStatus returns null for garbage", () => {
  for (const bad of ["", "Target not found.", "{", "[]", "null", '{"screensaver":60}', '{"screensaver":"x","display":1,"lock":1,"sleep":1,"hibernate":0,"lid":"system"}'])
    assert.strictEqual(S.parseStatus(bad), null, bad)
})
t("parseStatus ignores text printed before the JSON", () => {
  const s = S.parseStatus("  WARN: Detected locale C\n" + STATUS + "\n")
  assert.deepStrictEqual(s.values, CUR)
})
t("parseStatus bounds the error text", () => {
  const long = JSON.parse(STATUS); long.error = "x".repeat(500)
  assert.strictEqual(S.parseStatus(JSON.stringify(long)).error.length, 120)
})

// ---- snapshots ----
t("snapshot round trip", () => {
  assert.strictEqual(S.encodeSnapshot(CUR), '[60,300,300,40500,0,"display"]')
  assert.deepStrictEqual(S.decodeSnapshot(S.encodeSnapshot(CUR)), CUR)
})
t("snapshot worst case fits the 80 character pref limit", () => {
  const worst = { screensaver: S.MAX_SECONDS, display: S.MAX_SECONDS, lock: S.MAX_SECONDS, sleep: S.MAX_SECONDS, hibernate: S.MAX_SECONDS, lid: "hibernate" }
  const e = S.encodeSnapshot(worst)
  assert.ok(e.length <= 80, "length " + e.length)
  assert.deepStrictEqual(S.decodeSnapshot(e), worst)
})
t("decodeSnapshot rejects bad text", () => {
  for (const bad of ["", "{}", "[1,2]", '[60,300,300,40500,0,"nope"]', '[60,300,300,40500,-1,"display"]', "[60,300,300,40500,0,\"display\",1]", "x"])
    assert.strictEqual(S.decodeSnapshot(bad), null, bad)
})

// ---- presets ----
t("battery preset values", () => {
  assert.deepStrictEqual(S.presetTarget("battery", CAPS), { screensaver: 0, display: 60, lock: 120, sleep: 300, lid: "sleep", hibernate: 900 })
})
t("battery preset leaves hibernate alone without the helper or without support", () => {
  assert.strictEqual(S.presetTarget("battery", NOHELPER).hibernate, undefined)
  assert.strictEqual(S.presetTarget("battery", { lidPresent: true, sthAvailable: false, helperOk: true }).hibernate, undefined)
})
t("battery preset leaves the lid alone on a machine without a lid", () => {
  assert.strictEqual(S.presetTarget("battery", { lidPresent: false, sthAvailable: false, helperOk: false }).lid, undefined)
})
t("balanced sets only screen, lock and sleep", () => {
  assert.deepStrictEqual(S.presetTarget("balanced", CAPS), { display: 300, lock: 300, sleep: 900 })
})
t("never sets every idle timer off and leaves lid and hibernate", () => {
  assert.deepStrictEqual(S.presetTarget("never", CAPS), { screensaver: 0, display: 0, lock: 0, sleep: 0 })
})
t("unknown preset", () => assert.strictEqual(S.presetTarget("x", CAPS), null))

t("activePreset on the current machine values is custom", () => assert.strictEqual(S.activePreset(CUR, CAPS), "custom"))
t("activePreset recognises each preset after applying it", () => {
  for (const id of ["battery", "balanced", "never"]) {
    const applied = Object.assign({}, CUR, S.presetTarget(id, CAPS))
    assert.strictEqual(S.activePreset(applied, CAPS), id)
  }
})
t("balanced ignores screensaver, hibernate and lid", () => {
  const v = { screensaver: 150, display: 300, lock: 300, sleep: 900, hibernate: 3600, lid: "nothing" }
  assert.strictEqual(S.activePreset(v, CAPS), "balanced")
})
t("battery needs lid=sleep and screensaver off", () => {
  const ok = { screensaver: 0, display: 60, lock: 120, sleep: 300, hibernate: 900, lid: "sleep" }
  assert.strictEqual(S.activePreset(ok, CAPS), "battery")
  assert.strictEqual(S.activePreset(Object.assign({}, ok, { lid: "display" }), CAPS), "custom")
  assert.strictEqual(S.activePreset(Object.assign({}, ok, { screensaver: 150 }), CAPS), "custom")
  assert.strictEqual(S.activePreset(Object.assign({}, ok, { hibernate: 0 }), CAPS), "custom")
  assert.strictEqual(S.activePreset(Object.assign({}, ok, { hibernate: 0 }), NOHELPER), "battery")
})
t("one off value is custom", () => {
  assert.strictEqual(S.activePreset({ screensaver: 0, display: 0, lock: 0, sleep: 60, hibernate: 0, lid: "system" }, CAPS), "custom")
})

// ---- plan ----
t("plan lists only changed values, in a safe order, hibernate last", () => {
  const p = S.plan(CUR, S.presetTarget("battery", CAPS), CAPS)
  assert.deepStrictEqual(p.steps, [
    { type: "cli", args: ["set-lid", "sleep"] },
    { type: "cli", args: ["set-screensaver", "0"] },
    { type: "cli", args: ["set-display", "60"] },
    { type: "cli", args: ["set-lock", "120"] },
    { type: "cli", args: ["set-sleep", "300"] },
    { type: "ipc", method: "setHibernate", arg: "900" }
  ])
  assert.deepStrictEqual(p.skipped, [])
})
t("plan skips unchanged values", () => {
  const p = S.plan(CUR, S.presetTarget("balanced", CAPS), CAPS)
  assert.deepStrictEqual(p.steps, [{ type: "cli", args: ["set-sleep", "900"] }])
})
t("plan is empty when already applied", () => {
  const applied = Object.assign({}, CUR, S.presetTarget("battery", CAPS))
  assert.deepStrictEqual(S.plan(applied, S.presetTarget("battery", CAPS), CAPS), { steps: [], skipped: [] })
})
t("plan never emits a hibernate write without the helper", () => {
  const p = S.plan(CUR, { hibernate: 900 }, NOHELPER)
  assert.deepStrictEqual(p.steps, [])
  assert.deepStrictEqual(p.skipped, ["hibernate"])
})
t("plan may clear hibernate when the helper exists, even if suspend-then-hibernate is unsupported", () => {
  const cur = Object.assign({}, CUR, { hibernate: 900 })
  const p = S.plan(cur, { hibernate: 0 }, { lidPresent: true, sthAvailable: false, helperOk: true })
  assert.deepStrictEqual(p.steps, [{ type: "ipc", method: "setHibernate", arg: "0" }])
})
t("plan drops invalid targets", () => {
  const p = S.plan(CUR, { sleep: -1, lock: "abc", lid: "evil", display: 120 }, CAPS)
  assert.deepStrictEqual(p.steps, [{ type: "cli", args: ["set-display", "120"] }])
})
t("plan argv contains no shell text", () => {
  const a = S.cliArgv("python3", "/x/sandman.py", { type: "cli", args: ["set-lid", "sleep"] })
  assert.deepStrictEqual(a, ["python3", "/x/sandman.py", "set-lid", "sleep"])
})
t("unmet lists keys that did not stick", () => {
  assert.deepStrictEqual(S.unmet(CUR, { display: 300, lock: 120 }, CAPS), ["lock"])
})

// ---- never sleep ----
t("never hours are 1 or 4 only", () => {
  assert.strictEqual(S.validNeverHours(1), 1)
  assert.strictEqual(S.validNeverHours("4"), 4)
  for (const bad of [0, 2, 8, -1, "x", null]) assert.strictEqual(S.validNeverHours(bad), 0)
  assert.strictEqual(S.deadlineFor(1000, 4), 1000 + 4 * 3600)
  assert.strictEqual(S.deadlineFor(1000, 3), 0)
})
t("returnTarget prefers the live values, then the snapshot, then balanced", () => {
  assert.deepStrictEqual(S.returnTarget(CUR, null, CAPS), CUR)
  const neverNow = Object.assign({}, CUR, S.presetTarget("never", CAPS))
  const orig = { screensaver: 60, display: 300, lock: 300, sleep: 40500, hibernate: 0, lid: "display" }
  assert.deepStrictEqual(S.returnTarget(neverNow, orig, CAPS), orig)
  const b = S.returnTarget(neverNow, null, CAPS)
  assert.strictEqual(b.display, 300); assert.strictEqual(b.sleep, 900); assert.strictEqual(b.lid, neverNow.lid)
  assert.ok(S.cleanValues(b))
})
t("timerMs", () => {
  assert.strictEqual(S.timerMs(1100, 1000), 100000)
  assert.strictEqual(S.timerMs(900, 1000), 0)
  assert.strictEqual(S.timerMs(0, 1000), -1)
  assert.strictEqual(S.timerMs("x", 1000), -1)
  assert.strictEqual(S.timerMs(1000 + 5 * 3600, 1000), -1)
})
t("remainingParts", () => {
  assert.strictEqual(S.remainingParts(1000, 2000), null)
  assert.deepStrictEqual(S.remainingParts(1000 + 3 * 3600 + 120, 1000), { key: "dur.hmin", a: "3", b: "2" })
})

// ---- words ----
t("durationParts", () => {
  assert.deepStrictEqual(S.durationParts(45), { key: "dur.s", a: "45" })
  assert.deepStrictEqual(S.durationParts(60), { key: "dur.min", a: "1" })
  assert.deepStrictEqual(S.durationParts(300), { key: "dur.min", a: "5" })
  assert.deepStrictEqual(S.durationParts(3600), { key: "dur.h", a: "1" })
  assert.deepStrictEqual(S.durationParts(5400), { key: "dur.hmin", a: "1", b: "30" })
  assert.deepStrictEqual(S.durationParts(40500), { key: "dur.hmin", a: "11", b: "15" })
  assert.deepStrictEqual(S.durationParts(3590), { key: "dur.h", a: "1" })
})
t("describe gives plain lines", () => {
  const d = S.describe(CUR)
  assert.deepStrictEqual(d[0], { key: "line.display", dur: { key: "dur.min", a: "5" } })
  assert.strictEqual(d.find(x => x.key === "line.hibernate.off") !== undefined, true)
  assert.strictEqual(d[d.length - 1].key, "line.lid.display")
  const b = S.describe({ screensaver: 0, display: 60, lock: 120, sleep: 300, hibernate: 900, lid: "sleep" })
  assert.strictEqual(b[b.length - 1].key, "line.lid.sleephib")
  assert.ok(b.find(x => x.key === "line.screensaver.off"))
  assert.deepStrictEqual(S.describe(null), [])
})
t("sleepBlockedByLid", () => {
  assert.strictEqual(S.sleepBlockedByLid(CUR), true)
  assert.strictEqual(S.sleepBlockedByLid(Object.assign({}, CUR, { lid: "sleep" })), false)
  assert.strictEqual(S.sleepBlockedByLid(Object.assign({}, CUR, { sleep: 0 })), false)
})

// ---- integration against copies of the real Sandman files ----
const HOME = os.homedir()
const SANDMAN_PY = path.join(HOME, ".config/omarchy/plugins/lgse.sandman/sandman.py")
if (fs.existsSync(SANDMAN_PY)) {
  const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "sleep-test-"))
  try {
    const cfg = path.join(tmp, "sandman.json")
    const shellJson = path.join(tmp, "shell.json")
    const bindings = path.join(tmp, "bindings.lua")
    const realCfg = path.join(HOME, ".config/omarchy/sandman.json")
    const realShell = path.join(HOME, ".config/omarchy/shell.json")
    fs.copyFileSync(fs.existsSync(realCfg) ? realCfg : path.join(tmp, "x"), cfg)
    fs.copyFileSync(realShell, shellJson)
    fs.writeFileSync(bindings, "-- user bindings\n")
    const before = {
      shell: JSON.parse(fs.readFileSync(shellJson, "utf8")),
      realCfgText: fs.readFileSync(realCfg, "utf8"),
      realShellText: fs.readFileSync(realShell, "utf8")
    }
    const env = Object.assign({}, process.env, {
      SANDMAN_CONFIG_PATH: cfg, OMARCHY_SHELL_CONFIG_PATH: shellJson,
      SANDMAN_HYPR_BINDINGS_PATH: bindings, SANDMAN_DISABLE_HYPR_SYNC: "1"
    })
    const run = (args) => cp.execFileSync("python3", ["-I", SANDMAN_PY].concat(args), { env, encoding: "utf8" })
    const readCfg = () => JSON.parse(fs.readFileSync(cfg, "utf8"))
    const applyAll = (target) => {
      const cur = S.cleanValues(JSON.parse(run(["get"])))
      const p = S.plan(cur, target, NOHELPER)   // CLI steps only; hibernate needs the live service
      for (const step of p.steps) if (step.type === "cli") run(S.cliArgv("python3", SANDMAN_PY, step).slice(2))
      return p
    }

    t("integration: battery preset lands in the copied sandman.json and shell.json", () => {
      applyAll(S.presetTarget("battery", CAPS))
      const c = readCfg()
      assert.deepStrictEqual([c.screensaver, c.display, c.lock, c.sleep, c.lid], [0, 60, 120, 300, "sleep"])
      const sh = JSON.parse(fs.readFileSync(shellJson, "utf8"))
      assert.strictEqual(sh.idle.lock, 120)
      assert.strictEqual(sh.idle.screensaver, 121)       // Omarchy needs a positive value: Sandman simulates "off"
      for (const k of Object.keys(before.shell)) if (k !== "idle") assert.deepStrictEqual(sh[k], before.shell[k], "shell.json key " + k + " changed")
      assert.strictEqual(S.activePreset(S.cleanValues(JSON.parse(run(["get"]))), NOHELPER), "battery")
    })
    t("integration: never sleep, then restore the original snapshot", () => {
      const original = S.decodeSnapshot(S.encodeSnapshot(JSON.parse(before.realCfgText)))
      applyAll(S.presetTarget("never", CAPS))
      assert.strictEqual(S.activePreset(S.cleanValues(JSON.parse(run(["get"]))), NOHELPER), "never")
      applyAll(original)
      assert.deepStrictEqual(S.cleanValues(JSON.parse(run(["get"]))), original)
      assert.deepStrictEqual(readCfg(), JSON.parse(before.realCfgText), "restored file differs from the original")
    })
    t("integration: the real config files were not touched", () => {
      assert.strictEqual(fs.readFileSync(realCfg, "utf8"), before.realCfgText)
      assert.strictEqual(fs.readFileSync(realShell, "utf8"), before.realShellText)
    })
  } finally {
    fs.rmSync(tmp, { recursive: true, force: true })
  }
} else {
  console.log("skipped integration tests: sandman.py not found")
}

console.log(passed + " tests passed" + (process.exitCode ? ", with failures" : ""))
