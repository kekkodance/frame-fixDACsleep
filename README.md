<div align="center">
  <img src="assets/icon.svg" width="128" height="128" alt="frame-fixDACsleep logo" />
  <h1>
    frame-fixDACsleep
  </h1>
</div>

Workaround for Valve Steam Frame's USB-C DAC sleep bugs: stops the SteamOS `0.5.12` (`Linux 7.2.0`) kernel Oops that hard-powers off the headset during battery suspend, recovers passive USB-C splitters/DACs on wake, and prevents USB DAC auto-mute fade-in.

- **Zero kernel patches**: tiny `LD_PRELOAD` guard loaded exclusively into `dsp_service` via a systemd drop-in
- **Stops battery-sleep crashes**: drops 5V VBUS sourcing (`port_type=sink`, ~170 ms) right before `dsp_service` unbinds `qcom,pmic-typec`
- **Reliable wake recovery**: automatically nudges USB-C DRP (`preferred_role=none`, `sink → dual`) if Valve's `Try.SNK` stalls your DAC/splitter in `TOGGLING` on resume
- **Stops 250-300 ms audio fade-in**: optional ultrasonic (`21 kHz -48 dBFS`) PipeWire keep-alive pinned strictly to USB sinks (`node.dont-fallback=true`)
- **Survives SteamOS updates**: lives under preserved `/etc/systemd/system/dsp_service.service.d/`, `/var/lib/frame-fixdacsleep/`, and `~/.config/systemd/user/`

> [!NOTE]
> This is a temporary userspace workaround until Valve fixes the upstream `tcpm_unregister_port()` → `qcom_pmic_typec_set_vbus()` → `tcpm_vbus_change()` NULL pointer dereference in the Steam Frame kernel. Once Valve ships a kernel fix, you can remove it with the uninstall command below.

## Install

Open **Konsole** on your Steam Frame, and type in:

```sh
curl -fsSL https://raw.githubusercontent.com/kekkodance/frame-fixDACsleep/main/install.sh | sh
```

Or install only the sleep crash guard without the ultrasonic DAC keep-alive:

```sh
curl -fsSL https://raw.githubusercontent.com/kekkodance/frame-fixDACsleep/main/install.sh | sh -s -- --no-keepalive
```

Check live status anytime from Konsole:

```sh
sudo /var/lib/frame-fixdacsleep/status.sh
```

## How does it work?

1. **[guard/typec_unbind_guard.c](guard/typec_unbind_guard.c)** → `libtypec_unbind_guard.so`
   - Loaded only into `dsp_service` via [guard/10-frame-fixdacsleep.conf](guard/10-frame-fixdacsleep.conf) (`Environment="LD_PRELOAD=..."`).
   - Intercepts `dsp_service`'s `system("echo \"c400000.spmi:pmic@7:typec@2b00\" > /sys/bus/platform/drivers/qcom,pmic-typec/unbind")` call during `PrepareForSleep`.
   - When `/sys/class/typec/port0/power_role` is `[source]` (on battery powering a USB-C DAC/splitter), writes `sink` to `/sys/class/typec/port0/port_type` so `tcpm` turns VBUS off (`VBUS VSAFE0V` in ~3 ms, `SNK_UNATTACHED` in ~103 ms) *while its workqueue is still alive*, waits ~170 ms, and then runs the real `unbind` with `vbus_source == false` so the kernel Oops never triggers.
   - After `dsp_service` runs `qcom,pmic-typec/bind` on wake, a detached thread checks after `1.6 s` whether `port0-partner` re-attached; if `Try.SNK` left a passive splitter stuck in `TOGGLING`, it clears `preferred_role` (`none`) and cycles `sink → dual` so the DAC re-enumerates without unplugging (while keeping `port_type=[dual]` so charging still works).
   - Full kernel stack trace and TCPM logs are documented in [docs/ROOT_CAUSE.md](docs/ROOT_CAUSE.md).

2. **[keepalive/usb-dac-keepalive.sh](keepalive/usb-dac-keepalive.sh)** + **[keepalive/usb-dac-keepalive.service](keepalive/usb-dac-keepalive.service)** *(optional, enabled by default)*
   - Generates a loopable 10-second `21 kHz -48 dBFS` stereo PCM file (`48 kHz`, `s16`, integer cycle count) during install and feeds it via `pw-cat` exclusively to `alsa_loopback_device.alsa_output.usb-*` with `node.dont-fallback=true`.
   - Prevents USB-C DACs (e.g. `AB13X` / CX31993 / ALC5686) from entering hardware auto-mute between UI sounds and fading in the first ~250-300 ms of audio, while never touching the Frame's built-in speakers.

## Uninstall (removes all traces)

Open **Konsole** on your Steam Frame, and type in:

```sh
curl -fsSL https://raw.githubusercontent.com/kekkodance/frame-fixDACsleep/main/uninstall.sh | sh
```

Or offline from the headset:

```sh
sudo /var/lib/frame-fixdacsleep/uninstall.sh
```

## License

**All Rights Reserved.**

Copyright © 2026 [kekkodance](https://github.com/kekkodance)

The source code in this repository is made publicly available for **viewing purposes only**. No license is granted to copy, modify, distribute, sublicense, or use this code in any project, commercial or non-commercial, _without explicit written permission from the author._

Per [GitHub's Terms of Service](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service#5-license-grant-to-other-users), you are permitted to view and fork this repository solely for the purpose of submitting Pull Requests or contributing back to **this** upstream project.
