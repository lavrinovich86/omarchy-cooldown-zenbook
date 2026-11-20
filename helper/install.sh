#!/usr/bin/bash
# Installs the root helper for the Cool Down plugin and tests the fan.
# Run with:  sudo ~/.config/omarchy/plugins/riebeklis.cooldown/helper/install.sh
set -euo pipefail

[[ $EUID -eq 0 ]] || { echo "Run this with sudo." >&2; exit 1; }
user=${SUDO_USER:-}
[[ -n $user && $user != root ]] || { echo "Run it through sudo from your normal user, not as root." >&2; exit 1; }
[[ $user =~ ^[a-z_][a-z0-9_-]*$ ]] || { echo "Unexpected user name: $user" >&2; exit 1; }

read -r product < /sys/class/dmi/id/product_name 2>/dev/null || product=""
[[ $product == *UM3406KA* ]] || { echo "This plugin is only for the ASUS Zenbook 14 UM3406KA. This machine is: ${product:-unknown}. Nothing was installed." >&2; exit 1; }

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
dest=/usr/local/libexec/omarchy-cooldown-helper
rule=/etc/sudoers.d/omarchy-cooldown

install -D -o root -g root -m 0755 "$here/omarchy-cooldown-helper" "$dest"

tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
# One command, one user. The helper validates its own arguments.
echo "$user ALL=(root) NOPASSWD: $dest" > "$tmp"
visudo -cf "$tmp" >/dev/null
install -o root -g root -m 0440 "$tmp" "$rule"
visudo -c >/dev/null
echo "Installed $dest"
echo "Installed $rule (allows $user to run only that helper without a password)"
# Read-only self checks, run directly (this script is already root). The
# helper's tune and tdp verbs are never run from here.
echo "helper version: $("$dest" version)"
[[ "$("$dest" check)" == ok ]] || { echo "The installed helper did not answer the check." >&2; exit 1; }

echo
echo "Fan test: Max for 6 seconds, then back to Auto."
hw=""
for h in /sys/class/hwmon/hwmon*; do
  [[ "$(cat "$h/name" 2>/dev/null)" == asus ]] && { hw=$h; break; }
done
if [[ -z $hw ]]; then
  echo "No asus hwmon device found. Fan control is not available on this laptop."
  exit 0
fi
before=$(cat "$hw/fan1_input")
trap '"$dest" fan auto; rm -f "$tmp"' EXIT
"$dest" fan max
sleep 6
during=$(cat "$hw/fan1_input")
"$dest" fan auto
trap 'rm -f "$tmp"' EXIT
echo "Fan before: $before rpm, with Max: $during rpm, mode now: $(cat "$hw/pwm1_enable") (2 = auto)"
if (( during > before + 300 )); then
  echo "RESULT: fan Max works."
else
  echo "RESULT: the fan did not clearly speed up. Tell Claude these numbers."
fi
