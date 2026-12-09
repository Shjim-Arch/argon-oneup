# Argon ONE UP lid switch (suspend on lid close)

The lid sensor on the Argon ONE UP is wired to **GPIO27** (RP1). It reads low
when the lid is closed. This component exposes that pin to the kernel as a standard
`SW_LID` switch through a `gpio-keys` Device Tree overlay. systemd-logind
(and desktop power managers such as KDE PowerDevil) then suspend the system
when the lid is closed.

Suspend support requires a kernel/OS that provides suspend-to-RAM
(`cat /sys/power/state` must list `mem`).

> [!NOTE]
> On Alpine Linux the stock `linux-rpi` package is built with `CONFIG_SUSPEND`
> disabled, so `/sys/power/state` is empty and lid close cannot suspend.
> Rebuild the kernel with `CONFIG_SUSPEND=y` before expecting the lid switch
> to work; the exact change and recipe are in
> [Alpine Linux: rebuilding `linux-rpi` for suspend](#alpine-linux-rebuilding-linux-rpi-for-suspend).
> The overlay can be installed without it, but it will be inert.

## Install / remove

```bash
cd lid && sudo ./setup     # compile + install overlay and logind policy
sudo reboot
sudo ./remove              # undo; reboot afterwards
```

If the vendor `argononeupd` service is installed, disable it. It claims GPIO27
and blocks the overlay.

### Boot layout and logind

`setup` detects the boot layout and the logind implementation:

- Raspberry Pi OS / Debian / Ubuntu: overlay in `/boot/firmware/overlays/`,
  `dtoverlay=` in `/boot/firmware/config.txt`
- Arch Linux ARM / Fedora: overlay in `/boot/overlays/`, `dtoverlay=` in
  `/boot/config.txt`
- Alpine: overlay in `/boot/overlays/`, `dtoverlay=` in `/boot/usercfg.txt`
- systemd: drop-in in `/etc/systemd/logind.conf.d/`, resume hook in
  `/usr/lib/systemd/system-sleep/`
- elogind (Alpine): settings appended to `/etc/elogind/logind.conf`, resume
  hook in `/etc/elogind/system-sleep/`

The resume hook uses `systemd-run` when available and otherwise detaches the
probe loop with `setsid`.

### Desktops that grab the lid switch (XFCE, elogind)

`xfce4-power-manager` takes the lid switch away from logind, and its own lid
action only runs when it believes no external display is connected. The
built-in panel is on HDMI, so it always believes that: closing the lid blanks
the display instead of suspending, and logind never receives a request. The
symptom is `Lid closed.` in the log with no `Suspending...` after it.

Hand the switch back to logind:

```bash
xfconf-query -c xfce4-power-manager \
  -p /xfce4-power-manager/logind-handle-lid-switch -n -t bool -s true
```

With that set, `HandleLidSwitchDocked=suspend` from this repository covers the
"panel looks like an external display" case.

Consider disabling DPMS too. The internal panel does not resync after DPMS
off: the system keeps running, but the screen stays black and keypresses do
not bring it back, which is easy to mistake for a hung machine.

```bash
xfconf-query -c xfce4-power-manager -p /xfce4-power-manager/dpms-enabled -s false
```

`setup` prints both hints when it detects `xfce4-power-manager`.

## Alpine Linux: rebuilding `linux-rpi` for suspend

Alpine's stock `main/linux-rpi` is built without suspend-to-RAM: its generated
config contains `# CONFIG_SUSPEND is not set`. For 6.18.66-r0 (aports
`ca91951`, pkgrel 0) this means `/sys/power/state` is empty, so neither
elogind nor `systemctl suspend` can put the machine to sleep.

Only one option has to change. The stock config already carries everything
else arm64 suspend needs:

| Option | Stock 6.18.66-r0 | Change |
|--------|------------------|--------|
| `CONFIG_SUSPEND` | not set | `=y` |
| `CONFIG_PM` | `=y` | unchanged |
| `CONFIG_ARCH_SUSPEND_POSSIBLE` | `=y` | unchanged |
| `CONFIG_ARM_PSCI_FW` | `=y` | unchanged |
| `CONFIG_CPU_IDLE` | `=y` | unchanged |

With `CONFIG_SUSPEND=y`, `make olddefconfig` also selects
`CONFIG_SUSPEND_FREEZER`, `CONFIG_PM_SLEEP`, `CONFIG_PM_SLEEP_SMP`,
`CONFIG_PM_SLEEP_DEBUG`, `CONFIG_PM_GENERIC_DOMAINS_SLEEP`, `CONFIG_FW_CACHE`
and `CONFIG_VT_CONSOLE_SLEEP`. This was verified by diffing the config inside
the rebuilt `linux-rpi-6.18.66-r1.apk` against the stock
`linux-rpi-6.18.66-r0.apk`: the only other differences are newly visible
`# ... is not set` lines for kexec and `FSL_RCPM`, features that were not
enabled before either.

The change itself is small: append `CONFIG_SUSPEND=y` to
`main/linux-rpi/common-changes.config`, bump `pkgrel`, and refresh the config
checksum. `lid/kernel/suspend.config` in this repository is a ready-to-append
fragment with that one line.

### Rebuild recipe

An `aports` checkout is required. The build takes roughly 1–3 hours on four
cores, so do it on the Pi (or cross-build) when you can leave it alone.

```bash
sudo apk add alpine-sdk                    # abuild, build-base, git, ...
sudo apk add sed installkernel bc linux-headers bison flex m4 \
    openssl-dev findutils mawk             # linux-rpi makedepends
cd aports/main/linux-rpi                   # or a sparse checkout of it
```

If `abuild` has never run on this machine, create and trust a signing key
first; the resulting packages can then be installed with plain `apk add`:

```bash
abuild-keygen -a -i
```

Apply the change and update the checksum:

```bash
cat ~/argon-oneup/lid/kernel/suspend.config >> common-changes.config
sed -i 's/^pkgrel=.*/pkgrel=1/' APKBUILD
abuild checksum                            # updates sha512sum for the config
```

Optionally generate the config without compiling the kernel, to confirm the
option took effect:

```bash
abuild unpack && abuild prepare
grep -E '^CONFIG_(SUSPEND|PM_SLEEP|PM)=' src/build-rpi.aarch64/.config
```

It should print `CONFIG_SUSPEND=y`, `CONFIG_PM_SLEEP=y`, `CONFIG_PM=y`.

Build, then install `linux-rpi` **and** `linux-rpi-dev` in the same `apk add`
so the AKMS kernel hook has headers available when it rebuilds `oneUpPower`:

```bash
abuild -r
sudo apk add ~/packages/main/aarch64/linux-rpi-6.18.66-r1.apk \
             ~/packages/main/aarch64/linux-rpi-dev-6.18.66-r1.apk
sudo reboot
```

After rebooting:

```bash
uname -r                                  # 6.18.66-1-rpi
grep '^CONFIG_SUSPEND=y' /boot/config-$(uname -r)
cat /sys/power/state                      # must list "mem"
akms status                               # oneUpPower built for the new kernel
```

If AKMS has not rebuilt the module for the new kernel, run
`cd ~/argon-oneup/battery && sudo ./setup`, then re-run the lid setup if
needed.

> [!WARNING]
> A later `apk upgrade` of `linux-rpi` replaces this kernel with Alpine's
> stock one and lid suspend stops working again. Rebuild from the same aports
> tree after each kernel update, or pin `linux-rpi` and `linux-rpi-dev` in
> `/etc/apk/world`. Pinning also blocks kernel security updates, so decide
> deliberately.

## Files

| File | Purpose |
|------|---------|
| `dts/argon-oneup-lid.dts` | Overlay: GPIO27 → `gpio-keys` `EV_SW`/`SW_LID`, pull-up, active-low |
| `logind.conf.d/argon-oneup-lid.conf` | Installed to `/etc/systemd/logind.conf.d/` (systemd) or appended to `/etc/elogind/logind.conf` (elogind); sets `HandleLidSwitch*=suspend` and `HoldoffTimeoutSec=5s` |
| `system-sleep/argon-oneup-hdmi-redetect` | Installed to `/usr/lib/systemd/system-sleep/` (systemd) or `/etc/elogind/system-sleep/` (elogind); re-probes the HDMI connectors after resume (see below) |
| `kernel/suspend.config` | Fragment to append to Alpine's `main/linux-rpi/common-changes.config` when rebuilding the kernel with suspend support (see above) |

## Verify

```bash
grep -A5 argon_oneup_lid /proc/bus/input/devices   # find eventN (Handlers=)
sudo evtest /dev/input/eventN       # close lid → SW_LID 1, open → SW_LID 0
# systemd:
journalctl -b -u systemd-logind | grep -i lid
# elogind: check your syslog / dmesg for the lid switch events
```

If `evtest` shows the values reversed, change `gpios = <&gpio 27 1>` to
`<&gpio 27 0>` in the overlay and re-run `./setup`.

If a desktop environment is running, its own lid setting can override logind
(for example, KDE: System Settings → Power Management → "When laptop lid closed").

## Waking on lid open

Opening the lid does **not** wake the system. Press the power button to wake it.

> [!NOTE]
> On a CM5 Lite with Alpine, resume twice happened in the same second as
> `Lid opened`, with no power-key event logged, so lid-open wake appeared to
> work there. No wakeup source was reported and upstream reports the opposite
> on a Pi 5. Treat the power button as the reliable way to wake.

The lid GPIO is on RP1, which cannot act as a wake source. Do not add
`wakeup-source` to the overlay. With it, gpio-keys fails its suspend callback
(`failed to configure IRQ ... as wakeup source: -6`). The kernel then aborts every
suspend, including a plain `systemctl suspend`. To check:

```bash
cat /sys/bus/platform/devices/argon_oneup_lid/power/wakeup   # should be "disabled"
sudo systemctl suspend      # press power to wake
journalctl -k -b | grep -i -E "suspend|resume|wake"
```

## Dark screen after resume

Closing the lid powers down the internal panel, which drops HDMI hot-plug
detect, so the connector (`card1-HDMI-A-2`) goes `disconnected`. If the lid is
opened while the system is asleep, the reconnect happens during sleep and is
missed. After resume the system is running (it answers ssh), but the connector
still reads `disconnected` and the compositor shows nothing.

The `argon-oneup-hdmi-redetect` resume hook fixes this. After every resume it
starts a transient unit. The unit probes every HDMI port once, then probes the
panel (`HDMI-A-2`) once a second until it reports `connected`, for up to 15 s. To do it by hand:

```bash
cat /sys/class/drm/card1-HDMI-A-2/status                  # "disconnected" = this bug
echo detect | sudo tee /sys/class/drm/card1-HDMI-A-2/status
journalctl -b -u argon-oneup-hdmi-redetect                # what the hook did
```

## License

Everything in this directory (overlay, logind drop-in, resume hook and
scripts) is licensed under the GNU General Public License, version 2 only
(`GPL-2.0-only`), the same license as the Linux kernel. See [LICENSE](LICENSE).
