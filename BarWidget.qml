import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.UPower
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Profiles.js" as Profiles
import "Ambient.js" as Ambient

BarWidget {
  id: root
  moduleName: "riebeklis.cooldown"
  // Built for one laptop only (ASUS Zenbook 14 UM3406KA). On any other model the
  // widget stays hidden and does nothing.
  property bool modelOk: false
  visible: modelOk
  implicitWidth: modelOk ? barRow.implicitWidth : 0
  implicitHeight: modelOk ? barRow.implicitHeight : 0

  // ---- Paths and constants ------------------------------------------------
  readonly property string pluginDir: Quickshell.env("HOME") + "/.config/omarchy/plugins/riebeklis.cooldown"
  readonly property string readScript: pluginDir + "/scripts/read-state"
  readonly property string helper: "/usr/local/libexec/omarchy-cooldown-helper"
  readonly property int helperVersion: 5
  readonly property string installCmd: "sudo " + pluginDir + "/helper/install.sh"
  readonly property string profilesPath:
    (Quickshell.env("XDG_CONFIG_HOME") || Quickshell.env("HOME") + "/.config") + "/riebeklis.cooldown/profiles.json"
  readonly property string statePath:
    (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/omarchy/riebeklis.cooldown/state.json"

  readonly property int autoOnC: 85
  readonly property int autoOffC: 75
  readonly property int historyLen: 60

  // ---- Live machine state (-1 / 0 / "" = not read yet) --------------------
  signal stateRead()
  property int tempC: -1
  property int gpuTempC: -1
  property int nvmeTempC: -1
  property int fanRpm: -1
  property int fanMode: -1          // 2 = auto, 0 = max
  property int boostState: -1       // 1 = on, 0 = off
  property int maxFreqKhz: 0
  property int cpuMaxKhz: 0
  property int curFreqKhz: 0
  property int nominalMhz: 0
  property string epp: ""
  property var eppAvail: []
  property real socW: -1
  property string platform: ""      // quiet | balanced | performance
  property string batStatus: ""
  property int batPct: -1
  property real batW: -1
  property real batNowWh: -1
  property real batFullWh: -1
  property real batDesignWh: -1
  property int batLimit: -1
  property int acOnline: -1
  property bool usbcOnline: false
  property string usbcType: ""
  property real usbcCurrentA: -1
  property real usbcVoltageV: -1
  property int kbdLevel: -1
  property int kbdMax: 3
  property int blRaw: -1
  property int blMax: 0
  property real alsLux: -1
  property int animOff: -1          // 1 = off, 0 = on, -1 = unknown
  property string monName: ""
  property string monRes: ""
  property int monHz: 0
  property var monRates: []
  property bool helperFile: false
  property string bootId: ""

  readonly property bool fanIsMax: fanMode === 0
  readonly property bool hot: tempC >= autoOnC
  readonly property bool onBatteryNow: batStatus === "Discharging"
  readonly property int blPct: blMax > 0 && blRaw >= 0 ? Math.round(blRaw * 100 / blMax) : -1
  readonly property string kbdName: ["off", "low", "med", "high"][Math.max(0, Math.min(3, kbdLevel))]
  readonly property int capKhz: (boostState === 1 && maxFreqKhz > 0 && cpuMaxKhz > 0 && maxFreqKhz < cpuMaxKhz - 1000) ? maxFreqKhz : 0
  readonly property real healthPct: batDesignWh > 0 && batFullWh > 0 ? batFullWh * 100 / batDesignWh : -1

  // ---- Helper, popup, tabs ------------------------------------------------
  property bool helperChecked: false
  property bool helperOk: false
  property string message: ""
  property bool popupOpen: false
  property string tab: "cooling"
  property bool saving: false
  property string confirmDeleteId: ""
  property bool copied: false

  // ---- Saved data (profiles file and state file) --------------------------
  property var customProfiles: []
  property string activeProfile: ""
  property bool autoCool: false
  property bool autoEngaged: false
  property bool autoSwitch: false
  property bool autoSuppressed: false
  property string savedBoot: ""
  property var prefs: ({})
  property bool stateLoaded: false
  property bool startupDone: false
  // A read that was taken just before one of our own writes lands can hand back
  // an older copy of a file. Files are not adopted for a few seconds after a
  // local write, so such a stale copy cannot undo what was just saved (it once
  // made the plugin forget that auto-cool had switched the fan to Max).
  property double lastLocalWriteMs: 0
  readonly property int staleGuardMs: 6000
  property string lastProfilesText: "\u0000"
  property string lastStateText: "\u0000"

  // ---- Samples for the charts and the time estimate -----------------------
  property var tempHist: []
  property var wattHist: []
  property var drawBuf: []

  // Heavy apps (Apps tab)
  property var procRows: []
  property bool procWarm: false
  property string killConfirm: ""

  function close() { popupOpen = false; saving = false; confirmDeleteId = ""; killConfirm = "" }

  Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- Host API for the feature panels (see FEATURES.md) --------------------
  readonly property QtObject i18n: strings

  function getPref(key, fallback) {
    var v = prefs[key]
    return v === undefined ? fallback : v
  }
  function setPref(key, value) {
    var next = {}
    for (var k in prefs) next[k] = prefs[k]
    next[key] = value
    prefs = Profiles.sanitizePrefs(next)
    saveState()
  }

  // Desktop notification. urgency: "low" | "normal" | "critical".
  property var notifyQueue: []
  function notify(title, body, urgency) {
    var u = urgency === "critical" || urgency === "low" ? urgency : "normal"
    notifyQueue = notifyQueue.concat([["omarchy-notification-send", "--app-name", "Cool Down", "-u", u,
                                       String(title).substring(0, 80), String(body || "").substring(0, 240)]])
    pumpNotify()
  }
  function pumpNotify() {
    if (notifyProc.running || notifyQueue.length === 0) return
    notifyProc.command = notifyQueue[0]
    notifyQueue = notifyQueue.slice(1)
    notifyProc.running = true
  }
  Process { id: notifyProc; onExited: Qt.callLater(root.pumpNotify) }

  readonly property color fg: Commons.Color.popups.text
  readonly property color dim: Qt.darker(Commons.Color.popups.text, 1.5)

  // ---- Formatting ---------------------------------------------------------
  function fmt(tmpl, a, b, c) {
    var args = [a, b, c]
    return String(tmpl).replace(/%([1-3])/g, function(_, n) {
      var v = args[parseInt(n, 10) - 1]
      return v === undefined ? ("%" + n) : String(v)
    })
  }
  function fmtTemp(c) { return c < 0 ? "—" : c + "°C" }
  function fmtRpm(r) { return r < 0 ? "—" : (r === 0 ? strings.t("rpm.off") : r + " rpm") }
  function fmtGhz(k) { return k <= 0 ? "—" : (Math.round(k / 100000) / 10).toFixed(1) + " GHz" }
  function fmtW(w) { return w < 0 ? "—" : (Math.round(w * 10) / 10).toFixed(1) + " W" }
  function platformLabel(p) {
    var k = String(p || "").toLowerCase()
    return k === "quiet" ? strings.t("power.quiet")
         : k === "balanced" ? strings.t("power.balanced")
         : k === "performance" ? strings.t("power.performance") : "—"
  }

  // Watts on the bar pill. On battery it is the real draw. On AC the battery
  // reports nothing useful, so only the chip's own figure is shown, labelled.
  readonly property string heroWatts: {
    if (batStatus === "Discharging" && batW >= 0) return fmtW(batW)
    if (batStatus === "Charging" && batW >= 0) return "+" + fmtW(batW)
    if (socW >= 0) return strings.t("watts.soc").arg(fmtW(socW))
    return ""
  }

  readonly property real avgDrawW: {
    if (drawBuf.length === 0) return -1
    var sum = 0
    for (var i = 0; i < drawBuf.length; i++) sum += drawBuf[i]
    return sum / drawBuf.length
  }

  readonly property string powerLine: {
    if (batStatus === "Discharging" && batW >= 0) {
      var left = Profiles.fmtDuration(Profiles.hoursLeft(batNowWh, avgDrawW))
      var base = socW >= 0 && batW >= socW
        ? strings.t("watts.draw.rest").arg(fmtW(batW)).arg(fmtW(socW))
        : strings.t("watts.draw").arg(fmtW(batW)).arg(fmtW(socW))
      return left !== "" ? base + " " + strings.t("watts.left").arg(left) : base
    }
    if (batStatus === "Charging" && batW >= 0) {
      var lim = batLimit > 0 ? batLimit : 100
      var to = Profiles.fmtDuration(Profiles.hoursToLimit(batNowWh, batFullWh, lim, batW))
      var line = strings.t("watts.charging").arg(fmtW(batW))
      return to !== "" ? line + " " + strings.t("watts.tolimit").arg(to).arg(lim) : line
    }
    if (acOnline === 1 && socW >= 0) {
      return batStatus === "Not charging" && batLimit > 0
        ? strings.t("watts.holding").arg(batLimit).arg(fmtW(socW))
        : strings.t("watts.ac").arg(fmtW(socW))
    }
    return strings.t("watts.none")
  }

  readonly property string statusLine:
    fmtTemp(tempC) + "  ·  " + fmtRpm(fanRpm) + "  ·  " + fmtGhz(curFreqKhz)

  readonly property string sensorLine: {
    var parts = []
    if (gpuTempC >= 0) parts.push(strings.t("sensors.gpu").arg(fmtTemp(gpuTempC)))
    if (nvmeTempC >= 0) parts.push(strings.t("sensors.nvme").arg(fmtTemp(nvmeTempC)))
    if (acOnline === 1 && usbcOnline) {
      var mode = usbcType !== "" ? usbcType : "PD"
      if (usbcVoltageV > 0 && usbcCurrentA > 0) {
        parts.push(strings.t("sensors.usbc.w").arg(mode).arg(Math.round(usbcVoltageV * usbcCurrentA)))
      } else if (usbcCurrentA > 0) {
        parts.push(strings.t("sensors.usbc.a").arg(mode).arg((Math.round(usbcCurrentA * 10) / 10).toFixed(1)))
      } else {
        parts.push(strings.t("sensors.usbc").arg(mode))
      }
    }
    return parts.join("  ·  ")
  }

  // ---- Profiles -----------------------------------------------------------
  function findProfile(id) {
    if (!id) return null
    var b = Profiles.builtin(id)
    if (b) return b
    for (var i = 0; i < customProfiles.length; i++) if (customProfiles[i].id === id) return customProfiles[i]
    return null
  }
  readonly property var activeP: findProfile(activeProfile)
  onActivePChanged: if (typeof profileDrop !== "undefined" && profileDrop) profileDrop.value = activeP ? activeProfile : ""
  readonly property bool activeIsCustom: activeProfile.indexOf("c:") === 0 && activeP !== null
  readonly property var liveSettings: ({
    fan: fanIsMax ? "max" : "auto",
    boost: boostState === 1,
    capKhz: capKhz,
    platform: platform,
    onBattery: onBatteryNow,
    refresh: monHz,
    kbd: kbdName,
    brightness: blPct,
    epp: epp
  })
  readonly property bool modified:
    activeP !== null && boostState >= 0 && platform !== "" && Profiles.differs(activeP, liveSettings)

  readonly property var chargerProfileOptions: {
    var list = []
    for (var i = 0; i < Profiles.BUILTIN.length; i++)
      list.push({ value: Profiles.BUILTIN[i].id, label: strings.t("profile." + Profiles.BUILTIN[i].id) })
    for (var j = 0; j < customProfiles.length; j++)
      list.push({ value: customProfiles[j].id, label: strings.t("profile.custom").arg(customProfiles[j].name) })
    return list
  }
  readonly property var profileOptions: {
    var list = []
    if (!activeP) list.push({ value: "", label: strings.t("profile.none") })
    return list.concat(chargerProfileOptions)
  }

  function profileLabel(id) {
    var p = findProfile(id)
    if (!p) return id
    return id.indexOf("c:") === 0 ? p.name : strings.t("profile." + id)
  }
  readonly property string chargerBatId: {
    var v = String(getPref("charger.bat", "saver"))
    return findProfile(v) ? v : "saver"
  }
  readonly property string chargerAcId: {
    var v = String(getPref("charger.ac", "balanced"))
    return findProfile(v) ? v : "balanced"
  }
  onChargerBatIdChanged: if (typeof batDrop !== "undefined" && batDrop) batDrop.value = chargerBatId
  onChargerAcIdChanged: if (typeof acDrop !== "undefined" && acDrop) acDrop.value = chargerAcId

  function profileHint(id) {
    if (!id) return ""
    if (id.indexOf("c:") === 0) return strings.t("profile.hint.custom")
    return strings.t("profile.hint." + id)
  }

  // ---- Command queue ------------------------------------------------------
  // Each item is { k: "h" | "u", c: [argv...] }: "h" goes through the root
  // helper, "u" runs as the normal user.
  property var queue: []
  property string currentKind: ""
  readonly property bool busy: queue.length > 0 || actionProc.running

  function hlp(args) { return { k: "h", c: args } }
  function usr(cmd) { return { k: "u", c: cmd } }

  function act(items) {
    queue = queue.concat(items)
    pump()
  }

  function pump() {
    if (actionProc.running || queue.length === 0) return
    var next = queue[0]
    queue = queue.slice(1)
    currentKind = next.k
    actionProc.command = next.k === "h" ? ["sudo", "-n", helper].concat(next.c) : next.c
    actionProc.running = true
  }

  // ---- Single actions -----------------------------------------------------
  function userAction() { message = "" }

  function setFan(mode) {
    userAction()
    autoEngaged = false
    autoSuppressed = (mode === "auto" && tempC >= autoOnC)
    saveState()
    act([hlp(["fan", mode])])
  }
  // Fan level 0..3: the laptop's three built-in fan curves (they come with the
  // Quiet, Balanced and Performance modes and also set CPU power), then Max.
  readonly property int fanLevel: fanIsMax ? 3 : (platform === "quiet" ? 0 : platform === "performance" ? 2 : 1)
  readonly property var fanLevelNames: [strings.t("power.quiet"), strings.t("power.balanced"), strings.t("power.performance"), strings.t("fan.max")]
  function setFanLevel(level) {
    var l = Math.max(0, Math.min(3, Math.round(level)))
    if (l === fanLevel) return
    if (l === 3) { setFan("max"); return }
    var wasMax = fanIsMax
    if (wasMax) setFan("auto")
    // Moving off Max: the fan stays on Auto, so Max is not restored afterwards.
    setPlatform(l === 0 ? "Quiet" : l === 2 ? "Performance" : "Balanced", wasMax)
  }

  function setBoost(on) { userAction(); act([hlp(["boost", on ? "on" : "off"])]) }
  function setMaxFreq(khz) { userAction(); act([hlp(["maxfreq", khz > 0 ? String(khz) : "reset"])]) }
  function setEpp(pref) { userAction(); act([hlp(["epp", pref])]) }

  // asusctl: "profile set <name>" switches the profile in use right now, while
  // -a / -b store the profile for AC and for battery. ORDER MATTERS: asusd
  // applies the battery profile as soon as -b is sent, even on AC, so sending
  // -b last turned a chosen Performance back into Balanced. The stored profiles
  // go first and the profile in use is set last. On battery the profile in use
  // steps down like the battery side does. asusd also puts the fan back on Auto
  // whenever the profile changes, so a fan that was on Max is sent to Max
  // again afterwards.
  function platformItems(p) {
    var bat = Profiles.batteryPlatform(p)
    return [usr(["asusctl", "profile", "set", "-b", bat]),
            usr(["asusctl", "profile", "set", "-a", p]),
            usr(["asusctl", "profile", "set", onBatteryNow ? bat : p])]
  }
  function setPlatform(p, leaveMax) {
    userAction()
    var items = platformItems(p)
    if (fanIsMax && helperOk && !leaveMax) items.push(hlp(["fan", "max"]))
    act(items)
  }
  function setRefresh(hz) {
    if (monName === "" || monRes === "" || monRates.indexOf(hz) < 0) return
    userAction()
    act([usr(["omarchy", "hyprland", "monitor", "resolution", "--monitor", monName, monRes + "@" + hz])])
  }
  function setBrightness(pct) {
    userAction()
    ambientEngine.noteManual()
    act([usr(["brightnessctl", "-c", "backlight", "set", Math.max(5, Math.min(100, Math.round(pct))) + "%"])])
  }
  function setBrightnessAuto(pct) {
    act([usr(["brightnessctl", "-c", "backlight", "set", Math.max(5, Math.min(100, Math.round(pct))) + "%"])])
  }
  // asusctl has no keyboard light interface on this model ("No aura interface
  // found", yet it exits 0), so the level goes through brightnessctl instead.
  function kbdValue(level) { return Math.max(0, ["off", "low", "med", "high"].indexOf(level)) }
  function setKbd(level) { userAction(); act([usr(["brightnessctl", "-d", "asus::kbd_backlight", "set", String(kbdValue(level))])]) }
  function setKbdAuto(levelInt) { act([usr(["brightnessctl", "-d", "asus::kbd_backlight", "set", String(Math.max(0, Math.min(3, Math.round(levelInt))))])]) }
  function setLimit(n) { userAction(); act([usr(["asusctl", "battery", "limit", String(Math.max(20, Math.min(100, Math.round(n))))])]) }
  function setOneshot() { userAction(); act([usr(["asusctl", "battery", "oneshot"])]) }
  function setAnimations(on) { userAction(); act([usr(["omarchy-toggle-animations", on ? "on" : "off"])]) }

  // ---- Profiles: apply, save, delete --------------------------------------
  function applyProfile(id) {
    var p = findProfile(id)
    if (!p) return
    message = ""
    var prev = activeP
    var releaseTdp = helperOk && p.tdp === 0 && getPref("tdp.active", false) === true
    // Platform profile goes first: applying it makes the firmware set its own
    // power limits and resets the fan to Auto, so helperArgs(p) and any
    // RyzenAdj limit run after it. When handing back TDP, cycle through another
    // platform first without restoring the old fan mode (helperArgs sets it).
    var items = releaseTdp ? tdpHandBack(p.platform, false) : platformItems(p.platform)
    if (helperOk) items.push(hlp(Profiles.helperArgs(p)))
    else message = strings.t("error.helper")
    if (p.refresh > 0 && p.refresh !== monHz && monRates.indexOf(p.refresh) >= 0 && monName !== "")
      items.push(usr(["omarchy", "hyprland", "monitor", "resolution", "--monitor", monName, monRes + "@" + p.refresh]))
    if (p.kbd !== "") items.push(usr(["brightnessctl", "-d", "asus::kbd_backlight", "set", String(kbdValue(p.kbd))]))
    if (p.brightness >= 0) {
      ambientEngine.noteManual()
      items.push(usr(["brightnessctl", "-c", "backlight", "set", p.brightness + "%"]))
    }

    if (p.noAnimations) {
      if (animOff === 0) {
        items.push(usr(["omarchy-toggle-animations", "off"]))
        setPref("anim.saved", true)
      }
    } else if (prev && prev.noAnimations && getPref("anim.saved", false) === true) {
      items.push(usr(["omarchy-toggle-animations", "on"]))
      setPref("anim.saved", false)
    }

    if (helperOk) {
      if (p.squeeze) items.push(hlp(["tune", "all", "on"]))
      else if (prev && prev.squeeze) items.push(hlp(["tune", "all", "off"]))
      if (p.tdp > 0) {
        items.push(hlp(["tdp", "set", String(p.tdp)]))
        setPref("tdp.active", true)
      } else if (releaseTdp) {
        items.push(hlp(["tdp", "release"]))
        setPref("tdp.active", false)
      }
    }
    if (p.theme) {
      if (String(getPref("theme.saver", "")) !== "") themeEngine.applySaver()
    } else if (prev && prev.theme) {
      themeEngine.restore()
    }
    if (p.sleep === "battery") sleepEngine.applyBatteryPreset()
    else if (p.sleep === "balanced") sleepEngine.applyBalancedPreset()
    else if (prev && prev.sleep === "battery") {
      if (sleepEngine.hasOriginal) sleepEngine.restoreOriginal()
      else sleepEngine.applyBalancedPreset()
    }

    autoEngaged = false
    autoSuppressed = false
    activeProfile = id
    saveState()
    act(items)
  }

  // Hand the CPU power limit back to the firmware. RyzenAdj limits cannot be
  // read back on this chip, so instead the platform profile is re-applied
  // (a different one first, so it is really sent again), which makes the
  // firmware set its own limits. Measured: 10 W limit, back to 15 W.
  function tdpHandBack(platformName, keepFanMax) {
    var cur = platformName === "Performance" || platformName === "Balanced" ? platformName : "Quiet"
    var other = cur === "Balanced" ? "Quiet" : "Balanced"
    var bat = Profiles.batteryPlatform(cur)
    var restoreMax = keepFanMax === undefined ? fanIsMax : keepFanMax
    var items = [usr(["asusctl", "profile", "set", other]),
                 usr(["asusctl", "profile", "set", "-b", bat]),
                 usr(["asusctl", "profile", "set", "-a", cur]),
                 usr(["asusctl", "profile", "set", onBatteryNow ? bat : cur])]
    if (restoreMax && helperOk) items.push(hlp(["fan", "max"]))
    return items
  }
  function tdpDefault() {
    var cur = (activeP && onBatteryNow && activeP.platform === "Performance" && platform === "balanced")
      ? "Performance"
      : (platform === "performance" ? "Performance" : platform === "balanced" ? "Balanced" : "Quiet")
    act(tdpHandBack(cur, fanIsMax))
    setPref("tdp.active", false)
  }

  function confirmSave(rawName) {
    var name = Profiles.cleanName(rawName)
    if (name === "") return
    var next = Profiles.upsert(customProfiles, name, {
      fan: fanIsMax ? "max" : "auto",
      boost: boostState === 1,
      cap: capKhz,
      platform: platform === "quiet" ? "Quiet" : platform === "performance" ? "Performance" : "Balanced",
      refresh: monHz,
      kbd: kbdLevel >= 0 ? kbdName : "",
      brightness: blPct,
      epp: epp
    })
    var targetId = "c:" + name
    var saved = false
    for (var i = 0; i < next.length; i++) if (next[i].id === targetId) { saved = true; break }
    if (!saved) {
      message = strings.t("profile.limit")
      return
    }
    message = ""
    customProfiles = next
    lastProfilesText = Profiles.serializeCustom(next)
    writeProfiles()
    activeProfile = targetId
    saving = false
    saveState()
  }

  function deleteProfile(id) {
    customProfiles = Profiles.remove(customProfiles, id)
    lastProfilesText = Profiles.serializeCustom(customProfiles)
    writeProfiles()
    if (activeProfile === id) { activeProfile = ""; saveState() }
    confirmDeleteId = ""
  }

  // ---- Persistence --------------------------------------------------------
  property string pendingProfiles: ""
  property string pendingState: ""

  function startWrite(proc, path, text) {
    proc.command = ["sh", "-c",
      'mkdir -p "$(dirname "$1")" && printf "%s" "$2" > "$1.tmp.$$" && mv -f "$1.tmp.$$" "$1"',
      "sh", path, text]
    proc.running = true
  }

  function writeProfiles() {
    lastLocalWriteMs = Date.now()
    var t = Profiles.serializeCustom(customProfiles)
    if (profilesProc.running) { pendingProfiles = t; return }
    startWrite(profilesProc, profilesPath, t)
  }

  function saveState() {
    if (!stateLoaded) return
    var t = Profiles.serializeState({
      active: activeProfile, autoCool: autoCool, autoEngaged: autoEngaged,
      autoSwitch: autoSwitch, boot: savedBoot, prefs: prefs
    })
    lastStateText = t
    lastLocalWriteMs = Date.now()
    if (stateProc.running) { pendingState = t; return }
    startWrite(stateProc, statePath, t)
  }

  // ---- Auto fan Max, auto profile switch ----------------------------------
  function isOwner() {
    if (!modelOk) return false
    var items = bar && typeof bar.moduleWidgets === "function" ? bar.moduleWidgets(moduleName) : [root]
    return !items || items.length === 0 || items[0] === root
  }

  function setAutoCool(on) {
    autoCool = on
    if (!on && autoEngaged) {
      autoEngaged = false
      act([hlp(["fan", "auto"])])
    }
    saveState()
  }

  function setAutoSwitch(on) { autoSwitch = on; saveState() }

  // Fan Max above autoOnC, back to Auto below autoOffC. It only releases a Max
  // it engaged itself, and it backs off after the user picks Auto by hand.
  function runAutoCool() {
    if (!autoCool || !helperOk || tempC < 0 || !isOwner()) return
    if (autoSuppressed && tempC <= autoOffC) autoSuppressed = false
    if (!autoEngaged && !autoSuppressed && tempC >= autoOnC && fanMode !== 0) {
      autoEngaged = true
      saveState()
      act([hlp(["fan", "max"])])
    } else if (autoEngaged && tempC <= autoOffC) {
      autoEngaged = false
      saveState()
      act([hlp(["fan", "auto"])])
    } else if (autoEngaged && fanMode === 2 && tempC > autoOffC && !busy) {
      act([hlp(["fan", "max"])])    // something reset the fan to Auto
    }
  }

  // Fan back to Auto after the chip stayed cool for a while, even when the user
  // set Max by hand. The wait stops it from bouncing between Max and Auto.
  property double coolSinceMs: 0
  readonly property int releaseHoldMs: 60000
  function runAutoRelease() {
    var rawLimit = Number(getPref("fan.release.c", 55))
    var limit = isFinite(rawLimit) ? Math.max(40, Math.min(80, rawLimit)) : 55
    if (!getPref("fan.release.on", true) || !helperOk || tempC < 0 || fanMode !== 0 || !isOwner() || tempC >= limit) {
      coolSinceMs = 0
      return
    }
    var now = Date.now()
    if (coolSinceMs === 0) { coolSinceMs = now; return }
    if (now - coolSinceMs < releaseHoldMs || busy) return
    coolSinceMs = 0
    autoEngaged = false
    saveState()
    act([hlp(["fan", "auto"])])
  }

  // Once per boot: sysfs settings are gone after a reboot, so apply the
  // profile that was active. Never Cool Down, and only from one bar instance.
  function maybeStartup() {
    if (startupDone || !stateLoaded || !helperChecked || bootId === "") return
    startupDone = true
    if (!isOwner() || savedBoot === bootId) return
    if (activeProfile !== "" && activeProfile !== "cooldown" && findProfile(activeProfile)) applyProfile(activeProfile)
    savedBoot = bootId
    saveState()
  }

  Connections {
    target: UPower
    function onOnBatteryChanged() { switchDebounce.restart() }
  }
  Timer {
    id: switchDebounce
    interval: 3000
    onTriggered: {
      if (root.autoSwitch && root.isOwner() && root.stateLoaded)
        root.applyProfile(UPower.onBattery ? root.chargerBatId : root.chargerAcId)
    }
  }

  // ---- Parsing ------------------------------------------------------------
  function pushHist(arr, v) {
    var out = arr.concat([v])
    return out.length > historyLen ? out.slice(out.length - historyLen) : out
  }

  function parse(raw) {
    var lines = String(raw || "").split("\n")
    var full = false
    var profilesText = ""
    var stateText = ""
    var rates = []
    var gotUsbc = false
    var gotAls = false
    var alsRaw = ""
    var alsScale = "1"
    var alsOffset = "0"
    for (var i = 0; i < lines.length; i++) {
      var line = lines[i]
      var eq = line.indexOf("=")
      if (eq < 0) continue
      var k = line.substring(0, eq)
      var v = line.substring(eq + 1).trim()
      var n = parseInt(v, 10)
      switch (k) {
      case "model_ok": modelOk = n === 1; break
      case "temp": if (!isNaN(n)) tempC = Math.round(n / 1000); break
      case "gpu_temp": if (!isNaN(n)) gpuTempC = Math.round(n / 1000); break
      case "nvme_temp": if (!isNaN(n)) nvmeTempC = Math.round(n / 1000); break
      case "fan_rpm": if (!isNaN(n)) fanRpm = n; break
      case "fan_mode": if (!isNaN(n)) fanMode = n; break
      case "ppt_uw": socW = isNaN(n) ? -1 : n / 1000000; break
      case "boost": if (!isNaN(n)) boostState = n; break
      case "maxfreq": if (!isNaN(n)) maxFreqKhz = n; break
      case "cpumax": if (!isNaN(n)) cpuMaxKhz = n; break
      case "curfreq": if (!isNaN(n)) curFreqKhz = n; break
      case "nominal_mhz": if (!isNaN(n)) nominalMhz = n; break
      case "epp": epp = /^[a-z_]{1,24}$/.test(v) ? v : ""; break
      case "epp_avail":
        eppAvail = v.split(/\s+/).filter(function(x) {
          return x === "power" || x === "balance_power" || x === "balance_performance" || x === "performance"
        })
        break
      case "helper_file": helperFile = n === 1; break
      case "full": full = n === 1; break
      case "bat_status": batStatus = v; break
      case "bat_capacity": if (!isNaN(n)) batPct = n; break
      case "bat_power_now": if (!isNaN(n)) batW = n / 1000000; break
      case "bat_energy_now": if (!isNaN(n)) batNowWh = n / 1000000; break
      case "bat_energy_full": if (!isNaN(n)) batFullWh = n / 1000000; break
      case "bat_energy_full_design": if (!isNaN(n)) batDesignWh = n / 1000000; break
      case "bat_charge_control_end_threshold": if (!isNaN(n)) batLimit = n; break
      case "ac_online": if (!isNaN(n)) acOnline = n; break
      case "usbc_online": if (n === 1) gotUsbc = true; break
      case "usbc_type":
        var tm = /\[([A-Za-z0-9_+-]{1,12})\]/.exec(v)
        usbcType = tm ? tm[1] : ""
        break
      case "usbc_voltage_uv": usbcVoltageV = isNaN(n) || n <= 0 ? -1 : n / 1000000; break
      case "usbc_current_ua": usbcCurrentA = isNaN(n) || n <= 0 ? -1 : n / 1000000; break
      case "platform": platform = v; break
      case "kbd": if (!isNaN(n)) kbdLevel = n; break
      case "kbd_max": if (!isNaN(n)) kbdMax = n; break
      case "bl": if (!isNaN(n)) blRaw = n; break
      case "bl_max": if (!isNaN(n)) blMax = n; break
      case "als_raw": alsRaw = v; gotAls = true; break
      case "als_scale": alsScale = v; break
      case "als_offset": alsOffset = v; break
      case "anim_off": if (n === 0 || n === 1) animOff = n; break
      case "mon_name": monName = /^[A-Za-z0-9_-]{1,20}$/.test(v) ? v : ""; break
      case "mon_res": monRes = /^[0-9]{3,5}x[0-9]{3,5}$/.test(v) ? v : ""; break
      case "mon_hz": if (!isNaN(n)) monHz = n; break
      case "mon_rates":
        rates = v.split(",").map(function(s) { return parseInt(s, 10) }).filter(function(x) { return !isNaN(x) })
        monRates = rates
        break
      case "profiles_json": profilesText = v; break
      case "state_json": stateText = v; break
      case "boot_id": bootId = v; break
      }
    }
    usbcOnline = gotUsbc
    if (!gotUsbc) { usbcType = ""; usbcVoltageV = -1; usbcCurrentA = -1 }
    if (gotAls) alsLux = Ambient.luxFrom(alsRaw, alsScale, alsOffset)

    if (batStatus === "Discharging" && batW > 0) {
      var buf = drawBuf.concat([batW])
      drawBuf = buf.length > 30 ? buf.slice(buf.length - 30) : buf
    } else if (drawBuf.length > 0) {
      drawBuf = []
    }

    if (popupOpen) {
      if (tempC >= 0) tempHist = pushHist(tempHist, tempC)
      var w = batStatus === "Discharging" && batW >= 0 ? batW : socW
      if (w >= 0) wattHist = pushHist(wattHist, w)
    }

    if (full) {
      // Adopt the files only when they changed, and never while a local write
      // is in flight, so a stale read cannot undo what the user just saved.
      var guard = stateLoaded && (Date.now() - lastLocalWriteMs < staleGuardMs)
      if (!guard && profilesText !== lastProfilesText && !profilesProc.running && pendingProfiles === "") {
        lastProfilesText = profilesText
        customProfiles = Profiles.parseCustom(profilesText)
      }
      if (!guard && stateText !== lastStateText && !stateProc.running && pendingState === "") {
        lastStateText = stateText
        var s = Profiles.parseState(stateText)
        activeProfile = s.active
        autoCool = s.autoCool
        autoEngaged = s.autoEngaged
        autoSwitch = s.autoSwitch
        savedBoot = s.boot
        prefs = s.prefs
      }
      if (!guard) stateLoaded = true
    }
    runAutoCool()
    runAutoRelease()
    maybeStartup()
    stateRead()
  }

  // ---- Processes ----------------------------------------------------------
  property bool readPending: false
  property bool readPendingFull: false

  Process {
    id: readProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.parse(text)
    }
    onExited: {
      if (root.readPending) {
        var wantFull = root.readPendingFull
        root.readPending = false
        root.readPendingFull = false
        Qt.callLater(function() { root.readNow(wantFull) })
      }
    }
  }

  Process {
    id: checkProc
    command: ["sudo", "-n", root.helper, "version"]
    stdout: StdioCollector {
      id: checkOut
      waitForEnd: true
    }
    onExited: function(code) {
      root.helperOk = code === 0 && String(checkOut.text).trim() === String(root.helperVersion)
      root.helperChecked = true
      root.maybeStartup()
    }
  }

  Process {
    id: actionProc
    stderr: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var t = String(text || "").trim()
        if (t !== "") root.message = t.substring(0, 160)
      }
    }
    onExited: function(code) {
      var failedKind = root.currentKind
      root.currentKind = ""
      if (code !== 0) {
        // Only drop queued helper calls when a helper call failed (e.g. helper
        // missing); keep unrelated user commands queued by other controls.
        if (failedKind === "h") {
          root.queue = root.queue.filter(function(item) { return item.k !== "h" })
          // Do not guess: ask the helper again rather than assuming it vanished.
          if (!checkProc.running) checkProc.running = true
        }
      }
      root.readNow()
      Qt.callLater(root.pump)
    }
  }

  Process {
    id: profilesProc
    onExited: {
      if (root.pendingProfiles !== "") {
        var t = root.pendingProfiles
        root.pendingProfiles = ""
        root.startWrite(profilesProc, root.profilesPath, t)
      }
    }
  }

  Process {
    id: stateProc
    onExited: {
      if (root.pendingState !== "") {
        var t = root.pendingState
        root.pendingState = ""
        root.startWrite(stateProc, root.statePath, t)
      }
    }
  }

  Process { id: copyProc }

  // Heavy apps: measured only while the Apps tab is showing, so the list costs
  // nothing the rest of the time.
  Process {
    id: procProc
    command: ["python3", "-I", root.pluginDir + "/scripts/top-procs", "7"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.parseProcs(text)
    }
  }
  Process {
    id: killProc
    onExited: { root.killConfirm = ""; if (!procProc.running) procProc.running = true }
  }
  Timer {
    interval: 3000
    running: root.popupOpen && root.tab === "apps"
    repeat: true
    triggeredOnStart: true
    onTriggered: if (!procProc.running) procProc.running = true
  }

  function parseProcs(raw) {
    var d
    try { d = JSON.parse(String(raw || "")) } catch (e) { return }
    if (!d || !Array.isArray(d.rows)) return
    var out = []
    for (var i = 0; i < d.rows.length && out.length < 10; i++) {
      var r = d.rows[i] || {}
      var name = String(r.name === undefined ? "" : r.name).replace(/[\u0000-\u001f\u007f]/g, " ").trim().substring(0, 28)
      if (name === "") continue
      var pids = []
      if (r.killable === true && Array.isArray(r.pids)) {
        for (var k = 0; k < r.pids.length && pids.length < 200; k++) {
          var pid = parseInt(r.pids[k], 10)
          if (!isNaN(pid) && pid > 1) pids.push(pid)
        }
      }
      out.push({
        name: name,
        cpu: Math.max(0, Math.min(10000, Number(r.cpu) || 0)),
        share: Math.max(0, Math.min(1, Number(r.share) || 0)),
        rssMb: Math.max(0, parseInt(r.rssMb, 10) || 0),
        count: Math.max(1, parseInt(r.count, 10) || 1),
        killable: pids.length > 0,
        pids: pids
      })
    }
    procWarm = d.warm === true
    procRows = out
  }

  // SIGTERM asks the app to close. SIGKILL ends it at once and can lose unsaved work.
  function stopApp(row, force) {
    if (!row || !row.killable || row.pids.length === 0) return
    killProc.command = ["kill", force ? "-KILL" : "-TERM"].concat(row.pids.map(function(p) { return String(p) }))
    killProc.running = true
  }

  function fmtMem(mb) { return mb >= 1024 ? (Math.round(mb / 102.4) / 10).toFixed(1) + " GB" : mb + " MB" }

  function readNow(forceFull) {
    var wantFull = forceFull === true || popupOpen || !stateLoaded
    if (readProc.running) {
      readPending = true
      if (wantFull) readPendingFull = true
      return
    }
    readProc.command = [readScript, wantFull ? "full" : "lite"]
    readProc.running = true
  }

  function recheckHelper() {
    if (!checkProc.running) checkProc.running = true
  }

  onTabChanged: if (typeof scroller !== "undefined" && scroller) scroller.contentY = 0
  onPopupOpenChanged: {
    if (popupOpen) {
      if (typeof scroller !== "undefined" && scroller) scroller.contentY = 0
      readNow(true)
      if (!helperOk) recheckHelper()
    }
  }

  Timer {
    interval: root.popupOpen ? 2000 : ((root.autoCool || ambientEngine.enabled) ? 5000 : 15000)
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: {
      root.readNow()
      // First look, and again whenever the helper file appears after install.
      if (!root.helperChecked || (!root.helperOk && root.helperFile)) root.recheckHelper()
    }
  }

  // ---- Small building blocks ----------------------------------------------
  component Label: Text {
    textFormat: Text.PlainText
    color: Commons.Color.popups.text
    font.family: Style.font.family
    font.pixelSize: Style.font.body
    wrapMode: Text.WordWrap
  }

  component Hint: Label {
    color: Qt.darker(Commons.Color.popups.text, 1.5)
    font.pixelSize: Style.font.bodySmall
  }

  // ---- Feature engines (no UI) ----------------------------------------------
  HistoryEngine { host: root }
  AlertsEngine { host: root }
  ThemeEngine { id: themeEngine; host: root }
  SleepEngine { id: sleepEngine; host: root }
  AmbientEngine { id: ambientEngine; host: root }
  KbdIdleEngine { id: kbdIdleEngine; host: root }

  // ---- Bar button ---------------------------------------------------------
  function barPressed(mouseButton) {
    if (mouseButton === Qt.RightButton) {
      if (helperOk) setFan(fanIsMax ? "auto" : "max")
      else popupOpen = true
    } else {
      popupOpen = !popupOpen
    }
  }

  // The temperature is its own text button and the fan stays a plain icon in
  // a normal icon slot. Putting the text inside the icon button pushed the
  // glyph against the next widget, because the icon button corrects the
  // glyph's position for the icon alone.
  Grid {
    id: barRow
    columns: root.vertical ? 1 : 3
    spacing: root.vertical ? 0 : -Style.space(3)

    WidgetButton {
      id: tempButton
      bar: root.bar
      visible: root.tempC >= 0
      text: root.tempC + "°" + (root.fanIsMax ? " MAX" : "")
      active: root.hot
      tooltipText: root.statusLine + "\n" + root.powerLine + "\n" + strings.t("tooltip.hint")
      onPressed: function(mouseButton) { root.barPressed(mouseButton) }
    }

    BarIconButton {
      id: button
      bar: root.bar
      text: "\u{F0210}"
      active: root.hot
      tooltipText: root.statusLine + "\n" + root.powerLine + "\n" + strings.t("tooltip.hint")
      onPressed: function(mouseButton) { root.barPressed(mouseButton) }
    }

    // Breathing room before the next bar widget (the keyboard layout label has
    // no left padding of its own).
    Item { visible: !root.vertical; width: Style.space(3); height: 1 }
  }

  // ---- Panel --------------------------------------------------------------
  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Style.space(400))
    contentHeight: popup.fittedContentHeight(column.implicitHeight)

    Flickable {
      id: scroller
      anchors.fill: parent
      contentWidth: width
      contentHeight: column.implicitHeight
      clip: true
      boundsBehavior: Flickable.StopAtBounds
      interactive: contentHeight > height

      Column {
        id: column
        width: scroller.width
        spacing: Style.space(7)

      // -- Hero: the numbers you came to look at ---------------------------
      PanelHero {
        foreground: root.fg
        title: root.fmtTemp(root.tempC)
        detail: root.heroWatts
        meta: strings.t("hero.meta").arg(root.fmtRpm(root.fanRpm)).arg(root.fmtGhz(root.curFreqKhz)).arg(root.platformLabel(root.platform))
        iconComponent: Component {
          Text {
            textFormat: Text.PlainText
            text: "\u{F0210}"
            color: root.hot ? Commons.Color.urgent : root.fg
            font.family: Style.font.family
            font.pixelSize: Style.font.display
          }
        }
      }

      // -- Charts ----------------------------------------------------------
      Row {
        width: parent.width
        spacing: Style.space(10)
        Column {
          width: (parent.width - parent.spacing) / 2
          spacing: Style.space(2)
          Hint { width: parent.width; text: strings.t("spark.temp") + "  " + root.fmtTemp(root.tempC); font.pixelSize: Style.font.caption }
          Sparkline {
            width: parent.width
            height: Style.space(30)
            values: root.tempHist
            lineColor: root.hot ? Commons.Color.urgent : Commons.Color.accent
            floorValue: 40
            minSpan: 50
          }
        }
        Column {
          width: (parent.width - parent.spacing) / 2
          spacing: Style.space(2)
          Hint { width: parent.width; text: strings.t("spark.watts") + "  " + root.fmtW(root.batStatus === "Discharging" && root.batW >= 0 ? root.batW : root.socW); font.pixelSize: Style.font.caption }
          Sparkline {
            width: parent.width
            height: Style.space(30)
            values: root.wattHist
            lineColor: Commons.Color.accent
            floorValue: 0
            minSpan: 30
          }
        }
      }
      Hint {
        width: parent.width
        visible: root.sensorLine !== ""
        text: root.sensorLine
        font.pixelSize: Style.font.caption
      }

      // -- Battery bar and the watt calculation ----------------------------
      Item {
        width: parent.width
        height: Style.space(8)
        Rectangle {
          anchors.fill: parent
          radius: height / 2
          color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.15)
        }
        Rectangle {
          width: parent.width * Math.max(0, Math.min(100, root.batPct)) / 100
          height: parent.height
          radius: height / 2
          color: Commons.Color.accent
        }
        Rectangle {
          visible: root.batLimit > 0 && root.batLimit < 100
          x: parent.width * root.batLimit / 100 - width / 2
          y: -Style.space(2)
          width: 2
          height: parent.height + Style.space(4)
          color: root.fg
        }
      }
      Hint {
        width: parent.width
        visible: root.batPct >= 0
        text: strings.t("battery.line")
          .arg(root.batPct)
          .arg((Math.round(root.batNowWh * 10) / 10).toFixed(1))
          .arg((Math.round(root.batFullWh * 10) / 10).toFixed(1))
          .arg(root.healthPct < 0 ? "—" : Math.round(root.healthPct))
      }
      Label { width: parent.width; text: root.powerLine }

      PanelSeparator { }

      // -- Not installed / outdated ----------------------------------------
      Column {
        width: parent.width
        spacing: Style.space(6)
        visible: root.helperChecked && !root.helperOk
        Label { width: parent.width; text: strings.t("setup.missing"); color: Commons.Color.urgent; font.bold: true }
        Hint { width: parent.width; text: strings.t("setup.run") }
        Label { width: parent.width; text: root.installCmd; font.family: "monospace"; font.pixelSize: Style.font.bodySmall }
        Row {
          spacing: Style.spacing.md
          Button {
            text: root.copied ? strings.t("setup.copied") : strings.t("setup.copy")
            bordered: true
            focusable: false
            onClicked: { copyProc.command = ["wl-copy", root.installCmd]; copyProc.running = true; root.copied = true }
          }
          Button {
            text: strings.t("setup.recheck")
            bordered: true
            focusable: false
            onClicked: { root.copied = false; root.recheckHelper() }
          }
        }
        PanelSeparator { }
      }

      // -- Profiles ----------------------------------------------------------
      PanelSectionHeader { text: strings.t("profile.title").toUpperCase() }
      Row {
        width: parent.width
        spacing: Style.space(6)
        Dropdown {
          id: profileDrop
          width: parent.width - saveBtn.width - delBtn.width - parent.spacing * 2
          showLabel: false
          options: root.profileOptions
          value: root.activeP ? root.activeProfile : ""
          onChanged: function(v) { if (v !== "") root.applyProfile(v) }
        }
        PanelActionButton {
          id: saveBtn
          anchors.verticalCenter: parent.verticalCenter
          iconText: "\u{F0193}"
          bordered: true
          tooltipText: strings.t("profile.save")
          onClicked: { root.saving = !root.saving; root.confirmDeleteId = ""; if (root.saving) { nameField.text = ""; nameField.forceActiveFocus() } }
        }
        PanelActionButton {
          id: delBtn
          anchors.verticalCenter: parent.verticalCenter
          iconText: "\u{F01B4}"
          bordered: true
          enabled: root.activeIsCustom
          opacity: enabled ? 1 : 0.4
          tooltipText: strings.t("profile.delete")
          onClicked: { root.saving = false; root.confirmDeleteId = root.activeProfile }
        }
      }
      Hint {
        width: parent.width
        text: root.modified ? strings.t("profile.modified") : root.profileHint(root.activeProfile)
        visible: text !== ""
        color: root.modified ? Commons.Color.accent : root.dim
      }
      Row {
        width: parent.width
        spacing: Style.space(6)
        visible: root.saving
        TextField {
          id: nameField
          width: parent.width - saveOk.width - saveCancel.width - parent.spacing * 2
          placeholderText: strings.t("profile.name")
          onAccepted: root.confirmSave(text)
        }
        Button { id: saveOk; text: strings.t("profile.save.button"); bordered: true; focusable: false; onClicked: root.confirmSave(nameField.text) }
        Button { id: saveCancel; text: strings.t("profile.cancel"); bordered: true; focusable: false; onClicked: root.saving = false }
      }
      Row {
        width: parent.width
        spacing: Style.space(6)
        visible: root.confirmDeleteId !== ""
        Label {
          anchors.verticalCenter: parent.verticalCenter
          width: parent.width - delYes.width - delNo.width - parent.spacing * 2
          text: strings.t("profile.confirm").arg(root.activeP ? root.activeP.name : "")
          elide: Text.ElideRight
          wrapMode: Text.NoWrap
        }
        Button { id: delYes; text: strings.t("profile.yes"); bordered: true; focusable: false; onClicked: root.deleteProfile(root.confirmDeleteId) }
        Button { id: delNo; text: strings.t("profile.cancel"); bordered: true; focusable: false; onClicked: root.confirmDeleteId = "" }
      }

      // Six tabs would not fit one row, so they sit in two rows of three.
      Column {
        width: parent.width
        spacing: Style.space(4)
        ButtonGroup {
          focusable: false
          options: [
            { value: "cooling", label: strings.t("tab.cooling") },
            { value: "power", label: strings.t("tab.power") },
            { value: "saving", label: strings.t("tab.saving") }
          ]
          value: ["cooling", "power", "saving"].indexOf(root.tab) >= 0 ? root.tab : ""
          onChanged: function(v) { root.tab = v }
        }
        ButtonGroup {
          focusable: false
          options: [
            { value: "display", label: strings.t("tab.display") },
            { value: "sleep", label: strings.t("tab.sleep") },
            { value: "apps", label: strings.t("tab.apps") },
            { value: "history", label: strings.t("tab.history") }
          ]
          value: ["display", "sleep", "apps", "history"].indexOf(root.tab) >= 0 ? root.tab : ""
          onChanged: function(v) { root.tab = v }
        }
      }

      // -- Cooling tab -----------------------------------------------------
      Column {
        width: parent.width
        spacing: Style.space(5)
        visible: root.tab === "cooling"
        enabled: root.helperOk
        opacity: root.helperOk ? 1 : 0.5

        PanelSectionHeader { text: strings.t("fan.title").toUpperCase() }
        PanelSlider {
          id: fanSlider
          width: parent.width
          bar: root.bar
          minimum: 0
          maximum: 3
          step: 1
          integer: true
          tickCount: 4
          value: root.fanLevel
          onReleased: function(v) { root.setFanLevel(v) }
        }
        Item {
          width: parent.width
          height: levelHints.implicitHeight
          Repeater {
            model: 4
            delegate: PHint {
              id: levelHint
              required property int index
              text: root.fanLevelNames[index]
              font.pixelSize: Style.font.caption
              font.bold: index === Math.round(fanSlider.liveValue)
              wrapMode: Text.NoWrap
              x: Math.max(0, Math.min(parent.width - implicitWidth, parent.width * index / 3 - implicitWidth / 2))
            }
          }
          PHint { id: levelHints; visible: false; text: "M"; font.pixelSize: Style.font.caption }
        }
        Hint { width: parent.width; text: strings.t("fan.slider.hint") }
        SwitchRow {
          width: parent.width
          label: strings.t("fan.autocool")
          description: strings.t("fan.autocool.desc").arg(root.autoOnC).arg(root.autoOffC)
          checked: root.autoCool
          onClicked: root.setAutoCool(!root.autoCool)
        }
        SwitchRow {
          width: parent.width
          label: strings.t("fan.release")
          description: strings.t("fan.release.desc").arg(root.getPref("fan.release.c", 55))
          checked: root.getPref("fan.release.on", true)
          onClicked: root.setPref("fan.release.on", !root.getPref("fan.release.on", true))
        }
        ButtonGroup {
          visible: root.getPref("fan.release.on", true)
          focusable: false
          options: [
            { value: "45", label: "45°" },
            { value: "50", label: "50°" },
            { value: "55", label: "55°" },
            { value: "60", label: "60°" },
            { value: "65", label: "65°" }
          ]
          value: String(root.getPref("fan.release.c", 55))
          onChanged: function(v) { root.setPref("fan.release.c", Number(v)) }
        }

        PanelSectionHeader { text: strings.t("cpu.title").toUpperCase() }
        SwitchRow {
          width: parent.width
          label: strings.t("cpu.boost")
          description: strings.t("cpu.boost.desc").arg(root.nominalMhz > 0 ? root.fmtGhz(root.nominalMhz * 1000) : "its base speed")
          checked: root.boostState === 1
          onClicked: root.setBoost(root.boostState !== 1)
        }
        Hint { width: parent.width; text: strings.t("cpu.maxspeed"); visible: root.boostState === 1 }
        ButtonGroup {
          visible: root.boostState === 1
          focusable: false
          readonly property var caps: [3500000, 3000000, 2500000, 2000000]
          options: {
            var list = [{ value: "0", label: strings.t("cpu.full") }]
            for (var i = 0; i < caps.length; i++) {
              if (root.cpuMaxKhz === 0 || caps[i] < root.cpuMaxKhz)
                list.push({ value: String(caps[i]), label: root.fmtGhz(caps[i]).replace(" GHz", "") })
            }
            return list
          }
          value: root.capKhz === 0 ? "0" : String(root.capKhz)
          onChanged: function(v) { var n = parseInt(v, 10); if (n !== root.capKhz) root.setMaxFreq(n) }
        }
        Hint {
          width: parent.width
          visible: root.boostState === 0
          text: strings.t("cpu.capnote").arg(root.nominalMhz > 0 ? root.fmtGhz(root.nominalMhz * 1000) : "its base speed")
        }
        Hint { width: parent.width; text: strings.t("cpu.epp"); visible: root.eppAvail.length > 0 }
        ButtonGroup {
          visible: root.eppAvail.length > 0
          focusable: false
          options: {
            var order = ["power", "balance_power", "balance_performance", "performance"]
            var list = []
            for (var i = 0; i < order.length; i++) {
              if (root.eppAvail.indexOf(order[i]) >= 0)
                list.push({ value: order[i], label: strings.t("cpu.epp." + order[i]) })
            }
            return list
          }
          value: root.epp
          onChanged: function(v) { if (v !== root.epp) root.setEpp(v) }
        }
        Hint { width: parent.width; visible: root.eppAvail.length > 0; text: strings.t("cpu.epp.hint") }
      }

      Column {
        width: parent.width
        spacing: Style.space(5)
        visible: root.tab === "cooling"
        AlertsPanel { host: root; width: parent.width }
      }

      // -- Power tab -------------------------------------------------------
      Column {
        width: parent.width
        spacing: Style.space(5)
        visible: root.tab === "power"

        PanelSectionHeader { text: strings.t("power.platform").toUpperCase() }
        ButtonGroup {
          focusable: false
          options: [
            { value: "quiet", label: strings.t("power.quiet") },
            { value: "balanced", label: strings.t("power.balanced") },
            { value: "performance", label: strings.t("power.performance") }
          ]
          value: root.platform
          onChanged: function(v) {
            if (v !== root.platform) root.setPlatform(v === "quiet" ? "Quiet" : v === "performance" ? "Performance" : "Balanced")
          }
        }
        Hint { width: parent.width; text: strings.t("power.platform.hint") }
        SwitchRow {
          width: parent.width
          label: strings.t("power.autoswitch")
          description: root.fmt(strings.t("power.autoswitch.desc.pair"), root.profileLabel(root.chargerBatId), root.profileLabel(root.chargerAcId))
          checked: root.autoSwitch
          onClicked: root.setAutoSwitch(!root.autoSwitch)
        }
        Row {
          width: parent.width
          spacing: Style.space(8)
          visible: root.autoSwitch
          Dropdown {
            id: batDrop
            width: (parent.width - parent.spacing) / 2
            label: strings.t("power.autoswitch.bat")
            options: root.chargerProfileOptions
            value: root.chargerBatId
            onChanged: function(v) { if (v !== "") root.setPref("charger.bat", v) }
          }
          Dropdown {
            id: acDrop
            width: (parent.width - parent.spacing) / 2
            label: strings.t("power.autoswitch.ac")
            options: root.chargerProfileOptions
            value: root.chargerAcId
            onChanged: function(v) { if (v !== "") root.setPref("charger.ac", v) }
          }
        }

        PanelSectionHeader { text: strings.t("power.limit").toUpperCase() }
        Row {
          width: parent.width
          spacing: Style.space(10)
          PanelSlider {
            id: limitSlider
            width: parent.width - limitText.width - parent.spacing
            anchors.verticalCenter: parent.verticalCenter
            bar: root.bar
            minimum: 20
            maximum: 100
            step: 5
            integer: true
            value: root.batLimit > 0 ? root.batLimit : 100
            onReleased: function(v) { root.setLimit(v) }
          }
          Label {
            id: limitText
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(44)
            horizontalAlignment: Text.AlignRight
            text: Math.round(limitSlider.liveValue) + "%"
            font.bold: true
          }
        }
        ButtonGroup {
          focusable: false
          options: [
            { value: "60", label: "60%" },
            { value: "80", label: "80%" },
            { value: "100", label: "100%" }
          ]
          value: String(root.batLimit)
          onChanged: function(v) { root.setLimit(parseInt(v, 10)) }
        }
        Button {
          text: strings.t("power.oneshot")
          bordered: true
          focusable: false
          visible: root.batLimit > 0 && root.batLimit < 100
          onClicked: root.setOneshot()
        }
        Hint {
          width: parent.width
          visible: root.batLimit > 0 && root.batLimit < 100
          text: strings.t("power.oneshot.hint")
        }
        Hint { width: parent.width; text: strings.t("power.limit.hint") }

        RadiosPanel { host: root; width: parent.width }
      }

      // -- Display tab -----------------------------------------------------
      Column {
        width: parent.width
        spacing: Style.space(5)
        visible: root.tab === "display"

        PanelSectionHeader { text: strings.t("display.refresh").toUpperCase() }
        ButtonGroup {
          focusable: false
          options: {
            var list = []
            for (var i = root.monRates.length - 1; i >= 0; i--)
              list.push({ value: String(root.monRates[i]), label: root.monRates[i] + " Hz" })
            return list
          }
          value: String(root.monHz)
          onChanged: function(v) { var hz = parseInt(v, 10); if (hz !== root.monHz) root.setRefresh(hz) }
        }
        Hint { width: parent.width; text: strings.t("display.refresh.hint") }

        PanelSectionHeader { text: strings.t("display.brightness").toUpperCase() }
        Row {
          width: parent.width
          spacing: Style.space(10)
          PanelSlider {
            id: brightSlider
            width: parent.width - brightText.width - parent.spacing
            anchors.verticalCenter: parent.verticalCenter
            bar: root.bar
            minimum: 5
            maximum: 100
            step: 1
            integer: true
            value: root.blPct >= 0 ? root.blPct : 50
            onReleased: function(v) { root.setBrightness(v) }
          }
          Label {
            id: brightText
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(44)
            horizontalAlignment: Text.AlignRight
            text: Math.round(brightSlider.liveValue) + "%"
            font.bold: true
          }
        }
        SwitchRow {
          width: parent.width
          visible: root.alsLux >= 0
          label: strings.t("display.als")
          description: ambientEngine.enabled && ambientEngine.paused
            ? strings.t("display.als.paused").arg(Ambient.formatLux(root.alsLux))
            : strings.t("display.als.desc").arg(Ambient.formatLux(root.alsLux))
          checked: ambientEngine.enabled
          onClicked: root.setPref("als.auto", !ambientEngine.enabled)
        }
        Button {
          text: strings.t("display.als.resume")
          bordered: true
          focusable: false
          visible: root.alsLux >= 0 && ambientEngine.enabled && ambientEngine.paused
          onClicked: { ambientEngine.reset(); ambientEngine.evaluate() }
        }

        PanelSectionHeader { text: strings.t("display.keyboard").toUpperCase() }
        ButtonGroup {
          focusable: false
          options: [
            { value: "off", label: strings.t("kbd.off") },
            { value: "low", label: strings.t("kbd.low") },
            { value: "med", label: strings.t("kbd.med") },
            { value: "high", label: strings.t("kbd.high") }
          ]
          value: root.kbdLevel >= 0 ? root.kbdName : ""
          onChanged: function(v) { if (v !== root.kbdName) root.setKbd(v) }
        }
        SwitchRow {
          width: parent.width
          label: strings.t("display.kbd.idle")
          description: strings.t("display.kbd.idle.desc").arg(kbdIdleEngine.timeoutSec)
          checked: kbdIdleEngine.enabledOn
          onClicked: root.setPref("kbd.idle.on", !kbdIdleEngine.enabledOn)
        }
        ButtonGroup {
          visible: kbdIdleEngine.enabledOn
          focusable: false
          options: [
            { value: "15", label: "15 s" },
            { value: "30", label: "30 s" },
            { value: "60", label: "60 s" },
            { value: "120", label: "120 s" }
          ]
          value: String(kbdIdleEngine.timeoutSec)
          onChanged: function(v) { root.setPref("kbd.idle.sec", parseInt(v, 10)) }
        }

        SwitchRow {
          width: parent.width
          visible: root.animOff >= 0
          label: strings.t("display.animations")
          description: strings.t("display.animations.desc")
          checked: root.animOff === 0
          onClicked: root.setAnimations(root.animOff === 1)
        }

        ThemePanel { host: root; engine: themeEngine; width: parent.width }
      }

      // -- Saving tab ------------------------------------------------------
      Column {
        width: parent.width
        spacing: Style.space(8)
        visible: root.tab === "saving"
        TweaksPanel { id: tweaks; host: root; width: parent.width }
      }

      // -- Apps tab --------------------------------------------------------
      Column {
        width: parent.width
        spacing: Style.space(6)
        visible: root.tab === "apps"

        Hint { width: parent.width; text: root.procWarm ? strings.t("apps.hint") : strings.t("apps.measuring") }

        Repeater {
          model: root.tab === "apps" ? root.procRows : []
          delegate: Column {
            id: appRow
            required property var modelData
            width: parent ? parent.width : 0
            spacing: Style.space(3)

            Item {
              width: parent.width
              height: Math.max(nameCol.implicitHeight, quitBtn.implicitHeight)
              Column {
                id: nameCol
                anchors.left: parent.left
                anchors.right: quitBtn.left
                anchors.rightMargin: Style.space(8)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(1)
                Label { width: parent.width; text: appRow.modelData.name; font.bold: true; wrapMode: Text.NoWrap; elide: Text.ElideRight }
                Hint {
                  width: parent.width
                  wrapMode: Text.NoWrap
                  elide: Text.ElideRight
                  font.pixelSize: Style.font.caption
                  text: strings.t("apps.detail")
                    .arg(Math.round(appRow.modelData.cpu))
                    .arg(root.fmtMem(appRow.modelData.rssMb))
                    .arg(root.socW >= 0 ? root.fmtW(root.socW * appRow.modelData.share) : "—")
                    + (appRow.modelData.count > 1 ? "  ·  " + strings.t("apps.count").arg(appRow.modelData.count) : "")
                }
              }
              PanelActionButton {
                id: quitBtn
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                visible: appRow.modelData.killable
                iconText: "\u{F0156}"
                bordered: true
                tooltipText: strings.t("apps.quit")
                onClicked: root.killConfirm = (root.killConfirm === appRow.modelData.name ? "" : appRow.modelData.name)
              }
            }

            // Share of the busy CPU time: the bar is what each app is costing.
            Rectangle {
              width: parent.width
              height: Style.space(3)
              radius: height / 2
              color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.12)
              Rectangle {
                width: parent.width * appRow.modelData.share
                height: parent.height
                radius: height / 2
                color: appRow.modelData.share > 0.4 ? Commons.Color.urgent : Commons.Color.accent
              }
            }

            Row {
              width: parent.width
              spacing: Style.space(6)
              visible: root.killConfirm === appRow.modelData.name && appRow.modelData.killable
              Label {
                anchors.verticalCenter: parent.verticalCenter
                width: parent.width - termBtn.width - forceBtn.width - cancelBtn.width - parent.spacing * 3
                text: root.fmt(strings.t("apps.confirm"), appRow.modelData.name, appRow.modelData.count)
                wrapMode: Text.NoWrap
                elide: Text.ElideRight
              }
              Button { id: termBtn; text: strings.t("apps.term"); bordered: true; focusable: false; onClicked: root.stopApp(appRow.modelData, false) }
              Button { id: forceBtn; text: strings.t("apps.force"); bordered: true; focusable: false; onClicked: root.stopApp(appRow.modelData, true) }
              Button { id: cancelBtn; text: strings.t("profile.cancel"); bordered: true; focusable: false; onClicked: root.killConfirm = "" }
            }
          }
        }
      }

      // -- Sleep tab -------------------------------------------------------
      Column {
        width: parent.width
        spacing: Style.space(6)
        visible: root.tab === "sleep"
        SleepPanel { host: root; engine: sleepEngine; width: parent.width }
      }

      // -- History tab -----------------------------------------------------
      Column {
        width: parent.width
        spacing: Style.space(6)
        visible: root.tab === "history"
        HistoryPanel { host: root; width: parent.width }
      }

      PanelSeparator { }

      Hint { width: parent.width; text: strings.t("footer.reset") }
      Label {
        width: parent.width
        visible: root.message !== ""
        text: root.message
        color: Commons.Color.urgent
        font.pixelSize: Style.font.bodySmall
      }
      }
    }
  }
}
