#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Shared helpers for lid/setup and lid/remove.

# Pick the Raspberry Pi boot layout used by this distribution.
# Read os-release defensively: a missing file must not abort setup under
# set -e, it just means we fall back to guessing from the directory layout.
detect_boot_paths() {
    local distro_id= distro_like=
    if [[ -r /etc/os-release ]]; then
        distro_id="$(. /etc/os-release 2>/dev/null; printf '%s' "${ID:-}")"
        distro_like="$(. /etc/os-release 2>/dev/null; printf '%s' "${ID_LIKE:-}")"
    fi

    case "$distro_id $distro_like" in
        *alpine*)
            OVERLAY_DIR=/boot/overlays
            CONFIG_TXT=/boot/usercfg.txt
            ;;
        *fedora*|*rhel*|*centos*|*rocky*|*almalinux*)
            OVERLAY_DIR=/boot/overlays
            CONFIG_TXT=/boot/config.txt
            ;;
        *)
            if [[ -d /boot/firmware ]]; then
                OVERLAY_DIR=/boot/firmware/overlays
                CONFIG_TXT=/boot/firmware/config.txt
            else
                OVERLAY_DIR=/boot/overlays
                CONFIG_TXT=/boot/config.txt
            fi
            ;;
    esac
}

# Pick the logind implementation and its configuration locations.
# /run/systemd/system is the same systemd-vs-elogind check the installed sleep
# hook uses at runtime (it cannot source this file).
detect_logind() {
    if [[ -d /run/systemd/system ]]; then
        LOGIND_KIND=systemd
        LOGIND_CONF_DIR=/etc/systemd/logind.conf.d
        LOGIND_CONF=/etc/systemd/logind.conf
        SLEEP_HOOK_DIR=/usr/lib/systemd/system-sleep
    elif command -v loginctl >/dev/null 2>&1; then
        LOGIND_KIND=elogind
        LOGIND_CONF_DIR=
        LOGIND_CONF=/etc/elogind/logind.conf
        SLEEP_HOOK_DIR=/etc/elogind/system-sleep
    else
        LOGIND_KIND=none
        LOGIND_CONF_DIR=
        LOGIND_CONF=
        SLEEP_HOOK_DIR=
    fi
}

# Delete the block written by setup from an elogind logind.conf.
strip_elogind_block() {
    local src=$1
    awk '
        /^# BEGIN argon-oneup-lid$/ { skip = 1; next }
        /^# END argon-oneup-lid$/   { skip = 0; next }
        !skip
    ' "$src"
}
