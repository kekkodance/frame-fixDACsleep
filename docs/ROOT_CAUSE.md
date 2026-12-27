# Root Cause Analysis: Steam Frame USB-C DAC Suspend Oops

Tested on:
- **OS:** SteamOS `0.5.12` (`BUILD_ID=20261214.6151335`)
- **Kernel:** Linux `7.2.0-g72c2485b7cd2` aarch64
- **Device:** USB-C PD splitter + `Generic AB13X USB Audio` (`001f:0b21`) on battery

---

## 1. Kernel NULL Pointer Dereference on Battery Suspend

When `systemd-logind` broadcasts `PrepareForSleep(true)`, `/opt/steamvr/drivers/cv/bin/linuxarm64/dsp_service` (`prepare_for_system_sleep`) executes:

```sh
system("echo \"c400000.spmi:pmic@7:typec@2b00\" > /sys/bus/platform/drivers/qcom,pmic-typec/unbind");
```

If the USB-C port is **actively sourcing 5V VBUS** (`SRC_READY`, `power_role: [source] sink`, i.e. running on battery with a USB-C DAC or bus-powered peripheral attached), `qcom_pmic_typec_remove()` crashes inside the kernel:

```text
Unable to handle kernel NULL pointer dereference at virtual address 0000000000000000
Internal error: Oops: 0000000096000044 [#1] SMP
  tcpm_vbus_change+0x44/0x60
  qcom_pmic_typec_set_vbus+0xe8/0x138
  tcpm_reset_port+0x11c/0x218
  tcpm_unregister_port+0x64/0xf0
  qcom_pmic_typec_remove+0x34/0x78
  unbind_store+0xb8/0xc8
note: sh[PID] exited with irqs disabled
note: sh[PID] exited with preempt_count 1
dsp_service: [ERROR] Driver-side USB charger unbind request failed
```

### Why it crashes only on battery (`SRC_READY`)
1. `tcpm_unregister_port()` tears down `port->wq` and calls `tcpm_reset_port()`.
2. When `port->vbus_source == false` (no USB-C device attached, or plugged into a charger in `SNK_READY`), `tcpm_set_vbus(port, false)` returns immediately as a no-op. `qcom_pmic_typec_set_vbus()` is never called and suspend succeeds without issues.
3. When `port->vbus_source == true` (`SRC_READY` on battery), `tcpm_reset_port()` calls `qcom_pmic_typec_set_vbus(false)`, which synchronously invokes `tcpm_vbus_change(port)` → `kthread_queue_work(port->wq, ...)` on the already-torn-down workqueue, causing a NULL dereference while holding spinlock/IRQs disabled.
4. `sh` dies with `preempt_count=1` and IRQs disabled; the system then proceeds into `PM: suspend entry (deep)` in a corrupted state and hard-powers off (requiring a cold boot on wake).

---

## 2. How `libtypec_unbind_guard.so` Prevents It

Intercepting `system()` inside `dsp_service` right before `qcom,pmic-typec/unbind`:
- Writing `sink` to `/sys/class/typec/port0/port_type` triggers `tcpm_port_type_set()` while `port->wq` is still alive:

```text
[ 4017.998433] state change SRC_READY -> PORT_RESET
[ 4018.001343] Requesting mux state 0, usb-role 0, orientation 0
[ 4018.001457] pending state change PORT_RESET -> PORT_RESET_WAIT_OFF @ 100 ms
[ 4018.001474] VBUS off
[ 4018.001487] VBUS VSAFE0V
[ 4018.101512] state change PORT_RESET -> PORT_RESET_WAIT_OFF [delayed 100 ms]
[ 4018.101520] state change PORT_RESET_WAIT_OFF -> SNK_UNATTACHED
```

- The trace shows one successful transition. A missing partner is not proof that the source regulator is off. The guard now verifies the regulator belongs to the controller, pins the port to sink, and requires the regulator’s hardware-backed `state` to report `disabled` throughout a 160 ms observation window before forwarding the supported unbind command. It returns an error if it cannot confirm the transition. The regulator reports the Frame’s source state, not the voltage provided by an external charger.

---

## 3. Post-Wake `Try.SNK` Re-Detection Stall

After `dsp_service` runs `qcom,pmic-typec/bind` on resume, `port0` initializes with `preferred_role=sink` (`Try.SNK`). On some passive USB-C PD splitters/DACs, `Try.SNK` briefly drops `Rp`:

```text
state change TOGGLING -> SRC_ATTACH_WAIT -> SNK_TRY -> SNK_TRY_WAIT -> SRC_TRYWAIT -> SRC_TRYWAIT_UNATTACHED -> SNK_UNATTACHED -> TOGGLING
```

leaving the port stuck in `TOGGLING` with no USB device enumerated. A background check waits `1.6 s` after `bind`; if the intended dual-role port has no partner and was sourcing before sleep, it temporarily writes `none` to `preferred_role` and cycles `port_type` `sink → 200 ms → dual`. It restores the prior preferred role after the attachment check. A new suspend or bind cancels pending work from the previous wake.
