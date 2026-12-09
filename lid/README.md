# Argon ONE UP lid switch (suspend on lid close)

The lid sensor on the Argon ONE UP is wired to **GPIO27** (RP1). It reads low
when the lid is closed. This component exposes that pin to the kernel as a standard
`SW_LID` switch through a `gpio-keys` Device Tree overlay. systemd-logind
(and desktop power managers such as KDE PowerDevil) then suspend the system
when the lid is closed.

Suspend support requires a kernel/OS that provides suspend-to-RAM
(`cat /sys/power/state` must list `mem`).

> [!NOTE]
> On Alpine Linux the `linux-rpi` package is built with `CONFIG_SUSPEND`
> disabled, so `/sys/power/state` is empty and lid close cannot suspend.
> Rebuild the kernel with `CONFIG_SUSPEND=y` before expecting the lid switch
> to work. The overlay can be installed without it, but it will be inert.

## Install / remove

```bash
cd lid && sudo ./setup     # compile + install overlay and logind policy
sudo reboot
sudo ./remove              # undo; reboot afterwards
```

If the vendor `argononeupd` service is installed, disable it. It claims GPIO27
and blocks the overlay.

### Alpine Linux (elogind)

`setup` detects the boot layout and the logind implementation:

- Alpine: overlay in `/boot/overlays/`, `dtoverlay=` in `/boot/usercfg.txt`
- systemd: drop-in in `/etc/systemd/logind.conf.d/`, resume hook in
  `/usr/lib/systemd/system-sleep/`
- elogind (Alpine): settings appended to `/etc/elogind/logind.conf`, resume
  hook in `/etc/elogind/system-sleep/`

The resume hook uses `systemd-run` when available and otherwise detaches the
probe loop with `setsid`.

## Files

| File | Purpose |
|------|---------|
| `dts/argon-oneup-lid.dts` | Overlay: GPIO27 → `gpio-keys` `EV_SW`/`SW_LID`, pull-up, active-low |
| `logind.conf.d/argon-oneup-lid.conf` | Installed to `/etc/systemd/logind.conf.d/` (systemd) or appended to `/etc/elogind/logind.conf` (elogind); sets `HandleLidSwitch*=suspend` and `HoldoffTimeoutSec=5s` |
| `system-sleep/argon-oneup-hdmi-redetect` | Installed to `/usr/lib/systemd/system-sleep/` (systemd) or `/etc/elogind/system-sleep/` (elogind); re-probes the HDMI connectors after resume (see below) |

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
