# oneUpPower on Alpine Linux (AKMS)

This document describes the Alpine Linux path for the Argon ONE UP battery
driver and the code changes that support it. It complements the main
[README.md](README.md).

On Alpine, the module is managed by **AKMS** (Alpine Kernel Module Support)
instead of DKMS. AKMS is the Alpine-native equivalent of DKMS: it builds an
out-of-tree kernel module from an `AKMBUILD` file and rebuilds it after a
kernel upgrade.

---

## Why AKMS

- Alpine does not ship DKMS.
- `akms` is available as an Alpine package and is already used on this system.
- The `akms` package provides an APK kernel hook at
  `/usr/share/kernel-hooks.d/akms.hook`. On a kernel upgrade the hook
  uninstalls the module for the old kernel and runs `akms install` for the new
  one.
- No custom boot-time rebuild script is required.

---

## Code changes in this fork

### 1. Battery presence detection and safe shutdown

The original driver assumed a battery pack was always installed. It
hard-coded `BAT0/present=1` and called `orderly_poweroff()` whenever AC was
offline and the state of charge was below `soc_shutdown`. On a machine with no
battery, the fuel gauge can report `0%` while discharging, so the system
powered off immediately.

The driver now:

- Detects battery presence from the cell voltage:
  - **present** when `2.0 V <= cell voltage <= 4.5 V`
  - **absent** when the reading is near `0 V`, or floats around `5.1 V`
- Stores the result in `struct oneup_battery.battery_present`.
- Checks presence at probe time and on every one-second poll.
- Requires `battery_present == true` before calling `orderly_poweroff()`.
- Reports `BAT0` as `present=0` when no pack is detected, with
  `status=Unknown`, `health=Unknown`, and `capacity_level=Unknown`.
  `capacity` is reported as `0`.
- Logs `Battery detected at boot.` or `Battery not detected at boot.`, and
  notifies the power-supply core when presence changes.

With a battery installed, the existing behavior is unchanged: the system
shuts down at the configured `soc_shutdown` threshold (default `5%`) while
unplugged.

### 2. Reliable module reload

`install` and `setup` used `lsmod | grep -q oneUpPower` to decide whether to
reload the module. Under `set -o pipefail` that check could fail with
`SIGPIPE` (exit status 141) once `grep -q` exited early. Both scripts now test
`/sys/module/oneUpPower` instead, then unload and reload the freshly built
module.

### 3. Alpine/AKMS packaging

- Added `battery/AKMBUILD`:

  ```sh
  modname=oneUpPower
  modver=1.0
  built_modules='oneUpPower.ko'
  ```

- `setup` detects Alpine and uses AKMS instead of DKMS. It:
  1. installs `build-base`, `linux-rpi-dev`, `dtc`, and `akms`
  2. builds the Device Tree overlay
  3. populates `/usr/src/oneUpPower-1.0`
  4. runs `akms install -r -k "$(uname -r)"`
  5. removes the legacy manually installed `.ko` only after AKMS succeeds
  6. reloads the module and triggers `probe()`
- `remove` runs `akms uninstall` / `akms unbuild` and removes
  `/usr/src/oneUpPower-1.0`.
- The Alpine package list uses `linux-rpi-dev` (the Raspberry Pi kernel
  headers), not `linux-dev`.
- Boot files use Alpine's layout: the overlay goes to `/boot/overlays/` and
  the `dtoverlay=` line goes to `/boot/usercfg.txt` (which `/boot/config.txt`
  includes).  Older scripts assumed the Debian `/boot/firmware` layout;
  `setup` and `remove` now clean up those stale copies on Alpine.

---

## Files

| File | Purpose |
|------|---------|
| `AKMBUILD` | AKMS metadata (`modname`, `modver`, `built_modules`) |
| `setup` | Unified installer: AKMS on Alpine, DKMS elsewhere |
| `remove` | Uninstaller for both DKMS and AKMS |
| `Makefile` | Out-of-tree kbuild Makefile |
| `oneUpPower.c` | Driver source |
| `README.md` | Main driver documentation |

AKMS installs the module to:

```text
/lib/modules/<kernel>/kernel/extra/akms/oneUpPower.ko[.xz]
```

The source tree is kept at:

```text
/usr/src/oneUpPower-1.0/
├── AKMBUILD
├── Makefile
├── kdir.sh
└── oneUpPower.c
```

Keep this directory in place: the APK kernel hook uses it after future kernel
upgrades.

---

## Install or upgrade

```bash
cd /home/shjim/argon-oneup/battery
sudo ./setup
```

`setup` is idempotent. On Alpine it rebuilds and reinstalls the module through
AKMS, then reloads it without rebooting.

For a quick check of the script options:

```bash
./setup --help
```

---

## Verify

```bash
akms status
modinfo -n oneUpPower
cat /sys/class/power_supply/BAT0/present
sudo dmesg | grep oneup-battery | tail
```

Expected output on a battery-equipped system:

```text
6.18.66-0-rpi  oneUpPower  1.0  installed
/lib/modules/6.18.66-0-rpi/kernel/extra/akms/oneUpPower.ko.xz
1
...
oneup-battery 1-0064: Battery detected at boot.
oneup-battery 1-0064: Probe successful (v1.0.9)
```

For the build described here, the loaded module reports:

```bash
cat /sys/module/oneUpPower/srcversion
# E0F23A036E3C1110884114C
```

The `srcversion` changes whenever the source or build environment changes; it
is useful for confirming that the running module is the one AKMS just built.

---

## Kernel upgrades

Upgrade normally:

```bash
sudo apk upgrade
```

When a new `linux-rpi` kernel is installed, the AKMS hook:

1. uninstalls `oneUpPower` from the old kernel
2. builds it for the new kernel
3. installs it under `kernel/extra/akms/`
4. runs `depmod`

No manual rebuild or boot-time script is needed. After rebooting into the new
kernel, verify with:

```bash
akms status
cat /sys/class/power_supply/BAT0/present
```

If `akms status` reports no module, run `sudo ./setup` once. This usually means
the matching kernel headers were not available when the hook ran.

---

## Remove

```bash
sudo ./remove
```

This removes:

- the AKMS registration and state (`akms uninstall` / `akms unbuild`)
- `/usr/src/oneUpPower-1.0`
- the module from `/lib/modules/`
- the `oneUpPower` autoload entry
- `/etc/modprobe.d/oneUpPower.conf`
- the Device Tree overlay and its `/boot/usercfg.txt` entry

Reboot for the firmware to stop applying the overlay.

---

## Troubleshooting

### `BAT0` is missing

- Check the Device Tree overlay is active:

  ```bash
  ls /sys/bus/i2c/devices/1-0064
  ```

- Check the driver log:

  ```bash
  sudo dmesg | grep oneup-battery
  ```

- If the overlay was just installed, reboot. To trigger `probe()` immediately:

  ```bash
  echo oneup-battery 0x64 | sudo tee /sys/bus/i2c/devices/i2c-1/new_device
  ```

### `akms status` says "No modules found"

- Run `sudo ./setup`.
- Confirm the source tree exists:

  ```bash
  ls /usr/src/oneUpPower-1.0/AKMBUILD
  ```

### AKMS build fails

- Confirm headers for the running kernel are installed:

  ```bash
  ls /lib/modules/$(uname -r)/build
  ```

- Inspect the temporary build directory and log under `/tmp/akms/`.
- Refresh the package index if a build dependency is missing:

  ```bash
  sudo apk update
  ```

### The old module is still loaded

`setup` removes the legacy `.ko` only after AKMS succeeds, then reloads the
module. If needed, reload manually:

```bash
sudo modprobe -r oneUpPower
sudo modprobe oneUpPower
```

### A machine with no battery still reports `BAT0`

That is expected: the driver registers `BAT0` so userspace can see the device,
but reports `present=0`, unknown status/health, and `capacity=0`. It does not
call `orderly_poweroff()` when no pack is detected.

### Verifying the shutdown guard

With a battery present and AC disconnected:

```bash
cat /sys/class/power_supply/BAT0/present      # 1
cat /sys/module/oneUpPower/parameters/soc_shutdown
```

The driver only shuts down when all of these are true:

- `present == 1`
- `AC0/online == 0`
- `capacity < soc_shutdown`
- shutdown has not already been triggered

---

## Notes for upstreaming

- AKMS support is Alpine-specific. Keep the existing DKMS path for
  Debian/Ubuntu, Arch Linux ARM, and Fedora/RHEL.
- The default AKMS build is sufficient: the top-level `Makefile` provides
  `obj-m += oneUpPower.o`, so no custom `build()` function is needed in
  `AKMBUILD`.
- The module source must remain in `/usr/src/oneUpPower-1.0` for the APK kernel
  hook to rebuild it.
- `setup` does not overwrite an existing `/etc/modprobe.d/oneUpPower.conf`, so
  a user's `soc_shutdown` setting is preserved.
