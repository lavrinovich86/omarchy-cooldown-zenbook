#!/usr/bin/bash
# Removes the Cool Down root helper and its sudo rule.
# Run with:  sudo ~/.config/omarchy/plugins/riebeklis.cooldown/helper/uninstall.sh
set -euo pipefail
[[ $EUID -eq 0 ]] || { echo "Run this with sudo." >&2; exit 1; }
/usr/local/libexec/omarchy-cooldown-helper fan auto 2>/dev/null || true
rm -f /etc/sudoers.d/omarchy-cooldown /usr/local/libexec/omarchy-cooldown-helper
echo "Removed the helper and the sudo rule."
