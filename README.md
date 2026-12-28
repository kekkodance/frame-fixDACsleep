<div align="center">
  <img src="assets/icon.svg" width="128" height="128" alt="frame-fixDACsleep logo" />
  <h1>frame-fixDACsleep</h1>
</div>

> [!IMPORTANT]
> **`frame-fixDACsleep` has moved into [Cornice](https://github.com/kekkodance/cornice).**
> All source code, updates, and documentation are now maintained in [kekkodance/cornice/modules/fixdacsleep](https://github.com/kekkodance/cornice/tree/main/modules/fixdacsleep) and [kekkodance/cornice/modules/cheapdac](https://github.com/kekkodance/cornice/tree/main/modules/cheapdac). This repository is archived as a redirect so existing links and install commands keep working.

## Install with Cornice

Open **Konsole** on your Steam Frame and run:

```sh
curl -fsSL https://raw.githubusercontent.com/kekkodance/cornice/main/install.sh | sh -s -- --enable fixdacsleep
```

Optional: if your USB DAC also auto-mutes and fades back in between sounds, enable **I Have a Cheap DAC** as well:

```sh
curl -fsSL https://raw.githubusercontent.com/kekkodance/cornice/main/install.sh | sh -s -- --enable fixdacsleep,cheapdac
```

This installs [Cornice](https://github.com/kekkodance/cornice) and automatically migrates any older standalone install.

## Documentation

- [Fix DAC Sleep guide](https://github.com/kekkodance/cornice/blob/main/modules/fixdacsleep/README.md)
- [Root cause & kernel logs (`ROOT_CAUSE.md`)](https://github.com/kekkodance/cornice/blob/main/modules/fixdacsleep/docs/ROOT_CAUSE.md)
- [I Have a Cheap DAC guide](https://github.com/kekkodance/cornice/blob/main/modules/cheapdac/README.md)

## Uninstall

Toggle **Fix DAC Sleep** (and **I Have a Cheap DAC**, if enabled) off in **Settings -> Cornice**, or remove Cornice completely:

```sh
curl -fsSL https://raw.githubusercontent.com/kekkodance/cornice/main/uninstall.sh | sh
```

If you are still on an older standalone install, run `sudo /var/lib/frame-fixdacsleep/uninstall.sh` or `curl -fsSL https://raw.githubusercontent.com/kekkodance/frame-fixDACsleep/main/uninstall.sh | sh`.
