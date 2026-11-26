#!/usr/bin/bash
# Tests helper/omarchy-cooldown-helper without root.
#
# The helper is copied to a temp dir and every `readonly NAME=/...` constant is
# rewritten to point into a fake /sys, /proc, /run and /usr/bin built in that
# temp dir. Nothing on the real machine is read or written. Run: ./test-helper.sh
set -uo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
src=$here/helper/omarchy-cooldown-helper
T=$(mktemp -d "${TMPDIR:-/tmp}/cooldown-helper-test.XXXXXX")
trap 'rm -rf "$T"' EXIT
F=$T/root
H=$T/helper

sed -E "s|^readonly ([A-Z_]+)=/|readonly \\1=$F/|" "$src" > "$H"
chmod 0755 "$H"
# Every root constant must now point into the fake tree.
if grep -E '^readonly [A-Z_]+=/' "$H" | grep -vq "=$F/"; then
  echo "FAIL: a root constant was not rewritten"; exit 1
fi

pass=0 fail=0
ok()   { pass=$((pass + 1)); }
bad()  { fail=$((fail + 1)); echo "FAIL: $*"; }
eq()   { if [[ $2 == "$3" ]]; then ok; else bad "$1: got '$2', want '$3'"; fi; }
val()  { local v=""; read -r v < "$1" 2>/dev/null; printf '%s' "$v"; }
# runs OK: the helper must exit 0
run()  { if "$H" "$@" >"$T/out" 2>"$T/err"; then ok; else bad "helper $* failed: $(<"$T/err")"; fi; }
# rej: the helper must exit non-zero
rej()  { if "$H" "$@" >"$T/out" 2>"$T/err"; then bad "helper $* was accepted"; else ok; fi; }
st()   { "$H" tune status 2>/dev/null | grep -x -- "$1" >/dev/null && ok || bad "status lacks '$1' (has: $("$H" tune status 2>&1 | tr '\n' ' '))"; }
saved() { grep -c -- "^$1=" "$F/run/omarchy-cooldown/tune.state" 2>/dev/null || true; }

PCI=$F/sys/bus/pci/devices
HDA=$F/sys/module/snd_hda_intel/parameters
ASPM=$F/sys/module/pcie_aspm/parameters/policy
NMI=$F/proc/sys/kernel/nmi_watchdog
WB=$F/proc/sys/vm/dirty_writeback_centisecs
GPU=$F/sys/bus/pci/drivers/amdgpu/0000:63:00.0/power_dpm_force_performance_level
CPU=$F/sys/devices/system/cpu/cpufreq
HW=$F/sys/class/hwmon/hwmon3
DMI=$F/sys/class/dmi/id/product_name
STATE=$F/run/omarchy-cooldown/tune.state

build() {
  rm -rf "$F"
  mkdir -p "$F/run" "$F/usr/bin" "$F/sys/class/net/wlan9/wireless" "$F/sys/class/net/eth0" \
    "$F/sys/class/net/lo" "${ASPM%/*}" "$HDA" "${NMI%/*}" "${WB%/*}" "${GPU%/*}" \
    "$F/sys/bus/pci/drivers/amdgpu/module" "$CPU/policy0" "$HW" "${DMI%/*}" "$T/var"
  echo "ASUS Zenbook 14 UM3406KA_UM3406KA" > "$DMI"
  echo "[default] performance powersave powersupersave" > "$ASPM"
  local d
  for d in 0000:00:00.0 0000:00:01.0 0000:01:00.0 0000:63:00.0; do mkdir -p "$PCI/$d/power"; done
  echo on > "$PCI/0000:00:00.0/power/control"
  echo auto > "$PCI/0000:00:01.0/power/control"
  echo on > "$PCI/0000:01:00.0/power/control"
  echo on > "$PCI/0000:63:00.0/power/control"
  echo 0 > "$HDA/power_save"; echo N > "$HDA/power_save_controller"
  echo 1 > "$NMI"; echo 500 > "$WB"; echo auto > "$GPU"
  echo 1 > "$CPU/boost"
  echo 400000 > "$CPU/policy0/cpuinfo_min_freq"; echo 5000000 > "$CPU/policy0/cpuinfo_max_freq"
  echo 5000000 > "$CPU/policy0/scaling_max_freq"
  echo "default performance balance_performance balance_power power" > "$CPU/policy0/energy_performance_available_preferences"
  echo "balance_performance" > "$CPU/policy0/energy_performance_preference"
  echo asus > "$HW/name"; echo 2 > "$HW/pwm1_enable"
  echo off > "$T/var/wifi"; : > "$T/var/iw.log"; : > "$T/var/ryzenadj.log"
  rm -f "$T/var/ryzen-broken"
  printf '25000\n30000\n28000\n' > "$T/var/ryzen"

  # Fake iw: keeps the power save state of wlan9 in a file.
  cat > "$F/usr/bin/iw" <<EOF
#!/usr/bin/bash
echo "\$*" >> "$T/var/iw.log"
[[ \$1 == dev && \$2 == wlan9 ]] || { echo "command failed: No such device (-19)" >&2; exit 237; }
case "\$3 \$4 \${5:-}" in
  "get power_save ") echo "Power save: \$(<"$T/var/wifi")" ;;
  "set power_save on"|"set power_save off") echo "\$5" > "$T/var/wifi" ;;
  *) exit 2 ;;
esac
EOF
  chmod 0755 "$F/usr/bin/iw"
}

# Fake ryzenadj: three limits in milliwatts in a file; -i prints the real table shape.
add_ryzenadj() {
  cat > "$F/usr/bin/ryzenadj" <<EOF
#!/usr/bin/bash
echo "\$*" >> "$T/var/ryzenadj.log"
f="$T/var/ryzen"
mapfile -t L < "\$f"
w() { printf '%d.%03d' \$((\$1 / 1000)) \$((\$1 % 1000)); }
if [[ \${1:-} == -i ]]; then
  [[ -e "$T/var/ryzen-broken" ]] && { echo "unsupported model"; exit 0; }
  echo "CPU Family: Krackan Point"
  echo "|        Name         |   Value   |     Parameter      |"
  echo "|---------------------|-----------|--------------------|"
  echo "| STAPM LIMIT         |    \$(w "\${L[0]}") | stapm-limit        |"
  echo "| STAPM VALUE         |     4.321 |                    |"
  echo "| PPT LIMIT FAST      |    \$(w "\${L[1]}") | fast-limit         |"
  echo "| PPT VALUE FAST      |     9.876 |                    |"
  echo "| PPT LIMIT SLOW      |    \$(w "\${L[2]}") | slow-limit         |"
  echo "| THM LIMIT CORE      |       nan | tctl-temp          |"
  exit 0
fi
for a in "\$@"; do
  case \$a in
    --stapm-limit=*) L[0]=\${a#*=} ;;
    --fast-limit=*)  L[1]=\${a#*=} ;;
    --slow-limit=*)  L[2]=\${a#*=} ;;
    *) exit 3 ;;
  esac
done
printf '%s\n' "\${L[@]}" > "\$f"
EOF
  chmod 0755 "$F/usr/bin/ryzenadj"
}

# ---- existing verbs still work ---------------------------------------------
build
eq "version" "$("$H" version)" 5
eq "check" "$("$H" check)" ok
# wrong laptop model: version still answers, everything else is refused
echo "ThinkPad X1 Carbon" > "$DMI"
eq "version on other model" "$("$H" version)" 5
rej check; rej fan max; rej boost off; rej tune status
echo "ASUS Zenbook 14 UM3406KA_UM3406KA" > "$DMI"
run fan max;            eq "fan max" "$(val "$HW/pwm1_enable")" 0
run fan auto;           eq "fan auto" "$(val "$HW/pwm1_enable")" 2
run boost off;          eq "boost off" "$(val "$CPU/boost")" 0
run maxfreq 3000000;    eq "maxfreq" "$(val "$CPU/policy0/scaling_max_freq")" 3000000
run maxfreq reset;      eq "maxfreq reset" "$(val "$CPU/policy0/scaling_max_freq")" 5000000
run epp power;          eq "epp power" "$(val "$CPU/policy0/energy_performance_preference")" power
run epp balance_power;  eq "epp balance_power" "$(val "$CPU/policy0/energy_performance_preference")" balance_power
rej epp bogus; rej epp; rej epp power extra; rej epp "power;id"
run apply max on 2500000
eq "apply fan" "$(val "$HW/pwm1_enable")" 0
eq "apply boost" "$(val "$CPU/boost")" 1
eq "apply maxfreq" "$(val "$CPU/policy0/scaling_max_freq")" 2500000
eq "apply 4-arg leaves epp" "$(val "$CPU/policy0/energy_performance_preference")" balance_power
run apply auto on 3000000 performance
eq "apply 5-arg sets epp" "$(val "$CPU/policy0/energy_performance_preference")" performance
rej apply auto on 3000000 bogus; rej apply auto on 3000000 power extra
rej fan loud; rej boost maybe; rej maxfreq 100; rej apply max on; rej nosuchverb; rej
[[ -e $F/run/omarchy-cooldown ]] && bad "old verbs created the state dir" || ok

# ---- status before anything -------------------------------------------------
for k in wifi aspm pci audio nmi writeback gpu; do st "tune_$k=0"; st "own_$k=0"; done
st "tdp_available=0"; st "tdp_current=-"; st "tdp_set=-"
[[ -e $F/run/omarchy-cooldown ]] && bad "status created the state dir" || ok

# ---- each knob: on, on again, off -------------------------------------------
# wifi
run tune wifi on;  eq "wifi on" "$(val "$T/var/wifi")" on
eq "state dir mode" "$(stat -c %a "$F/run/omarchy-cooldown")" 700
eq "state file mode" "$(stat -c %a "$STATE")" 600
eq "no temp file left" "$(find "$F/run/omarchy-cooldown" -name '*.tmp.*' | wc -l)" 0
st "tune_wifi=1"; st "own_wifi=1"
run tune wifi on;  eq "wifi saved once" "$(saved wifi)" 1
eq "wifi saved iface" "$(grep '^wifi=' "$STATE")" "wifi=wlan9"
run tune wifi off; eq "wifi off" "$(val "$T/var/wifi")" off
eq "wifi state cleared" "$(saved wifi)" 0
grep -qv '^dev wlan9 ' "$T/var/iw.log" && bad "iw was called with another interface" || ok

# aspm
run tune aspm on;  eq "aspm on" "$(val "$ASPM")" powersave
run tune aspm on;  eq "aspm keeps original" "$(grep '^aspm=' "$STATE")" "aspm=default"
st "tune_aspm=1"
run tune aspm off; eq "aspm off" "$(val "$ASPM")" default
echo "default performance [powersupersave]" > "$ASPM"
run tune aspm on;  eq "aspm leaves powersupersave" "$(val "$ASPM")" "default performance [powersupersave]"
eq "aspm saves nothing when already saving" "$(saved aspm)" 0
run tune aspm off; eq "aspm off with nothing saved" "$(val "$ASPM")" "default performance [powersupersave]"
echo "[performance] default powersave" > "$ASPM"
run tune aspm on; run tune aspm off; eq "aspm restores performance" "$(val "$ASPM")" performance
grep -rq powersupersave "$H" && grep -q 'wr "$ASPM_POLICY" powersupersave' "$H" && bad "helper writes powersupersave" || ok
echo "[default] performance powersave powersupersave" > "$ASPM"

# pci
run tune pci on
eq "pci 00.0" "$(val "$PCI/0000:00:00.0/power/control")" auto
eq "pci 01.0 untouched" "$(val "$PCI/0000:00:01.0/power/control")" auto
eq "pci saved list" "$(grep '^pci=' "$STATE")" "pci=0000:00:00.0,0000:01:00.0,0000:63:00.0"
st "tune_pci=1"
run tune pci on;   eq "pci list unchanged" "$(grep '^pci=' "$STATE")" "pci=0000:00:00.0,0000:01:00.0,0000:63:00.0"
run tune pci off
eq "pci 00.0 restored" "$(val "$PCI/0000:00:00.0/power/control")" on
eq "pci 01:00.0 restored" "$(val "$PCI/0000:01:00.0/power/control")" on
eq "pci 01.0 stays auto" "$(val "$PCI/0000:00:01.0/power/control")" auto
eq "pci state cleared" "$(saved pci)" 0

# audio
run tune audio on
eq "audio power_save" "$(val "$HDA/power_save")" 1
eq "audio controller" "$(val "$HDA/power_save_controller")" Y
run tune audio on; st "tune_audio=1"; st "own_audio=1"
run tune audio off
eq "audio power_save restored" "$(val "$HDA/power_save")" 0
eq "audio controller restored" "$(val "$HDA/power_save_controller")" N
echo 10 > "$HDA/power_save"; echo Y > "$HDA/power_save_controller"
run tune audio on;  eq "audio keeps an existing timeout" "$(val "$HDA/power_save")" 10
run tune audio off; eq "audio off leaves system value" "$(val "$HDA/power_save")" 10
echo 0 > "$HDA/power_save"; echo N > "$HDA/power_save_controller"

# nmi
run tune nmi on;  eq "nmi on" "$(val "$NMI")" 0
run tune nmi on;  st "tune_nmi=1"
run tune nmi off; eq "nmi off" "$(val "$NMI")" 1

# writeback
run tune writeback on;  eq "writeback on" "$(val "$WB")" 1500
run tune writeback on;  eq "writeback keeps original" "$(grep '^writeback=' "$STATE")" "writeback=500"
run tune writeback off; eq "writeback off" "$(val "$WB")" 500

# gpu
run tune gpu on;  eq "gpu on" "$(val "$GPU")" low
run tune gpu on;  eq "gpu keeps original" "$(grep '^gpu=' "$STATE")" "gpu=auto"
st "tune_gpu=1"
run tune gpu off; eq "gpu off" "$(val "$GPU")" auto
eq "state file empty after all restores" "$(grep -c . "$STATE" || true)" 0

# ---- tune all ----------------------------------------------------------------
run tune all on
eq "all wifi" "$(val "$T/var/wifi")" on
eq "all aspm" "$(val "$ASPM")" powersave
eq "all pci" "$(val "$PCI/0000:01:00.0/power/control")" auto
eq "all audio" "$(val "$HDA/power_save")" 1
eq "all nmi" "$(val "$NMI")" 0
eq "all writeback" "$(val "$WB")" 1500
eq "all leaves gpu" "$(val "$GPU")" auto
run tune all on
eq "all twice keeps originals" "$(sort "$STATE" | tr '\n' ' ')" "aspm=default audio_ctl=N audio_ps=0 nmi=1 pci=0000:00:00.0,0000:01:00.0,0000:63:00.0 wifi=wlan9 writeback=500 "
run tune all off
eq "all off wifi" "$(val "$T/var/wifi")" off
eq "all off aspm" "$(val "$ASPM")" default
eq "all off pci" "$(val "$PCI/0000:01:00.0/power/control")" on
eq "all off audio" "$(val "$HDA/power_save")$(val "$HDA/power_save_controller")" 0N
eq "all off nmi" "$(val "$NMI")" 1
eq "all off writeback" "$(val "$WB")" 500

# all continues past unsupported knobs
rm -f "$NMI" "$HDA/power_save" "$HDA/power_save_controller"; rm -rf "$F/sys/class/net/wlan9"
st "tune_nmi=na"; st "tune_audio=na"; st "tune_wifi=na"
rej tune nmi on; rej tune audio on; rej tune wifi on
run tune all on
eq "all partial aspm" "$(val "$ASPM")" powersave
eq "all partial writeback" "$(val "$WB")" 1500
run tune all off
eq "all partial restore" "$(val "$ASPM")$(val "$WB")" default500
# nothing supported at all: all must fail
rm -f "$ASPM" "$WB"; rm -rf "$PCI"
rej tune all on
rm -rf "$F/sys/bus/pci/drivers/amdgpu"; st "tune_gpu=na"; rej tune gpu on

# ---- bad arguments -----------------------------------------------------------
build
rej tune bogus on; rej tune wifi maybe; rej tune wifi; rej tune; rej tune wifi on extra
rej tune status extra; rej tune all maybe; rej tune ALL on; rej tune "wifi on"; rej tune '*' on
rej tune ../wifi on; rej tune wifi 'on;id'; rej tune status_x on; rej tune file on; rej tune one on
rej tune wifi_ on; rej tune "" on; rej tune -h on
eq "bad arguments changed nothing" "$(val "$T/var/wifi")$(val "$ASPM")$(val "$NMI")" "off[default] performance powersave powersupersave1"
[[ -e $STATE ]] && bad "bad arguments created state" || ok

# ---- a hostile state file is not trusted -------------------------------------
mkdir -m 0700 "$F/run/omarchy-cooldown"
cat > "$STATE" <<EOF
aspm=powersupersave
pci=../../../../etc/passwd
pci=0000:00:00.0;touch $T/var/pwned
wifi=\$(touch $T/var/pwned)
gpu=\`touch $T/var/pwned\`
nmi=7
writeback=abc
evil=1
touch $T/var/pwned
audio_ps=0
EOF
st "own_aspm=0"; st "own_pci=0"; st "own_wifi=0"; st "own_gpu=0"; st "own_nmi=0"; st "own_writeback=0"; st "own_audio=1"
run tune all off
[[ -e $T/var/pwned ]] && bad "state file content was executed" || ok
eq "hostile aspm ignored" "$(val "$ASPM")" "[default] performance powersave powersupersave"
eq "hostile lines dropped on rewrite" "$(grep -c . "$STATE" || true)" 0
# a symlinked state dir is refused
rm -rf "$F/run/omarchy-cooldown"; mkdir "$T/var/elsewhere"; ln -s "$T/var/elsewhere" "$F/run/omarchy-cooldown"
rej tune nmi on; eq "symlinked dir: nothing changed" "$(val "$NMI")" 1
rm -f "$F/run/omarchy-cooldown"
# a symlinked state file is not read
mkdir -m 0700 "$F/run/omarchy-cooldown"; echo "nmi=1" > "$T/var/other.state"; ln -s "$T/var/other.state" "$STATE"
st "own_nmi=0"
rm -rf "$F/run/omarchy-cooldown"

# ---- tdp ---------------------------------------------------------------------
rej tdp set 15                     # no ryzenadj yet
grep -q "not installed" "$T/err" && ok || bad "tdp without ryzenadj: unclear message: $(<"$T/err")"
rej tdp reset
: > "$F/usr/bin/ryzenadj"; chmod 0644 "$F/usr/bin/ryzenadj"
rej tdp set 15; st "tdp_available=0"   # present but not executable
add_ryzenadj
st "tdp_available=1"; st "tdp_current=25"; st "tdp_set=-"; st "tdp_restore=-"
rej tdp set 5; rej tdp set 99; rej tdp set '10;id'; rej tdp set 7; rej tdp set 29; rej tdp set 15 extra
rej tdp set; rej tdp; rej tdp reset extra; rej tdp set -15; rej tdp set 15.5; rej tdp set 15W
rej tdp set ' 15'; rej tdp set 0x10; rej tdp set 015x; rej tdp bogus 15; rej tdp set '$(id)'
eq "bad tdp arguments changed nothing" "$(tr '\n' ' ' < "$T/var/ryzen")" "25000 30000 28000 "
grep -qv '^-i$' "$T/var/ryzenadj.log" && bad "ryzenadj ran with a rejected value" || ok
run tdp reset                      # nothing saved: no-op
run tdp set 15
eq "tdp set 15" "$(tr '\n' ' ' < "$T/var/ryzen")" "15000 15000 15000 "
eq "tdp saved originals" "$(grep '^tdp_' "$STATE" | sort | tr '\n' ' ')" "tdp_fast=30000 tdp_set=15 tdp_slow=28000 tdp_stapm=25000 "
st "tdp_current=15"; st "tdp_set=15"; st "tdp_restore=1"
run tdp set 8; run tdp set 28
eq "tdp set 28" "$(tr '\n' ' ' < "$T/var/ryzen")" "28000 28000 28000 "
eq "tdp originals kept" "$(grep '^tdp_stapm=' "$STATE")" "tdp_stapm=25000"
run tdp reset
eq "tdp reset" "$(tr '\n' ' ' < "$T/var/ryzen")" "25000 30000 28000 "
eq "tdp state cleared" "$(grep -c '^tdp_' "$STATE" || true)" 0
st "tdp_set=-"
# limits that cannot be parsed: reset must refuse, not guess
touch "$T/var/ryzen-broken"
st "tdp_current=-"
run tdp set 10
eq "tdp set works unparsed" "$(tr '\n' ' ' < "$T/var/ryzen")" "10000 10000 10000 "
st "tdp_restore=0"
rm -f "$T/var/ryzen-broken"        # readable later, but that is not the original any more
rej tdp reset
grep -q "until reboot" "$T/err" && ok || bad "tdp reset should say it cannot restore until reboot: $(<"$T/err")"
eq "tdp reset did not guess" "$(tr '\n' ' ' < "$T/var/ryzen")" "10000 10000 10000 "
# tdp and tune share the state file without losing each other's keys
run tune nmi on
eq "shared state" "$(sort "$STATE" | tr '\n' ' ')" "nmi=1 tdp_set=10 tdp_unknown=1 "
run tune nmi off

# tdp release: forgets the saved state and does not call ryzenadj
rm -f "$T/var/ryzen-broken"
before=$(tr '\n' ' ' < "$T/var/ryzen")
run tdp release
eq "tdp release leaves the chip alone" "$(tr '\n' ' ' < "$T/var/ryzen")" "$before"
st "tdp_set=-"; st "tdp_restore=-"
rej tdp release extra

echo "passed: $pass  failed: $fail"
(( fail == 0 ))
