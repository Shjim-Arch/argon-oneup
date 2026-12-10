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

`setup` prints these hints when it detects `xfce4-power-manager`.

### Screen locking and suspend (XFCE)

Manual locking works: the panel's power menu → **Lock Screen**, or `Ctrl+Alt+L`,
asks `xfce4-session` to run its `LockCommand`, so point that at the
screensaver:

```bash
xfconf-query -c xfce4-session -p /general/LockCommand \
  -n -t string -s 'xfce4-screensaver-command --lock'
```

The lock window can be black (or still show the old desktop) until there is
input, so move the touchpad or press a key to bring up the password box. The
same is true after resume.

Do **not** enable "Lock Screen with System Sleep"
(`/lock/sleep-activation`). On this device `xfce4-screensaver` keeps its input
grab across resume but loses the password dialog: the screen stays black or
shows the desktop, the cursor may still move, but keys and clicks go nowhere
and there is no box to type into. Recover with:

```bash
DISPLAY=:0 xfce4-screensaver-command --deactivate
```

or, if that does not help, kill the daemon:

```bash
pkill -f '[x]fce4-screensaver'
```

A long resume can leave the screensaver unable to start its dialog at all;
restarting the graphical session (`rc-service lightdm restart`) restores it.
If the daemon is not running, lock requests silently do nothing (the panel
entry looks broken). It is started at login by the Xfce autostart; to start it
in the current session open the screensaver once or run `xfce4-screensaver`
inside the session.

Keep the idle saver and lock-on-sleep disabled, and keep manual locking:

```bash
for p in /saver/enabled /saver/idle-activation/enabled \
         /lock/sleep-activation; do
  xfconf-query -c xfce4-screensaver -p "$p" -n -t bool -s false
done
xfconf-query -c xfce4-screensaver -p /lock/enabled -n -t bool -s true
xset s off     # clear the 5 min X idle timeout for the current session
```

These are xfconf settings (not GSettings), so `xfconf-query` needs the session
bus: `DISPLAY`, `XAUTHORITY` and `DBUS_SESSION_BUS_ADDRESS`.

`xfce4-screensaver` counts suspended time as idle. With the idle saver
enabled it starts its saver window about a second after resume, grabs the
keyboard and pointer, and can leave the desktop visible and unresponsive;
typing "blind" at the hidden dialog shows up as
`pam_unix(xfce4-screensaver:auth)` failures in `/var/log/messages`.

Workflow that works:

1. Lock first: panel → Lock Screen, or `Ctrl+Alt+L`.
2. Nudge the pointer until the password box is visible, then close the lid.
3. Wake with the **power button** — opening the lid alone may not wake it.
4. Move the touchpad to show the password box and unlock.

The lock survives suspend, and the keyboard and touchpad work after
unlocking.

Do not use `dm-tool lock` as the locker on this LightDM build: it fails with
`Failed to lock seat`.

If input dies after resume, check this first:

```bash
pgrep -af xfce4-screensaver     # saver/dialog while the desktop looks normal?
pkill -f '[x]fce4-screensaver'  # input returns without restarting X
```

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
