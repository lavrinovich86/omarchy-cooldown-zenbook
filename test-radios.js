// Run: node test-radios.js   (loads Radios.js without its QML-only pragma line)
// Toggle commands are only ever run against fake scripts in a temp dir; each
// command is resolved into that dir before it runs, so a PATH slip cannot
// switch a real radio.
const fs = require("fs"), vm = require("vm"), assert = require("assert"), os = require("os"), path = require("path")
const cp = require("child_process")
const src = fs.readFileSync(__dirname + "/Radios.js", "utf8").replace(/^\.pragma library\s*$/m, "")
const ctx = {}; vm.createContext(ctx); vm.runInContext(src, ctx)
const R = ctx
const plain = v => JSON.parse(JSON.stringify(v))

// parseState
let s = plain(R.parseState("wifi=on\nwifi_hard=0\nbt=off\nbt_hard=1\nssid=Home\nsignal=54\nbtdev=Buds\nbtdev=Mouse\n"))
assert.deepStrictEqual(s, { wifi: "on", wifiHard: false, bt: "off", btHard: true, ssid: "Home", signal: 54, btDevices: ["Buds", "Mouse"] })
s = plain(R.parseState(""))
assert.deepStrictEqual(s, { wifi: "unknown", wifiHard: false, bt: "unknown", btHard: false, ssid: "", signal: -1, btDevices: [] })
s = plain(R.parseState("wifi=maybe\nbt=ON\nsignal=999\nnoise\n=x\nssid=<img src=x>\u0007bell\n"))
assert.strictEqual(s.wifi, "unknown"); assert.strictEqual(s.bt, "unknown"); assert.strictEqual(s.signal, -1)
assert.strictEqual(s.ssid, "<img src=x>bell")            // control chars gone; PlainText labels keep markup inert
assert.strictEqual(plain(R.parseState("signal=-5")).signal, -1)
assert.strictEqual(plain(R.parseState("signal=0")).signal, 0)
assert.strictEqual(R.parseState("ssid=" + "x".repeat(200)).ssid.length, 40)
assert.strictEqual(R.parseState("btdev=a\nbtdev=b\nbtdev=c\nbtdev=d").btDevices.length, 3)

// argv shapes: one element per argument, no shell
assert.deepStrictEqual(plain(R.wifiCmd(false)), ["nmcli", "radio", "wifi", "off"])
assert.deepStrictEqual(plain(R.wifiCmd(true)), ["nmcli", "radio", "wifi", "on"])
assert.deepStrictEqual(plain(R.btCmd(true)), ["omarchy-bluetooth-power", "on"])
assert.deepStrictEqual(plain(R.bothOffCmds()), [["omarchy-bluetooth-power", "off"], ["nmcli", "radio", "wifi", "off"]])
assert.strictEqual(R.canGoOffline({ wifi: "off", bt: "off" }), false)
assert.strictEqual(R.canGoOffline({ wifi: "on", bt: "off" }), true)
assert.strictEqual(R.canGoOffline({ wifi: "unknown", bt: "on" }), true)

// Fake radios: nmcli and omarchy-bluetooth-power keep state in files; rfkill,
// bluetoothctl and omarchy-network-status answer canned text.
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), "radios-test-"))
const fake = path.join(tmp, "fakebin"), st = path.join(tmp, "state")
fs.mkdirSync(fake); fs.mkdirSync(st)
fs.writeFileSync(path.join(st, "wifi"), "enabled"); fs.writeFileSync(path.join(st, "bt"), "on")
const w = (n, body) => fs.writeFileSync(path.join(fake, n), "#!/bin/bash\n" + body, { mode: 0o755 })
w("nmcli", `S=${st}
case "$*" in
  "radio wifi on") echo enabled >$S/wifi ;;
  "radio wifi off") echo disabled >$S/wifi ;;
  "-t -f WIFI,WIFI-HW radio") echo "$(cat $S/wifi):enabled" ;;
  *) echo "fake nmcli: unexpected $*" >&2; exit 2 ;;
esac
echo "nmcli $*" >>$S/log`)
w("omarchy-bluetooth-power", `S=${st}
case "$1" in
  on) echo on >$S/bt ;; off) echo off >$S/bt ;;
  is-on) [[ $(cat $S/bt) == on ]]; exit $? ;;
  *) exit 2 ;;
esac
echo "bt $*" >>$S/log`)
w("rfkill", `echo '{"rfkilldevices":[{"id":0,"type":"bluetooth","device":"hci0","soft":"unblocked","hard":"unblocked"},{"id":2,"type":"bluetooth","device":"asus-bluetooth","soft":"blocked","hard":"unblocked"}]}'`)
w("bluetoothctl", `[[ $1 == devices && $2 == Connected ]] && echo "Device AA:BB:CC:DD:EE:FF Fake Buds"`)
w("omarchy-network-status", `printf 'wifi\\tHome Net\\t61\\t5320.0\\n'`)

const env = { PATH: fake + ":/usr/bin:/bin", HOME: tmp }
function resolve(name) {
  const p = cp.execFileSync("/bin/bash", ["-c", "command -v " + name], { env }).toString().trim()
  assert.ok(p.startsWith(fake + "/"), name + " must resolve to the fake dir, got " + p)
  return p
}
for (const n of ["nmcli", "omarchy-bluetooth-power", "rfkill", "bluetoothctl", "omarchy-network-status"]) resolve(n)
function run(argv) { return cp.execFileSync(resolve(argv[0]), argv.slice(1), { env }).toString() }
function readState() { return plain(R.parseState(cp.execFileSync("/bin/bash", [__dirname + "/scripts/radios-state"], { env }).toString())) }

s = readState()
assert.strictEqual(s.wifi, "on"); assert.strictEqual(s.bt, "on"); assert.strictEqual(s.btHard, false)
assert.strictEqual(s.ssid, "Home Net"); assert.strictEqual(s.signal, 61); assert.deepStrictEqual(s.btDevices, ["Fake Buds"])

run(R.wifiCmd(false))
s = readState(); assert.strictEqual(s.wifi, "off"); assert.strictEqual(s.ssid, ""); assert.strictEqual(s.bt, "on")
run(R.wifiCmd(true))
run(R.btCmd(false))
s = readState(); assert.strictEqual(s.wifi, "on"); assert.strictEqual(s.bt, "off"); assert.deepStrictEqual(s.btDevices, [])
run(R.btCmd(true))
R.bothOffCmds().forEach(c => run(plain(c)))
s = readState(); assert.strictEqual(s.wifi, "off"); assert.strictEqual(s.bt, "off")
assert.strictEqual(R.canGoOffline(s), false)
const writes = fs.readFileSync(path.join(st, "log"), "utf8").trim().split("\n").filter(l => !/-t -f|is-on/.test(l))
assert.deepStrictEqual(writes, ["nmcli radio wifi off", "nmcli radio wifi on", "bt off", "bt on", "bt off", "nmcli radio wifi off"])

fs.rmSync(tmp, { recursive: true })
console.log("test-radios: all passed")
