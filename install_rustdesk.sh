#!/usr/bin/env bash
# Before using the user needs to run the following:

#  sed -i 's/\r$//' install_rustdesk.*
#  chmod +x install_rustdesk.sh
#  ./install_rustdesk.sh <ID> <password>



set -euo pipefail

# Default settings used if install_rustdesk.ini is absent
ID_SERVER=""
RELAY_SERVER=""
KEY=""
ENABLE_REMOTE_CONFIGURATION_MODIFICATION="off"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INI_FILE="$SCRIPT_DIR/install_rustdesk.ini"

if [ "$EUID" -eq 0 ]; then
    echo "Please run this script as a normal user, not with sudo."
    exit 1
fi

if [ "$#" -ne 2 ]; then
    echo "Usage: $0 <STATION_NAME> <RUSTDESK_PASSWORD>"
    echo "Example: $0 NZ0014 'your-password'"
    exit 1
fi

STATION="$1"
RD_PASSWORD="$2"

echo "Checking sudo access..."
sudo -v

echo "This software will allow remote users to access this machine. Do you want to continue (Y/N)"
read -r ANSWER
case "$ANSWER" in
    Y|y) ;;
    *) echo "Installation cancelled."; exit 0 ;;
esac

CODENAME="$(. /etc/os-release && echo "${VERSION_CODENAME:-unknown}")"
OS_ID="$(. /etc/os-release && echo "${ID:-unknown}")"

if [ "$CODENAME" = "buster" ]; then
    echo "Buster detected. Configuring legacy Raspbian repository..."

    SOURCES_FILE="/etc/apt/sources.list"

    # Back up the original sources.list once
    if [ ! -f "${SOURCES_FILE}.bak" ]; then
        sudo cp "$SOURCES_FILE" "${SOURCES_FILE}.bak"
    fi

    # Comment out obsolete active Raspbian repository lines
    sudo sed -i \
        '/^[[:space:]]*deb[[:space:]].*raspbian\.raspberrypi\.org/s/^/#/' \
        "$SOURCES_FILE"

    # Add the legacy Buster repository if it is not already present
    if ! grep -Eq '^[[:space:]]*deb[[:space:]]+http://legacy\.raspbian\.org/raspbian/[[:space:]]+buster[[:space:]]+main[[:space:]]+contrib[[:space:]]+non-free[[:space:]]+rpi([[:space:]]|$)' "$SOURCES_FILE"; then
        sudo tee -a "$SOURCES_FILE" >/dev/null <<'EOF'

# Legacy Raspbian Buster repository
deb http://legacy.raspbian.org/raspbian/ buster main contrib non-free rpi
#deb-src http://legacy.raspbian.org/raspbian/ buster main contrib non-free rpi
EOF
    fi

    echo "Updating package lists using the legacy Buster repository..."
    sudo apt-get update
    echo "Buster repository configuration updated."
fi

if [ -f "$INI_FILE" ]; then
    echo "Reading settings from $INI_FILE..."

    while IFS='=' read -r key value || [ -n "$key$value" ]; do
        value="${value%$'\r'}"
        key="$(echo "$key" | xargs)"
        value="$(echo "$value" | sed "s/^['\"]//; s/['\"]$//" | xargs)"

        case "$key" in
            ID_SERVER) ID_SERVER="$value" ;;
            RELAY_SERVER) RELAY_SERVER="$value" ;;
            KEY) KEY="$value" ;;
            ENABLE_REMOTE_CONFIGURATION_MODIFICATION)
                ENABLE_REMOTE_CONFIGURATION_MODIFICATION="$value"
                ;;
        esac
    done < "$INI_FILE"
else
    echo "No install_rustdesk.ini found; using default settings."
fi

case "${ENABLE_REMOTE_CONFIGURATION_MODIFICATION,,}" in
    on|yes|true|1|y)
        ALLOW_REMOTE_CONFIG_MODIFICATION="Y"
        ;;
    *)
        ALLOW_REMOTE_CONFIG_MODIFICATION="N"
        ;;
esac

# Newer RustDesk builds on Ubuntu and Trixie require live option updates.
# Keep the proven legacy TOML procedure for Buster and other systems.
USE_LIVE_OPTIONS=0
if [ "$OS_ID" = "ubuntu" ] || [ "$CODENAME" = "trixie" ]; then
    USE_LIVE_OPTIONS=1
fi

add_default_port_if_missing() {
    local value="$1"
    local port="$2"

    if [ -z "$value" ]; then
        echo ""
    elif [[ "$value" == *:* ]]; then
        echo "$value"
    else
        echo "${value}:${port}"
    fi
}

if ! command -v curl >/dev/null 2>&1; then
    sudo apt-get update
    sudo apt-get install -y curl ca-certificates python3
fi

ARCH="$(dpkg --print-architecture)"

case "$ARCH" in
    amd64)
        WANT_ARCH_REGEX='(x86_64|amd64)'
        ;;
    arm64)
        WANT_ARCH_REGEX='(aarch64|arm64)'
        ;;
    armhf)
        WANT_ARCH_REGEX='(armv7|armhf)'
        ;;
    *)
        echo "Unsupported package architecture: $ARCH"
        exit 1
        ;;
esac

echo "Detected package architecture: $ARCH"

if [ -f /etc/debian_version ]; then
    PKG_EXT="deb"
    INSTALL_CMD="sudo apt install -y"
elif [ -f /etc/redhat-release ]; then
    PKG_EXT="rpm"
    INSTALL_CMD="sudo yum localinstall -y"
elif command -v pacman >/dev/null 2>&1; then
    PKG_EXT="pkg.tar.zst"
    INSTALL_CMD="sudo pacman -U --noconfirm"
else
    echo "Unsupported Linux distribution for automatic install."
    exit 1
fi

TMPDIR="$(mktemp -d)"
cd "$TMPDIR"

# Raspberry Pi OS Buster ARMHF needs a Buster-compatible RustDesk 1.4.8
# build plus PipeWire 0.2 packages. These known-good packages are retained
# in RMS-Utils because current RustDesk ARMv7 packages require dependencies
# that are not available from the Buster repositories.
BUSTER_PACKAGE_BASE="https://raw.githubusercontent.com/pmcke/RMS-Utils/main/Rustdesk_packages_for_Buster"

if [ "$CODENAME" = "buster" ] && [ "$ARCH" = "armhf" ]; then
    echo "Buster ARMHF detected. Using known-good RustDesk 1.4.8 packages..."

    BUSTER_PACKAGES=(
        "libpipewire-0.2-1_0.2.5-1_armhf.deb"
        "gstreamer1.0-pipewire_0.2.5-1_armhf.deb"
        "rustdesk_1.4.8_buster_armhf.deb"
    )

    for pkg in "${BUSTER_PACKAGES[@]}"; do
        echo "Downloading $pkg..."
        curl -fL --retry 3 --retry-delay 2 -o "$pkg" "$BUSTER_PACKAGE_BASE/$pkg"
    done

    echo "Installing Buster-compatible RustDesk packages..."
    sudo apt install -y --allow-downgrades \
        ./libpipewire-0.2-1_0.2.5-1_armhf.deb \
        ./gstreamer1.0-pipewire_0.2.5-1_armhf.deb \
        ./rustdesk_1.4.8_buster_armhf.deb

    ASSET_URL=""
else
    echo "Finding latest RustDesk release..."
    ASSET_URL="$(
    python3 - <<PY
import json, re, urllib.request

arch_re = re.compile(r"$WANT_ARCH_REGEX", re.I)
ext = "$PKG_EXT"

data = json.load(
    urllib.request.urlopen("https://api.github.com/repos/rustdesk/rustdesk/releases/latest")
)

for asset in data["assets"]:
    name = asset["name"]
    if name.endswith(ext) and arch_re.search(name):
        if "suse" not in name.lower():
            print(asset["browser_download_url"])
            break
PY
    )"
fi

if [ "$CODENAME" != "buster" ] || [ "$ARCH" != "armhf" ]; then
    if [ -z "$ASSET_URL" ]; then
        echo "Could not find a RustDesk $PKG_EXT package for architecture $ARCH."
        exit 1
    fi

    PKG_FILE="$(basename "$ASSET_URL")"
    echo "Downloading $PKG_FILE..."
    curl -fL --retry 3 --retry-delay 2 -o "$PKG_FILE" "$ASSET_URL"

    echo "Installing RustDesk..."
    $INSTALL_CMD "./$PKG_FILE"
fi

USER_CONFIG_DIR="$HOME/.config/rustdesk"
ROOT_CONFIG_DIR="/root/.config/rustdesk"

mkdir -p "$USER_CONFIG_DIR"
sudo mkdir -p "$ROOT_CONFIG_DIR"

if [ "$USE_LIVE_OPTIONS" -eq 0 ]; then
echo "Writing RustDesk server settings..."

cat > "$USER_CONFIG_DIR/RustDesk2.toml" <<EOF
rendezvous_server = '$ID_SERVER'
nat_type = 1
serial = 0

[options]
custom-rendezvous-server = '$ID_SERVER'
relay-server = '$RELAY_SERVER'
key = '$KEY'
allow-remote-config-modification = '$ALLOW_REMOTE_CONFIG_MODIFICATION'
EOF

sudo cp "$USER_CONFIG_DIR/RustDesk2.toml" "$ROOT_CONFIG_DIR/RustDesk2.toml"

fi

echo "Starting RustDesk service so it creates RustDesk.toml..."
sudo systemctl enable --now rustdesk
sleep 20

echo "Stopping RustDesk service while applying station ID..."
sudo systemctl stop rustdesk

ROOT_TOML="$ROOT_CONFIG_DIR/RustDesk.toml"
sudo touch "$ROOT_TOML"

echo "Setting RustDesk ID to $STATION in $ROOT_TOML..."

sudo python3 - "$ROOT_TOML" "$STATION" <<'PY'
import sys
from pathlib import Path

path = Path(sys.argv[1])
station = sys.argv[2]

text = path.read_text()
lines = text.splitlines()

done = False
new_lines = []

for line in lines:
    stripped = line.strip()
    if stripped.startswith("enc_id =") or stripped.startswith("id ="):
        new_lines.append(f"id = '{station}'")
        done = True
    else:
        new_lines.append(line)

if not done:
    new_lines.insert(0, f"id = '{station}'")

path.write_text("\n".join(new_lines) + "\n")
PY

echo "Starting RustDesk service..."
sudo systemctl start rustdesk

echo "Waiting for RustDesk to initialise..."
RUSTDESK_READY=0
for attempt in {1..12}; do
    if sudo rustdesk --get-id >/dev/null 2>&1; then
        RUSTDESK_READY=1
        echo "RustDesk is ready."
        break
    fi

    echo "RustDesk not ready yet; retrying in 5 seconds..."
    sleep 5
done

if [ "$RUSTDESK_READY" -ne 1 ]; then
    echo "WARNING: RustDesk did not report ready status within 60 seconds."
    echo "Continuing with password configuration anyway."
fi

# Apply settings through the running service, as tested on Trixie 1.5.5.
EXPECTED_ID_SERVER="$(add_default_port_if_missing "$ID_SERVER" "21116")"
EXPECTED_RELAY_SERVER="$(add_default_port_if_missing "$RELAY_SERVER" "21117")"

verify_option() {
    local name="$1" expected="$2" actual
    if ! actual="$(sudo rustdesk --option "$name")"; then
        echo "ERROR: Could not read RustDesk option $name." >&2
        return 1
    fi
    if [ "$actual" != "$expected" ]; then
        echo "ERROR: RustDesk option $name does not match the requested setting." >&2
        return 1
    fi
}

verify_live_options() {
    local failed=0
    verify_option custom-rendezvous-server "$EXPECTED_ID_SERVER" || failed=1
    verify_option relay-server "$EXPECTED_RELAY_SERVER" || failed=1
    verify_option key "$KEY" || failed=1
    verify_option allow-remote-config-modification "$ALLOW_REMOTE_CONFIG_MODIFICATION" || failed=1
    return "$failed"
}

apply_live_options() {
    local attempt
    for attempt in {1..5}; do
        echo "Applying RustDesk server settings (attempt $attempt of 5)..."
        if sudo rustdesk --option custom-rendezvous-server "$EXPECTED_ID_SERVER" &&
           sudo rustdesk --option relay-server "$EXPECTED_RELAY_SERVER" &&
           sudo rustdesk --option key "$KEY" &&
           sudo rustdesk --option allow-remote-config-modification "$ALLOW_REMOTE_CONFIG_MODIFICATION" &&
           verify_live_options; then
            echo "RustDesk server settings verified."
            return 0
        fi
        sleep 5
    done
    echo "ERROR: RustDesk server settings could not be applied and verified." >&2
    return 1
}

if [ "$USE_LIVE_OPTIONS" -eq 1 ]; then
    apply_live_options
fi

set_rustdesk_password() {
    local output
    local rc

    for attempt in 1 2 3 4 5 6 7 8 9 10; do
        echo "Password attempt $attempt of 10..."

        # Some RustDesk builds can return a successful shell status even when
        # the local IPC connection fails.  Capture and verify the output rather
        # than trusting the exit status alone.
        set +e
        output="$(sudo rustdesk --password "$RD_PASSWORD" 2>&1)"
        rc=$?
        set -e

        echo "$output"

        if [ "$rc" -eq 0 ] && echo "$output" | grep -q "Done!"; then
            echo "RustDesk permanent password successfully set."
            return 0
        fi

        echo "RustDesk password was not confirmed as set."
        echo "Waiting 5 seconds before retrying..."
        sleep 5
    done

    return 1
}

echo "Setting RustDesk permanent password..."
PASSWORD_SET=0

if set_rustdesk_password; then
    echo "Restarting RustDesk to ensure the password survives initial configuration..."
    sudo systemctl restart rustdesk

    echo "Waiting for RustDesk after restart..."
    RUSTDESK_READY=0
    for attempt in {1..12}; do
        if sudo rustdesk --get-id >/dev/null 2>&1; then
            RUSTDESK_READY=1
            echo "RustDesk is ready after restart."
            break
        fi

        echo "RustDesk not ready yet; retrying in 5 seconds..."
        sleep 5
    done

    echo "Re-applying RustDesk permanent password after restart..."
    if set_rustdesk_password; then
        PASSWORD_SET=1
    fi
fi

if [ "$PASSWORD_SET" -ne 1 ]; then
    echo "ERROR: RustDesk installed, but the permanent password could not be confirmed."
    echo "You can set it manually with:"
    echo "sudo rustdesk --password '<password>'"
    exit 1
fi

if [ "$USE_LIVE_OPTIONS" -eq 1 ]; then
    echo "Verifying RustDesk server settings after the service restart..."
    verified=0
    for attempt in {1..5}; do
        if verify_live_options; then
            verified=1
            break
        fi
        sleep 5
    done
    if [ "$verified" -ne 1 ]; then
        echo "ERROR: RustDesk server settings did not survive the restart." >&2
        exit 1
    fi
    echo "All four RustDesk server settings survived the restart."
fi

# On Raspberry Pi OS Trixie with labwc/Wayland, avoid the interactive
# screen chooser which blocks unattended RustDesk access on headless Pis.
# Only configure this when an active Wayland output can be identified.
configure_wayland_screencast() {
    local output_info output_name portal_dir portal_file

    if [ "$CODENAME" != "trixie" ]; then
        return 0
    fi
    if ! command -v wlr-randr >/dev/null 2>&1; then
        echo "Wayland capture: wlr-randr not installed; skipping automatic configuration."
        return 0
    fi

    # SSH and non-graphical shells often lack these session variables.
    # Use the usual per-user runtime directory to query the running compositor.
    if [ -z "${XDG_RUNTIME_DIR:-}" ] && [ -d "/run/user/$(id -u)" ]; then
        export XDG_RUNTIME_DIR="/run/user/$(id -u)"
    fi
    if [ -z "${WAYLAND_DISPLAY:-}" ]; then
        for socket in "${XDG_RUNTIME_DIR:-/nonexistent}"/wayland-*; do
            [ -S "$socket" ] || continue
            export WAYLAND_DISPLAY="${socket##*/}"
            break
        done
    fi

    output_info="$(wlr-randr 2>/dev/null)" || {
        echo "Wayland capture: cannot query an active Wayland display; skipping."
        echo "Once the desktop is running, configure the portal manually."
        return 0
    }

    # Prefer an enabled headless output, otherwise the first enabled output.
    output_name="$(printf '%s\n' "$output_info" | awk '
        /^[^[:space:]]/ { name=$1 }
        /^[[:space:]]+Enabled: yes/ {
            if (name ~ /^NOOP-/) { selected=name; exit }
            if (first == "") first=name
        }
        END { if (selected != "") print selected; else if (first != "") print first }
    ' | head -n 1)"
    if [ -z "$output_name" ]; then
        echo "Wayland capture: no enabled output found; skipping configuration."
        return 0
    fi

    portal_dir="$HOME/.config/xdg-desktop-portal-wlr"
    portal_file="$portal_dir/config"
    mkdir -p "$portal_dir"
    if [ -f "$portal_file" ]; then
        cp -p "$portal_file" "${portal_file}.bak.$(date +%Y%m%d%H%M%S)"
    fi
    printf '[screencast]\nchooser_type=none\noutput_name=%s\n' "$output_name" > "$portal_file"
    echo "Wayland capture: configured automatic selection of $output_name in $portal_file"

    # Restart only the portal services, never the desktop or camera software.
    if systemctl --user restart xdg-desktop-portal-wlr xdg-desktop-portal; then
        echo "Wayland capture: portal services restarted."
    else
        echo "WARNING: Could not restart user portal services; configuration will apply when they next start."
    fi
}

configure_wayland_screencast

echo "RustDesk install/config complete."
echo "Station: $STATION"
echo "ID server: $ID_SERVER"
echo "Relay server: $RELAY_SERVER"
echo "Remote configuration modification: $ENABLE_REMOTE_CONFIGURATION_MODIFICATION"
if [ "$USE_LIVE_OPTIONS" -eq 1 ]; then
    echo "Verified option ID server: $EXPECTED_ID_SERVER"
    echo "Verified option relay server: $EXPECTED_RELAY_SERVER"
fi
echo "RustDesk ID:"
sudo rustdesk --get-id || true

echo
echo "RustDesk may re-encrypt the station ID as enc_id after startup."
echo "If the RustDesk GUI shows the station name, the ID setting worked."
