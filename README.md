# Argon ONE UP

Hardware support code for the **Argon ONE UP laptop** (based on Raspberry Pi 5). Primarily targets 64-bit Raspberry Pi OS, with Arch Linux ARM, Fedora/RHEL-compatible and Alpine (AKMS) install paths for the battery driver and lid switch.

> [!NOTE]
> The broader project is still centered on 64-bit Raspberry Pi OS. The `battery/` and `lid/` installers now handle Debian/Ubuntu-style systems, Arch Linux ARM, Fedora/RHEL-style systems, and Alpine Linux (via AKMS), and `lid/` also documents the Alpine `linux-rpi` kernel rebuild that suspend needs, but the rest of the repository is still documented around Raspberry Pi OS assumptions.

## Upstream and changes

This is a personal fork of
[JeffCurless/argon-oneup](https://github.com/JeffCurless/argon-oneup).
All original work and design are by Jeff Curless and contributors.

Changes in this fork:

- Arch Linux ARM support
- Alpine Linux AKMS support
- Lid-switch suspend support
- XFCE screen locking around lid suspend
- Alpine `linux-rpi` kernel rebuild documentation

Not affiliated with or endorsed by the original author.
Licensed under GPL-2.0-only, same as upstream.

## Components

### [`battery/`](battery/README.md) — Battery driver

A Linux kernel module (`oneUpPower.ko`) that integrates the laptop's battery controller with the kernel power supply framework. It exposes battery state and AC power status through `/sys/class/power_supply/` and performs a graceful shutdown when the battery drops below a configurable charge threshold while unplugged.

See [battery/README.md](battery/README.md) for build instructions, installation, DKMS/AKMS setup, and driver settings.

---

### [`lid/`](lid/README.md) — Lid switch (suspend on close)

A Device Tree overlay that exposes the lid sensor (GPIO27) as a standard lid switch, plus a systemd-logind/elogind policy so closing the lid suspends the system to RAM. A sleep hook locks the desktop session before suspend and, after wake-up, brings the internal panel back and rebuilds the lock with its password dialog. Press the power button to wake the system; opening the lid does not wake it, because the Pi 5 cannot use the lid sensor as a wake source. Raspberry Pi has said hibernate support is coming; once it arrives, lid close may use it.

Install with `cd lid && sudo ./setup`, then reboot. See [lid/README.md](lid/README.md) for details, verification, and troubleshooting. On Alpine Linux the stock kernel has suspend disabled; rebuild `linux-rpi` first as described in [Alpine Linux: rebuilding `linux-rpi` for suspend](lid/README.md#alpine-linux-rebuilding-linux-rpi-for-suspend).

---

### [`ksystemstats/`](ksystemstats/README.md) — KDE system monitor fix

A fix for the KDE CPU monitor hanging on Raspberry Pi (KDE bug #493093). Patches the view of `/proc/cpuinfo` seen by `ksystemstats` so the CPU plugin works correctly on ARM, without affecting the rest of the system.

See [ksystemstats/README.md](ksystemstats/README.md) for installation.

---

### [`config/`](config/) — Boot configuration snippets

Additions to `/boot/firmware/config.txt` for fan curve tuning and CPU overclocking. Apply manually or review `config/update.sh` for reference.

| File | Purpose |
|------|---------|
| `fansettings_config.txt` | Fan curve parameters (`dtparam=fan_temp*`) |
| `overclock_config.txt` | CPU overclock (`arm_freq=2800`) |

---

### [`fioscript/`](fioscript/) — NVMe benchmark jobs

FIO job files for testing NVMe drive performance across a range of access patterns (sequential and random reads, writes, and mixed workloads at 4K, 8K, 64K, and 512-byte block sizes).

---

### [`archive/`](archive/) — Argon40 reference scripts

Original Python scripts from the Argon40 kickstarter campaign. Kept here as a reference for understanding the hardware behaviour documented during the campaign. **Do not install from this directory** — this code predates the current driver and is not maintained.

---

## Pictures

Discharging at 88%:
![Discharging](/pictures/PXL_20251007_022637735.jpg)

Charging:
![Charging](/pictures/PXL_20251007_022658734.jpg)
