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

`setup` and `remove` run as root from this checkout, so they refuse a tree
owned by an account other than root or the user who invoked `sudo`/`doas`
(a third party could have changed the scripts). Override deliberately with
`ARGON_ONEUP_FOREIGN_CHECKOUT=1`.

If the vendor `argononeupd` service is installed, disable it. It claims GPIO27
and blocks the overlay.

### Boot layout and logind

`setup` detects the boot layout and the logind implementation:

- Raspberry Pi OS / Debian / Ubuntu: overlay in `/boot/firmware/overlays/`,
  `dtoverlay=` in `/boot/firmware/config.txt`
- Arch Linux ARM / Fedora: overlay in `/boot/overlays/`, `dtoverlay=` in
  `/boot/config.txt`
- Alpine: overlay in `/boot/overlays/`, `dtoverlay=` in `/boot/usercfg.txt`
- systemd: drop-in in `/etc/systemd/logind.conf.d/`, sleep hook in
  `/usr/lib/systemd/system-sleep/`, and the pre-sleep lock unit
  `argon-oneup-lid-lock.service` in `/etc/systemd/system/`
- elogind (Alpine): settings appended to `/etc/elogind/logind.conf`, sleep hook
  in `/etc/elogind/system-sleep/` (no systemd unit is installed)

The sleep hook locks the desktop session before suspend, and on resume probes
the panel and rebuilds the lock (see [Screen locking](#screen-locking-xfce)).
How the pre-suspend lock is taken depends on the init system, because systemd
freezes `user.slice` before it runs the sleep hooks while elogind/OpenRC does
not. `setup` checks `/run/systemd/system` and, on systemd only, installs and
enables the pre-sleep lock unit; the Alpine/elogind path is unchanged.

If you are updating from an older checkout on systemd, re-run `sudo ./setup`
so the unit is installed. Without it the session is not locked before suspend.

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

### Screen locking (XFCE)

Manual locking works: the panel's power menu → **Lock Screen**, or `Ctrl+Alt+L`,
asks `xfce4-session` to run its `LockCommand`, so point that at the
screensaver:

```bash
xfconf-query -c xfce4-session -p /general/LockCommand \
  -n -t string -s 'xfce4-screensaver-command --lock'
```

The sleep hook then does the rest, so closing the lid is enough:

1. Before suspending it locks the session (the session manager runs
   `LockCommand`) and opens the password dialog.
2. After resuming it waits for the internal panel to come back in X, restarts
   `xfce4-screensaver`, locks again, and opens the dialog.
3. It checks that the password box is really on screen, and looks again five
   seconds later. A running `xfce4-screensaver-dialog` process is not enough:
   the window can stay unmapped at 10x10. The check walks the window tree
   (`x-dialog-visible.py`, needs `python3`). While checking it keeps sending
   `SimulateUserActivity`, because the dialog is only mapped once the saver sees
   activity — without that the box stayed hidden until the user moved the
   touchpad, and the desktop flickered as each retry restarted the daemon. A
   lock whose box is not visible is rebuilt, up to three attempts.

#### systemd and elogind use different pre-suspend paths

`setup` and the hook both check `/run/systemd/system`:

- **elogind (Alpine, OpenRC):** the `pre` sleep hook locks the session. This
  is the path that was tested on the device and it is unchanged.
- **systemd:** `systemd-sleep` freezes `user.slice` *before* it runs the hooks
  in `system-sleep/`, so the hook cannot reach the session bus there — every
  D-Bus call waits for its timeout, the lock never happens, and suspend is
  delayed. `setup` therefore installs and enables
  `argon-oneup-lid-lock.service`, a oneshot unit ordered
  `Before=sleep.target` (and so before the freeze). It runs the same hook with
  the `lock` command. On systemd the `pre` hook only logs that the unit has
  already handled it.

To check the systemd unit:

```bash
systemctl status argon-oneup-lid-lock.service
systemctl show -p Before argon-oneup-lid-lock.service    # contains sleep.target
journalctl -b -t argon-oneup | grep 'locked before suspend'
```

`./remove` disables and deletes the unit. On elogind it is never installed.

To use the machine: wake with the **power button** and unlock. The hook keeps
poking the saver while it looks for the password box, so the box normally
appears on its own; if the screen still looks black or shows the desktop, move
the touchpad once. The lock window is not always painted until there is input,
so that first moment is normal.

Restarting the screensaver on resume is not cosmetic. Closing the lid
disconnects the internal panel, and `xfce4-screensaver` builds its windows for
the monitor layout at lock time. The old windows come back with stale
geometry: the password dialog is gone, but the saver window still holds the
keyboard and pointer grab, so the desktop looks unlocked (or black) and
ignores keys and clicks. A freshly started daemon, after X reports the panel
again, gets it right.

The same thing happens if the daemon is not restarted at all: the dialog
window stays unmapped at 10x10 while the saver keeps the grab. The desktop
looks normal, clicks and keys go nowhere, and typing the password anyway still
logs you in, because the daemon feeds keystrokes to that hidden dialog. If you
ever see that, the screensaver was not restarted — check for
`no visible lock box after resume` in the log.

Do **not** enable "Lock Screen with System Sleep"
(`/lock/sleep-activation`). That path keeps the input grab but loses the
dialog with no rebuild afterwards. The sleep hook replaces it.

Keep the idle saver off, and leave locking to the panel, `Ctrl+Alt+L` and the
sleep hook:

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

If the session ever ends up locked and unresponsive, get input back with:

```bash
DISPLAY=:0 xfce4-screensaver-command --deactivate   # or:
pkill -f '[x]fce4-screensaver'
```

The desktop returns unlocked; lock again before walking away. The next
suspend rebuilds a clean lock. A long-running session can also leave the
daemon unable to start its dialog at all; restarting the graphical session
(`rc-service lightdm restart`) restores it.

If the daemon is not running, lock requests silently do nothing (the panel
entry looks broken). It is started at login by the Xfce autostart; to start it
in the current session open the screensaver once or run `xfce4-screensaver`
inside the session.

Three implementation details matter if you script locking yourself:

- The hook runs as root, and root cannot open a connection to this session
  bus (dbus rejects it during authentication). It runs `dbus-send` as the
  session user instead: with `su` on elogind, and with `setpriv` on systemd
  (so the helper stays in the pre-lock unit's cgroup).
- `dbus-send` needs `--print-reply` here. Without it the message is sent on a
  connection that closes immediately and the daemon never receives it.
- The D-Bus calls are bounded with `timeout 5` when `timeout(1)` is available,
  so a wedged bus fails the lock attempt instead of delaying suspend.

Do not use `dm-tool lock` as the locker on this LightDM build: it fails with
`Failed to lock seat`.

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
| `system-sleep/argon-oneup-hdmi-redetect` | Installed to `/usr/lib/systemd/system-sleep/` (systemd) or `/etc/elogind/system-sleep/` (elogind); locks the session before suspend, and after resume re-probes the HDMI connectors and rebuilds the lock (see below) |
| `systemd/argon-oneup-lid-lock.service` | systemd only: oneshot unit ordered `Before=sleep.target`, installed to `/etc/systemd/system/` and enabled on `sleep.target`; runs the hook with `lock` before systemd freezes `user.slice`. Not installed on elogind |
| `system-sleep/x-dialog-visible.py` | Installed next to the sleep hook; tells "password box on screen" from "dialog process exists but its window is unmapped". Used only if `python3` is present |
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

The `argon-oneup-hdmi-redetect` hook fixes this. On resume it starts a
detached probe loop (a transient unit under systemd), probes every HDMI port
once, then probes the panel (`HDMI-A-2`) once a second until it reports
`connected`, for up to 15 s (and up to two more minutes if the lid is still
closed). Once X also lists `HDMI-2` as connected, it restarts
`xfce4-screensaver` and locks the session again, then checks that the password
box is really on screen (not just that the dialog process exists) and that it
is still there five seconds later. While checking it keeps sending
`SimulateUserActivity`: the saver only maps the dialog after it sees activity,
and the session manager never produces any. Each step is logged with the
`argon-oneup` tag:

```bash
grep argon-oneup /var/log/messages        # elogind / Alpine
journalctl -t argon-oneup                 # systemd
```

Typical successful cycle:

```
session c4: locked before suspend
card1-HDMI-A-2: re-detected after resume
session c4: locked after resume (attempt 1)
```

To do the re-detect by hand:

```bash
cat /sys/class/drm/card1-HDMI-A-2/status                  # "disconnected" = this bug
echo detect | sudo tee /sys/class/drm/card1-HDMI-A-2/status
sudo /etc/elogind/system-sleep/argon-oneup-hdmi-redetect run
```

## License

Everything in this directory (overlay, logind drop-in, sleep hook and
scripts) is licensed under the GNU General Public License, version 2 only
(`GPL-2.0-only`), the same license as the Linux kernel. See [LICENSE](LICENSE).
