.pragma library

// Pure logic for the Radios panel. Output of scripts/radios-state in,
// argv arrays for the switch commands out. Nothing here runs a command.

function cleanText(s, max) {
  return String(s === undefined || s === null ? "" : s).replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]/g, "").substring(0, max || 40)
}

function onOff(v) { return v === "on" ? "on" : (v === "off" ? "off" : "unknown") }

// raw: key=value lines. Anything unexpected falls back to "unknown" / empty.
function parseState(raw) {
  var s = { wifi: "unknown", wifiHard: false, bt: "unknown", btHard: false, ssid: "", signal: -1, btDevices: [] }
  var lines = String(raw || "").split("\n")
  for (var i = 0; i < lines.length; i++) {
    var line = lines[i]
    var eq = line.indexOf("=")
    if (eq < 1) continue
    var k = line.substring(0, eq), v = line.substring(eq + 1)
    if (k === "wifi") s.wifi = onOff(v)
    else if (k === "bt") s.bt = onOff(v)
    else if (k === "wifi_hard") s.wifiHard = v === "1"
    else if (k === "bt_hard") s.btHard = v === "1"
    else if (k === "ssid") s.ssid = cleanText(v, 40)
    else if (k === "signal") {
      var n = /^[0-9]{1,3}$/.test(v) ? parseInt(v, 10) : -1
      s.signal = n >= 0 && n <= 100 ? n : -1
    } else if (k === "btdev" && s.btDevices.length < 3) {
      var name = cleanText(v, 40)
      if (name !== "") s.btDevices.push(name)
    }
  }
  return s
}

// The Wi-Fi radio goes through NetworkManager (polkit lets the logged-in user
// do this without root). Bluetooth goes through Omarchy's own command, which
// blocks or unblocks the radio with rfkill and survives a reboot.
function wifiCmd(on) { return ["nmcli", "radio", "wifi", on ? "on" : "off"] }
function btCmd(on) { return ["omarchy-bluetooth-power", on ? "on" : "off"] }

// Bluetooth first, Wi-Fi last, so the Wi-Fi drop is the final step.
function bothOffCmds() { return [btCmd(false), wifiCmd(false)] }

// "Both off" is pointless when both radios are already off or unknown.
function canGoOffline(s) { return s.wifi === "on" || s.bt === "on" }
