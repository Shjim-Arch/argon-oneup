#!/usr/bin/env bash

set -euo pipefail

ONEUP_MODULE_NAME="oneUpPower"
ONEUP_MODPROBE_CONF="/etc/modprobe.d/${ONEUP_MODULE_NAME}.conf"
ONEUP_MODULES_LOAD_CONF="/etc/modules-load.d/${ONEUP_MODULE_NAME}.conf"
ONEUP_ETC_MODULES="/etc/modules"
ONEUP_OVERLAY_DIR="/boot/overlays"
ONEUP_CONFIG_TXT="/boot/config.txt"

detect_distro() {
    local id_like=""

    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        source /etc/os-release
        DISTRO_ID="${ID:-unknown}"
        DISTRO_PRETTY_NAME="${PRETTY_NAME:-$DISTRO_ID}"
        id_like="${ID_LIKE:-}"
    else
        DISTRO_ID="unknown"
        DISTRO_PRETTY_NAME="unknown"
    fi

    case "$DISTRO_ID $id_like" in
        *fedora*|*rhel*|*centos*|*rocky*|*almalinux*)
            DISTRO_FAMILY="fedora"
            ;;
        *raspbian*|*debian*|*ubuntu*)
            DISTRO_FAMILY="debian"
            ;;
        *alpine*)
            DISTRO_FAMILY="alpine"
            ;;
        *arch*)
            DISTRO_FAMILY="arch"
            ;;
        *)
            DISTRO_FAMILY="unknown"
            ;;
    esac
}

# Select the Raspberry Pi boot layout for the detected distribution.
#
# Raspberry Pi OS / Debian / Ubuntu keep the firmware files under
# /boot/firmware.  Arch, Alpine and Fedora mount the boot partition at /boot,
# use /boot/overlays, and read the user configuration from config.txt (Arch,
# Fedora) or usercfg.txt (Alpine).
detect_boot_paths() {
    detect_distro

    case "$DISTRO_FAMILY" in
        alpine)
            ONEUP_OVERLAY_DIR="/boot/overlays"
            ONEUP_CONFIG_TXT="/boot/usercfg.txt"
            ;;
        fedora)
            ONEUP_OVERLAY_DIR="/boot/overlays"
            ONEUP_CONFIG_TXT="/boot/config.txt"
            ;;
        arch)
            ONEUP_OVERLAY_DIR="/boot/overlays"
            ONEUP_CONFIG_TXT="/boot/config.txt"
            ;;
        *)
            # Newer Raspberry Pi OS / Ubuntu use /boot/firmware; older
            # Raspberry Pi OS keeps config.txt directly in /boot.
            if [[ -d /boot/firmware ]]; then
                ONEUP_OVERLAY_DIR="/boot/firmware/overlays"
                ONEUP_CONFIG_TXT="/boot/firmware/config.txt"
            else
                ONEUP_OVERLAY_DIR="/boot/overlays"
                ONEUP_CONFIG_TXT="/boot/config.txt"
            fi
            ;;
    esac
}

# Remove files written by older versions of these scripts that assumed the
# Debian /boot/firmware layout.  On Arch, Alpine and Fedora the firmware does
# not read that path, so a stale copy there is misleading (and the overlay may
# not load).  Only remove our own artifacts.
cleanup_legacy_boot_paths() {
    local legacy_overlay="/boot/firmware/overlays/argon-oneup-battery.dtbo"
    local legacy_config="/boot/firmware/config.txt"

    if [[ "$ONEUP_OVERLAY_DIR" == "/boot/firmware/overlays" ]]; then
        return 0
    fi

    if [[ -f "$legacy_overlay" ]]; then
        echo "Removing legacy overlay from $legacy_overlay"
        sudo rm -f "$legacy_overlay"
    fi

    if [[ -f "$legacy_config" ]]; then
        if grep -qF "dtoverlay=argon-oneup-battery" "$legacy_config"; then
            echo "Removing legacy dtoverlay line from $legacy_config"
            sudo sed -i '/dtoverlay=argon-oneup-battery/d' "$legacy_config"
        fi
        if ! grep -q '[^[:space:]]' "$legacy_config"; then
            sudo rm -f "$legacy_config"
        fi
    fi

    if [[ -d /boot/firmware/overlays ]] &&
       [[ -z "$(ls -A /boot/firmware/overlays 2>/dev/null)" ]]; then
        sudo rmdir /boot/firmware/overlays 2>/dev/null || true
    fi
    if [[ -d /boot/firmware ]] &&
       [[ -z "$(ls -A /boot/firmware 2>/dev/null)" ]]; then
        sudo rmdir /boot/firmware 2>/dev/null || true
    fi
}

ensure_kernel_headers() {
    local kernel_release flavor meta apt_updated=0 headers_pkg
    kernel_release="$(uname -r)"

    detect_distro

    # On Raspberry Pi OS the versioned headers are pulled in by a flavor
    # metapackage (linux-headers-rpi-2712, linux-headers-rpi-v8, ...).  If that
    # metapackage is missing, headers stop tracking kernel updates and DKMS
    # autoinstall is skipped at upgrade time with "kernel headers for this
    # kernel do not seem to be installed" — the module is then absent after
    # rebooting into the new kernel.  Installing only the versioned headers
    # package fixes the current kernel but not the next update, so make sure
    # the metapackage itself is installed.
    if [[ "$DISTRO_FAMILY" == "debian" && "$kernel_release" == *"+rpt-rpi-"* ]]; then
        flavor="${kernel_release##*+rpt-}"
        meta="linux-headers-${flavor}"
        if ! dpkg-query -W -f '${Status}' "$meta" 2>/dev/null | grep -q 'install ok installed'; then
            echo "Headers metapackage ${meta} is not installed."
            echo "Installing it so kernel headers (and DKMS builds) follow future kernel updates..."
            sudo apt-get update
            apt_updated=1
            sudo apt-get install -y "$meta"
        fi
    fi

    if [[ -d "/lib/modules/${kernel_release}/build" ]]; then
        return 0
    fi

    case "$DISTRO_FAMILY" in
        debian)
            echo "Kernel headers for ${kernel_release} not found; installing linux-headers-${kernel_release}..."
            [[ "$apt_updated" -eq 1 ]] || sudo apt-get update
            sudo apt-get install -y "linux-headers-${kernel_release}"
            ;;
        arch)
            # Arch Linux ARM splits the headers into a package matching the
            # running kernel (linux-rpi-headers or linux-rpi-16k-headers).
            headers_pkg="linux-rpi-headers"
            if [[ "$kernel_release" == *-16k ]]; then
                headers_pkg="linux-rpi-16k-headers"
            fi
            if pacman -Si "$headers_pkg" >/dev/null 2>&1; then
                echo "Kernel headers for ${kernel_release} not found; installing ${headers_pkg}..."
                sudo pacman -S --needed --noconfirm "$headers_pkg"
            else
                echo "Kernel headers for ${kernel_release} not found; install the headers package matching your kernel (e.g. ${headers_pkg})." >&2
            fi
            ;;
        *)
            echo "Kernel headers for ${kernel_release} not found and automatic installation is not supported for ${DISTRO_PRETTY_NAME}." >&2
            ;;
    esac
}

module_install_path() {
    printf '/lib/modules/%s/kernel/drivers/power/supply/%s.ko\n' "$(uname -r)" "$ONEUP_MODULE_NAME"
}

module_autoload_path() {
    detect_distro
    case "$DISTRO_FAMILY" in
        fedora|arch)
            printf '%s\n' "$ONEUP_MODULES_LOAD_CONF"
            ;;
        *)
            printf '%s\n' "$ONEUP_ETC_MODULES"
            ;;
    esac
}

install_module_autoload() {
    local autoload_path
    autoload_path="$(module_autoload_path)"

    case "$autoload_path" in
        "$ONEUP_ETC_MODULES")
            if [[ ! -f "$ONEUP_ETC_MODULES" ]] || ! grep -qxF "$ONEUP_MODULE_NAME" "$ONEUP_ETC_MODULES"; then
                echo "Configuring module autoload via $ONEUP_ETC_MODULES"
                printf '%s\n' "$ONEUP_MODULE_NAME" >> "$ONEUP_ETC_MODULES"
            fi
            ;;
        "$ONEUP_MODULES_LOAD_CONF")
            echo "Configuring module autoload via $ONEUP_MODULES_LOAD_CONF"
            printf '%s\n' "$ONEUP_MODULE_NAME" > "$ONEUP_MODULES_LOAD_CONF"
            ;;
    esac
}

remove_module_autoload() {
    local autoload_path
    autoload_path="$(module_autoload_path)"

    case "$autoload_path" in
        "$ONEUP_ETC_MODULES")
            if [[ -f "$ONEUP_ETC_MODULES" ]]; then
                echo "Removing module autoload entry from $ONEUP_ETC_MODULES"
                sed -i "\:^${ONEUP_MODULE_NAME}\$:d" "$ONEUP_ETC_MODULES"
            fi
            ;;
        "$ONEUP_MODULES_LOAD_CONF")
            echo "Removing module autoload file $ONEUP_MODULES_LOAD_CONF"
            rm -f "$ONEUP_MODULES_LOAD_CONF"
            ;;
    esac
}

write_modprobe_config() {
    if [[ -f "$ONEUP_MODPROBE_CONF" ]]; then
        echo "Module config already exists at $ONEUP_MODPROBE_CONF — not overwriting."
        echo "  Current setting: $(grep . "$ONEUP_MODPROBE_CONF")"
    else
        echo "Writing default module config to $ONEUP_MODPROBE_CONF"
        printf 'options %s soc_shutdown=5\n' "$ONEUP_MODULE_NAME" > "$ONEUP_MODPROBE_CONF"
    fi
}

install_overlay() {
    local dtbo_src="${1:-argon-oneup-battery.dtbo}"

    detect_boot_paths

    if [[ ! -f "$dtbo_src" ]]; then
        echo "Warning: $dtbo_src not found; skipping overlay install."
        echo "Run ./setup first to compile the overlay."
        return 0
    fi

    sudo mkdir -p "$ONEUP_OVERLAY_DIR"
    sudo cp -vf "$dtbo_src" "$ONEUP_OVERLAY_DIR/"

    # Clean up copies written to /boot/firmware by older versions when the
    # active layout is /boot (Arch/Alpine/Fedora).
    cleanup_legacy_boot_paths

    if ! grep -qF "dtoverlay=argon-oneup-battery" "$ONEUP_CONFIG_TXT"; then
        printf 'dtoverlay=argon-oneup-battery\n' | sudo tee -a "$ONEUP_CONFIG_TXT" > /dev/null
        echo "Added dtoverlay=argon-oneup-battery to $ONEUP_CONFIG_TXT"
        echo "Note: the overlay takes effect after the next reboot."
    else
        echo "dtoverlay=argon-oneup-battery already present in $ONEUP_CONFIG_TXT"
    fi
}
