# Cool Down: Omarchy bar plugin for the ASUS Zenbook 14 UM3406KA

Keeps a hot Zenbook cool and gets more hours from the battery. One bar widget (temperature and fan) opens a panel.

**Only for the ASUS Zenbook 14 UM3406KA** (Ryzen AI 7 350). The widget stays hidden on any other model. The install script and the root helper both refuse to run on any other model. The check reads `/sys/class/dmi/id/product_name` for `UM3406KA`.

## What it does
- Fan: Auto or Max, a four-step fan slider (Quiet, Balanced, Performance, Max), Max when hot, Auto again when the chip stays cool.
- CPU: boost on/off, speed cap, optional CPU power limit (needs `ryzenadj`).
- Profiles: Extreme Saver, Battery Saver, Balanced, Performance, Cool Down, and your own saved profiles.
- Battery: wattage, time left, charge limit, "squeeze every watt" tweaks (Wi-Fi, PCIe ASPM, audio, NMI watchdog, writeback, GPU).
- Display refresh rate and brightness, keyboard light, radios, sleep and idle presets, heat and drain alerts, history log.
- Apps tab: the programs that use the most power, with a quit button.
- Follows the active Omarchy theme.

## Install
```bash
omarchy plugin add https://github.com/lavrinovich86/omarchy-cooldown-zenbook --enable
sudo ~/.config/omarchy/plugins/riebeklis.cooldown/helper/install.sh
```
The second command installs a small root helper and a sudoers rule. Fan, boost, CPU cap and power tweaks need it. Without it the widget shows data but cannot change anything. Read `helper/omarchy-cooldown-helper` first: it is about 650 lines of bash, validates every argument and runs nothing it is handed.

Optional: `ryzenadj` (AUR) for the CPU power limit.

## Remove
```bash
sudo ~/.config/omarchy/plugins/riebeklis.cooldown/helper/uninstall.sh
omarchy plugin remove riebeklis.cooldown
```

## Safety
- Plugins run unsandboxed inside `omarchy-shell`. Review the code before you enable it.
- The sudoers rule allows exactly one command (the helper) without a password.
- Fan Max is a firmware mode of the ASUS driver. This laptop has only Auto and Max.
- Tests: `node test-*.js` and `bash test-helper.sh` (the helper test needs the real hardware).

MIT license.
