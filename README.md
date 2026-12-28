<div align="center">
  <img src="assets/icon.svg" width="128" height="128" alt="frame-fixDACsleep logo" />
  <h1>
    frame-fixDACsleep
  </h1>
</div>

Workaround for Valve Steam Frame's USB-C DAC sleep bugs: stops the SteamOS `0.5.12` (`Linux 7.2.0`) kernel Oops that hard-powers off the headset during battery suspend, recovers passive USB-C splitters/DACs on wake, and prevents USB DAC auto-mute fade-in.

- **Zero kernel patches**: systemd configures an `LD_PRELOAD` guard for `dsp_service`
- **Guards battery-sleep unbind**: pins the Type-C port to sink and checks the Qualcomm PMIC’s source regulator before allowing the supported `dsp_service` unbind command
- **Reliable wake recovery**: automatically nudges USB-C DRP (`preferred_role=none`, `sink → dual`) if Valve's `Try.SNK` stalls your DAC/splitter in `TOGGLING` on resume
- **Prevents DAC auto-mute fade-in**: optional ultrasonic (`21 kHz -48 dBFS`) PipeWire keep-alive that selects a USB sink, disables automatic fallback and moves, and checks both playback links
- **Survives SteamOS updates**: lives under preserved `/etc/systemd/system/dsp_service.service.d/`, `/var/lib/frame-fixdacsleep/`, and `~/.config/systemd/user/`

> [!NOTE]
> This is a temporary userspace workaround until Valve fixes the upstream `tcpm_unregister_port()` → `qcom_pmic_typec_set_vbus()` → `tcpm_vbus_change()` NULL pointer dereference in the Steam Frame kernel. Once Valve ships a kernel fix, you can remove it with the uninstall command below.

## Install with Cornice

`frame-fixDACsleep` is installed and updated through [Cornice](https://github.com/kekkodance/cornice) (no `gcc` or build tools needed). Open **Konsole** on your Steam Frame and run:

```sh
curl -fsSL https://raw.githubusercontent.com/kekkodance/cornice/main/install.sh | sh -s -- --enable fixdacsleep
```

Optional: if your USB DAC also auto-mutes and fades back in between sounds, enable the ultrasonic keep-alive (**I Have a Cheap DAC**) as well:

```sh
curl -fsSL https://raw.githubusercontent.com/kekkodance/cornice/main/install.sh | sh -s -- --enable fixdacsleep,cheapdac
```

The sleep guard targets the Steam Frame Type-C controller and DSP command layout on SteamOS `0.5.12` / Linux `7.2.0`; check compatibility after a SteamOS update. Toggle **Fix DAC Sleep** or **I Have a Cheap DAC** anytime in **Settings -> Cornice**, or check live status from Konsole:

```sh
cornice status
```

## How does it work?

1. **[guard/typec_unbind_guard.c](guard/typec_unbind_guard.c)** → `libtypec_unbind_guard.so`
   - Configured in [the `dsp_service` drop-in](guard/10-frame-fixdacsleep.conf). The interposer checks the daemon identity before handling the vendor command.
   - Intercepts `dsp_service`'s `system("echo \"c400000.spmi:pmic@7:typec@2b00\" > /sys/bus/platform/drivers/qcom,pmic-typec/unbind")` call during `PrepareForSleep`.
   - Locates the Type-C port and its VBUS source regulator by their platform devices. It allows unbind only after confirming sink-only mode and sampling the regulator as disabled for at least 160 ms. If it cannot confirm those conditions, it returns an error to `dsp_service` and attempts to restore its temporary port setting.
   - After a successful bind on wake, it checks for a partner if the port was sourcing in dual-role mode before suspend. If the partner is still missing, it temporarily clears `preferred_role` and cycles `sink → dual`, then restores the preferred role. A newer transition cancels old resume work.
   - Full kernel stack trace and TCPM logs are documented in [docs/ROOT_CAUSE.md](docs/ROOT_CAUSE.md).

2. **[keepalive/usb-dac-keepalive.sh](keepalive/usb-dac-keepalive.sh)** + **[keepalive/usb-dac-keepalive.service](keepalive/usb-dac-keepalive.service)** *(optional, "I Have a Cheap DAC" in Cornice)*
   - Generates a loopable 10-second `21 kHz -48 dBFS` stereo PCM file (`48 kHz`, `s16`, integer cycle count). The worker uses the default USB loopback sink, or the only USB loopback sink when the default is elsewhere. With several USB sinks, select one as the default.
   - The worker uses `node.dont-fallback` and `node.dont-move` and requires both playback channels to link to that sink.

## Uninstall

Toggle **Fix DAC Sleep** (and **I Have a Cheap DAC**, if enabled) off in **Settings -> Cornice**, or remove Cornice completely from **Konsole**:

```sh
curl -fsSL https://raw.githubusercontent.com/kekkodance/cornice/main/uninstall.sh | sh
```

If you are still on an older standalone install, run `sudo /var/lib/frame-fixdacsleep/uninstall.sh`.

## License

**All Rights Reserved.**

Copyright © 2026 [kekkodance](https://github.com/kekkodance)

The source code in this repository is made publicly available for **viewing purposes only**. No license is granted to copy, modify, distribute, sublicense, or use this code in any project, commercial or non-commercial, _without explicit written permission from the author._

Per [GitHub's Terms of Service](https://docs.github.com/en/site-policy/github-terms/github-terms-of-service#5-license-grant-to-other-users), you are permitted to view and fork this repository solely for the purpose of submitting Pull Requests or contributing back to **this** upstream project.
