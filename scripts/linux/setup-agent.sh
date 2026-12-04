#!/bin/sh

set -eu

# Repository ref
WAZUH_AGENT_REPO_VERSION=${WAZUH_AGENT_REPO_VERSION:-'1.8.4'}
if [ "${WAZUH_AGENT_REPO_VERSION}" = "main" ]; then
    WAZUH_AGENT_REPO_REF=${WAZUH_AGENT_REPO_REF:-"main"}
else
    WAZUH_AGENT_REPO_REF=${WAZUH_AGENT_REPO_REF:-"refs/tags/v${WAZUH_AGENT_REPO_VERSION}"}
fi

# Create a secure temporary directory for utilities
TMP_FOLDER="$(mktemp -d)"
trap 'rm -rf "$TMP_FOLDER"' EXIT

# Download utils.sh from repository
if ! curl --proto '=https' --tlsv1.2 -fsSL "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/${WAZUH_AGENT_REPO_REF}/scripts/shared/utils.sh" -o "$TMP_FOLDER/utils.sh"; then
    echo "Failed to download utils.sh"
    exit 1
fi

# Function to calculate SHA256 (cross-platform bootstrap)
calculate_sha256_bootstrap() {
    local file="$1"
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$file" | awk '{print $1}'
    else
        shasum -a 256 "$file" | awk '{print $1}'
    fi
    return 0
}

# 1. Download checksums
echo "Downloading checksums..."
if ! curl --proto '=https' --tlsv1.2 -fsSL "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/${WAZUH_AGENT_REPO_REF}/checksums.sha256" -o "$TMP_FOLDER/checksums.sha256"; then
    echo "Failed to download checksums.sha256"
    exit 1
fi
CHECKSUMS_FILE="$TMP_FOLDER/checksums.sha256"

# 2. Verify utils.sh integrity BEFORE sourcing it
EXPECTED_HASH=$(grep "scripts/shared/utils.sh" "$TMP_FOLDER/checksums.sha256" | awk '{print $1}')
ACTUAL_HASH=$(calculate_sha256_bootstrap "$TMP_FOLDER/utils.sh")

if [ -z "$EXPECTED_HASH" ] || [ "$EXPECTED_HASH" != "$ACTUAL_HASH" ]; then
    echo "Error: Checksum verification failed for utils.sh" >&2
    echo "Expected hash: $EXPECTED_HASH" >&2
    echo "Actual hash: $ACTUAL_HASH" >&2
    exit 1
fi

# 3. Source utils.sh only after verification
. "$TMP_FOLDER/utils.sh"

# ==============================================================================
# Default Configuration
# ==============================================================================
LOG_LEVEL=${LOG_LEVEL:-"INFO"}
APP_NAME=${APP_NAME:-"wazuh-cert-oauth2-client"}
WOPS_VERSION=${WOPS_VERSION:-"0.5.1"}
WAZUH_YARA_VERSION=${WAZUH_YARA_VERSION:-"0.4.2"}
WAZUH_SURICATA_VERSION=${WAZUH_SURICATA_VERSION:-"0.2.3"}
YARA_INSTALLATION_TYPE=${YARA_INSTALLATION_TYPE:-"desktop"}
SURICATA_ENGINE="suricata"

# Linux-specific OSSEC configuration path
OSSEC_PATH=${OSSEC_PATH:-"/var/ossec/etc"}
OSSEC_CONF_PATH=${OSSEC_CONF_PATH:-"$OSSEC_PATH/ossec.conf"}
AR_BIN_DIR=${AR_BIN_DIR:-"/var/ossec/active-response/bin"}

USER=${USER:-"root"}
GROUP=${GROUP:-"wazuh"}
LINUX_SCRIPT_PATH="scripts/linux/install.sh"

WAZUH_MANAGER=${WAZUH_MANAGER:-'wazuh.example.com'}
WAZUH_AGENT_VERSION=${WAZUH_AGENT_VERSION:-'4.14.6-1'}
WAZUH_AGENT_STATUS_VERSION=${WAZUH_AGENT_STATUS_VERSION:-'0.5.7'}
WAZUH_AGENT_NAME=${WAZUH_AGENT_NAME:-'test-agent-name'}


# Additional repo ref variables for other components
WAZUH_CERT_OAUTH2_REPO_REF=${WAZUH_CERT_OAUTH2_REPO_REF:-"refs/tags/v$WOPS_VERSION"}
WAZUH_YARA_REPO_REF=${WAZUH_YARA_REPO_REF:-"refs/tags/v$WAZUH_YARA_VERSION"}
WAZUH_SNORT_REPO_REF=${WAZUH_SNORT_REPO_REF:-"main"}
WAZUH_SURICATA_REPO_REF=${WAZUH_SURICATA_REPO_REF:-"refs/tags/v$WAZUH_SURICATA_VERSION"}
WAZUH_TRIVY_REPO_REF=${WAZUH_TRIVY_REPO_REF:-"main"}
WAZUH_AGENT_STATUS_REPO_REF=${WAZUH_AGENT_STATUS_REPO_REF:-"refs/tags/v$WAZUH_AGENT_STATUS_VERSION"}

# Installation choice variables
IDS_ENGINE=""
SURICATA_MODE=""
INSTALL_TRIVY="FALSE"
INSTALL_NETBIRD="FALSE"

cleanup() {
    # Remove temporary folder
    if [ -d "$TMP_FOLDER" ]; then
        rm -rf "$TMP_FOLDER"
    fi
}
trap cleanup EXIT

# Help function to display usage
help_message() {
    echo -e "${BOLD}Wazuh Agent Comprehensive Installation Script for Linux${NORMAL}"
    echo ""
    echo -e "${BOLD}DESCRIPTION:${NORMAL}"
    echo "  This script automates the full setup of a Wazuh agent and a suite of essential"
    echo "  security integrations on Linux. It installs core components automatically and lets you"
    echo "  configure the installation with your choice of optional tools."
    echo ""
    echo -e "  ${BLUE}CORE COMPONENTS (Always Installed):${NORMAL}"
    echo "    - Wazuh Agent: The core agent for monitoring and response."
    echo "    - Wazuh Cert OAuth2: Client for certificate-based authentication."
    echo "    - Wazuh Agent Status: Tool to monitor the agent's health."
    echo "    - Yara Integration: For malware detection using Yara rules."
    echo ""
    echo -e "  ${YELLOW}CONFIGURABLE COMPONENTS (User Choice):${NORMAL}"
    echo "    You must select ONE of the following Network Intrusion Detection Systems (NIDS)"
    echo "    and can optionally include a vulnerability scanner."
    echo ""
    echo -e "${BOLD}USAGE:${NORMAL}"
    echo "  ./setup-agent.sh [-s <mode> | -n] [-t] [-b] [-h]"
    echo ""
    echo -e "${BOLD}OPTIONS:${NORMAL}"
    echo -e "  ${YELLOW}-s <mode>${NORMAL}  Install ${BOLD}Suricata${NORMAL}. The <mode> must be 'ids' (detection) or 'ips' (prevention)."
    echo -e "              (Cannot be used with -n)"
    echo -e "  ${YELLOW}-n${NORMAL}         Install ${BOLD}Snort${NORMAL} as the NIDS engine."
    echo -e "              (Cannot be used with -s)"
    echo -e "  ${YELLOW}-t${NORMAL}         Optionally install ${BOLD}Trivy${NORMAL} for vulnerability scanning."
    echo -e "  ${YELLOW}-b${NORMAL}         Optionally install ${BOLD}NetBird${NORMAL} (VPN/mesh-network client) with its desktop UI/tray."
    echo "              An existing CLI-only NetBird install is repaired automatically."
    echo -e "  ${YELLOW}-h${NORMAL}         Display this help message and exit."
    echo ""
    echo -e "${BOLD}EXAMPLES:${NORMAL}"
    echo "  # Install all core components + Suricata (IDS mode) + Trivy:"
    echo "  ./setup-agent.sh -s ids -t"
    echo ""
    echo "  # Install all core components + Snort:"
    echo "  ./setup-agent.sh -n"
    echo ""
    echo "  # Install all core components + Suricata (IDS mode) + NetBird:"
    echo "  ./setup-agent.sh -s ids -b"
}

# ==============================================================================
# Argument Parsing
# ==============================================================================

# Provide a non-interactive default for NIDS selection (default: suricata)
default_nids=$SURICATA_ENGINE

while getopts "s:ntbh" opt; do
    case ${opt} in
        s)
            IDS_ENGINE=$SURICATA_ENGINE
            SURICATA_MODE=$(echo "$OPTARG" | tr '[:upper:]' '[:lower:]')
            if [ "$SURICATA_MODE" != "ids" ] && [ "$SURICATA_MODE" != "ips" ]; then
                error_message "Invalid mode for Suricata: '$OPTARG'. Must be 'ids' or 'ips'."
                help_message
                exit 1
            fi
            ;;
        n)
            IDS_ENGINE="snort"
            ;;
        t)
            INSTALL_TRIVY="TRUE"
            ;;
        b)
            INSTALL_NETBIRD="TRUE"
            ;;
        h)
            help_message
            exit 0
            ;;
        \?)
            error_message "Invalid option: -${OPTARG:-?}" >&2
            help_message
            exit 1
            ;;
        :)
            error_message "Option -${OPTARG:-?} requires an argument." >&2
            help_message
            exit 1
            ;;
        *)
            error_message "Unexpected option state: $opt" >&2
            help_message
            exit 1
            ;;
    esac
done

# Validate that Snort and Suricata are not chosen together
if [ -n "$SURICATA_MODE" ] && [ "$IDS_ENGINE" = "snort" ]; then
    error_message "Invalid options: You cannot install both Suricata (-s) and Snort (-n)."
    help_message
    exit 1
fi

# If no NIDS selected, use default
if [ -z "$IDS_ENGINE" ]; then
    info_message "No NIDS selected, defaulting to: $default_nids. Use -s <mode> for Suricata or -n for Snort."
    IDS_ENGINE="$default_nids"
fi

# If Suricata is selected but no mode is given, default to 'ids'
if [ "$IDS_ENGINE" = "$SURICATA_ENGINE" ] && [ -z "$SURICATA_MODE" ]; then
    info_message "No mode specified for Suricata, defaulting to 'ids' mode."
    SURICATA_MODE="ids"
fi

# Helper functions to uninstall snort and suricata
uninstall_snort() {
    if command_exists snort; then
        info_message "Uninstalling Snort..."
        download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-snort/${WAZUH_SNORT_REPO_REF}/scripts/linux/uninstall.sh" "$TMP_FOLDER/uninstall-snort.sh" "scripts/linux/uninstall.sh" "uninstall-snort.sh" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-snort/${WAZUH_SNORT_REPO_REF}/checksums.sha256"
        if ! (bash "$TMP_FOLDER/uninstall-snort.sh") 2>&1; then
            error_exit "Failed to uninstall 'snort'"
        fi
    fi
}

uninstall_suricata() {
    if command_exists suricata; then
        info_message "Uninstalling Suricata..."
        download_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-suricata/${WAZUH_SURICATA_REPO_REF}/scripts/linux/uninstall.sh" "$TMP_FOLDER/uninstall-suricata.sh" "Suricata uninstall script"
        if ! (bash "$TMP_FOLDER/uninstall-suricata.sh") 2>&1; then
            error_exit "Failed to uninstall 'suricata'"
        fi
    fi
}

# Verify that both the NetBird CLI and the UI are available. NetBird is a
# desktop client here, so a CLI-only install is a failure, not a warning.
verify_netbird_install() {
    if ! command_exists netbird || ! command_exists netbird-ui; then
        error_exit "NetBird install is incomplete: both 'netbird' and 'netbird-ui' must be available."
    fi
    success_message "NetBird CLI and UI are installed."
}

# Start/register the daemon. Package post-install hooks differ by distro/version,
# so this is best-effort and must never abort the whole setup.
netbird_enable_service() {
    maybe_sudo netbird service install >/dev/null 2>&1 || true
    maybe_sudo netbird service start   >/dev/null 2>&1 || true
}

# Install just the netbird-ui package with the native package manager. Used on
# non-apt distros and when repairing a CLI-only install.
netbird_install_ui_pkg() {
    if command_exists dnf; then
        maybe_sudo dnf install -y netbird-ui
    elif command_exists yum; then
        maybe_sudo yum install -y netbird-ui
    elif command_exists zypper; then
        maybe_sudo zypper install -y netbird-ui
    else
        return 1
    fi
}

# Debian/Ubuntu: official APT repository. Both the CLI and the UI (desktop app
# and tray icon) are required. netbird-ui declares its own GTK/WebKit
# dependencies, so APT resolves them; fall back to the GTK3 build on older LTS.
install_netbird_apt() {
    info_message "Adding the official NetBird APT repository..."
    maybe_sudo apt-get update
    if ! maybe_sudo apt-get install -y ca-certificates curl gnupg; then
        error_exit "Failed to install NetBird repository prerequisites"
    fi

    # Download first (download_file enforces HTTPS/TLS and retries) so a failed
    # download is not masked by the gpg side of a pipe.
    if ! download_file "https://pkgs.netbird.io/debian/public.key" "$TMP_FOLDER/netbird.key" "NetBird APT signing key"; then
        error_exit "Failed to download the NetBird APT signing key"
    fi
    if ! maybe_sudo gpg --dearmor --yes -o /usr/share/keyrings/netbird-archive-keyring.gpg < "$TMP_FOLDER/netbird.key"; then
        error_exit "Failed to add the NetBird APT signing key"
    fi
    # A restrictive umask can leave the keyring unreadable by the unprivileged
    # _apt user, which breaks `apt-get update`.
    maybe_sudo chmod 644 /usr/share/keyrings/netbird-archive-keyring.gpg

    echo 'deb [signed-by=/usr/share/keyrings/netbird-archive-keyring.gpg] https://pkgs.netbird.io/debian stable main' \
        | maybe_sudo tee /etc/apt/sources.list.d/netbird.list >/dev/null
    maybe_sudo chmod 644 /etc/apt/sources.list.d/netbird.list
    maybe_sudo apt-get update

    info_message "Installing the NetBird CLI and UI (desktop app and tray icon)..."
    if ! maybe_sudo apt-get install -y netbird netbird-ui; then
        info_message "netbird-ui (GTK4) is unavailable on this release; falling back to netbird-ui-gtk3..."
        if ! maybe_sudo apt-get install -y netbird netbird-ui-gtk3; then
            error_exit "Failed to install the NetBird CLI/UI packages"
        fi
    fi

    netbird_enable_service
    verify_netbird_install
}

# Other distros: delegate to NetBird's own installer, but do NOT force
# USE_BIN_INSTALL and keep the UI enabled so netbird-ui is installed too.
install_netbird_upstream() {
    if ! download_file "https://pkgs.netbird.io/install.sh" "$TMP_FOLDER/netbird-install.sh" "NetBird install script"; then
        error_exit "Failed to download NetBird install script"
    fi

    # Upstream forces SKIP_UI_APP=true when XDG_CURRENT_DESKTOP is empty (which
    # happens under sudo), even if SKIP_UI_APP=false was passed. Provide a
    # desktop hint so the UI is actually installed.
    if ! env SKIP_UI_APP=false XDG_CURRENT_DESKTOP="${XDG_CURRENT_DESKTOP:-GNOME}" \
        sh "$TMP_FOLDER/netbird-install.sh" </dev/null; then
        error_exit "Failed to install NetBird client"
    fi

    if ! command_exists netbird-ui; then
        info_message "NetBird UI missing after the upstream install; installing it with the system package manager..."
        netbird_install_ui_pkg || true
    fi
    verify_netbird_install
}

# ==============================================================================
# Main Installation Logic
# ==============================================================================

info_message "Starting setup. Using temporary directory: \"$TMP_FOLDER\""

# Step -1: Download and verify all core scripts
info_message "Downloading and verifying core component scripts..."

for script in "deps.sh" "install.sh" "setup-agent.sh" "setup-docker.sh"; do
    download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/${WAZUH_AGENT_REPO_REF}/scripts/linux/$script" "$TMP_FOLDER/$script" "scripts/linux/$script" "$script"
done

# Map filenames for later use
mv "$TMP_FOLDER/deps.sh" "$TMP_FOLDER/install-deps.sh"
mv "$TMP_FOLDER/install.sh" "$TMP_FOLDER/install-wazuh-agent.sh"

download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-cert-oauth2/${WAZUH_CERT_OAUTH2_REPO_REF}/${LINUX_SCRIPT_PATH}" "$TMP_FOLDER/install-wazuh-cert-oauth2.sh" "${LINUX_SCRIPT_PATH}" "install-wazuh-cert-oauth2.sh" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-cert-oauth2/${WAZUH_CERT_OAUTH2_REPO_REF}/checksums.sha256"

download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent-status/${WAZUH_AGENT_STATUS_REPO_REF}/${LINUX_SCRIPT_PATH}" "$TMP_FOLDER/install-wazuh-agent-status.sh" "${LINUX_SCRIPT_PATH}" "install-wazuh-agent-status.sh" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent-status/${WAZUH_AGENT_STATUS_REPO_REF}/checksums.sha256"

download_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-yara/${WAZUH_YARA_REPO_REF}/scripts/linux/install.sh" "$TMP_FOLDER/install-yara.sh" "Yara install script"

# Step 0: Install dependencies
info_message "Installing dependencies"
if ! (env WAZUH_AGENT_REPO_REF="$WAZUH_AGENT_REPO_REF" bash "$TMP_FOLDER/install-deps.sh" < /dev/null) 2>&1; then
    error_exit "Failed to install dependencies"
fi

# Step 1: Download and install Wazuh agent
info_message "Installing Wazuh agent"
if ! (maybe_sudo env OSSEC_CONF_PATH=$OSSEC_CONF_PATH WAZUH_MANAGER="$WAZUH_MANAGER" WAZUH_AGENT_VERSION="$WAZUH_AGENT_VERSION" WAZUH_AGENT_REPO_REF="$WAZUH_AGENT_REPO_REF" WAZUH_AGENT_GROUP="${WAZUH_AGENT_GROUP:-}" bash "$TMP_FOLDER/install-wazuh-agent.sh" < /dev/null) 2>&1; then
    error_exit "Failed to install wazuh-agent"
fi

# Step 2: Download and install wazuh-cert-oauth2-client
info_message "Installing wazuh-cert-oauth2-client"
if ! (maybe_sudo env OSSEC_CONF_PATH=$OSSEC_CONF_PATH APP_NAME="$APP_NAME" WOPS_VERSION="$WOPS_VERSION" bash "$TMP_FOLDER/install-wazuh-cert-oauth2.sh" < /dev/null) 2>&1; then
    error_exit "Failed to install 'wazuh-cert-oauth2-client'"
fi

# Step 3: Download and install wazuh-agent-status
info_message "Installing wazuh-agent-status"
if ! (maybe_sudo env WAZUH_AGENT_STATUS_VERSION="$WAZUH_AGENT_STATUS_VERSION" WAZUH_AGENT_STATUS_REPO_REF="$WAZUH_AGENT_STATUS_REPO_REF" WAZUH_MANAGER="$WAZUH_MANAGER" bash "$TMP_FOLDER/install-wazuh-agent-status.sh" < /dev/null) 2>&1; then
    error_exit "Failed to install 'wazuh-agent-status'"
fi

# Step 4: Download and install yara
info_message "Installing yara"
# Safeguard: Remove potentially dangling YARA symlink from previous broken installations
maybe_sudo rm -f /usr/local/bin/yara

# Safeguard: If YARA deb package is installed but rules are missing (half-installed state), remove it
if command_exists dpkg && ! { [ -f "/var/ossec/active-response/bin/yara.sh" ] && [ -f "/var/ossec/ruleset/yara/rules/yara_rules.yar" ]; } && dpkg -s yara >/dev/null 2>&1; then
    warn_message "Found half-installed YARA state. Cleaning up..."
    maybe_sudo apt-get remove -y yara >/dev/null 2>&1 || true
fi

if ! (maybe_sudo env INSTALLATION_TYPE=$YARA_INSTALLATION_TYPE WAZUH_YARA_VERSION="$WAZUH_YARA_VERSION" bash "$TMP_FOLDER/install-yara.sh" < /dev/null) 2>&1; then
    error_exit "Failed to install 'yara'"
fi

# Step 5: Install the selected IDS Engine (Snort or Suricata)
info_message "Selected IDS engine: $IDS_ENGINE"
if [ "$IDS_ENGINE" = "$SURICATA_ENGINE" ]; then
    uninstall_snort
    info_message "Installing Suricata in ${BOLD}${SURICATA_MODE}${NORMAL} mode..."
    download_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-suricata/${WAZUH_SURICATA_REPO_REF}/scripts/linux/install.sh" "$TMP_FOLDER/install-suricata.sh" "Suricata install script"
    # Pass the selected mode to the suricata install script
    if ! (maybe_sudo env bash "$TMP_FOLDER/install-suricata.sh" --mode "$SURICATA_MODE" < /dev/null) 2>&1; then
        error_exit "Failed to install 'suricata'"
    fi
elif [ "$IDS_ENGINE" = "snort" ]; then
    uninstall_suricata
    info_message "Installing Snort..."
    download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-snort/${WAZUH_SNORT_REPO_REF}/${LINUX_SCRIPT_PATH}" "$TMP_FOLDER/install-snort.sh" "${LINUX_SCRIPT_PATH}" "install-snort.sh" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-snort/${WAZUH_SNORT_REPO_REF}/checksums.sha256"
    if ! (env WAZUH_SNORT_REPO_REF="$WAZUH_SNORT_REPO_REF" OSSEC_CONF_PATH="$OSSEC_CONF_PATH" bash "$TMP_FOLDER/install-snort.sh" < /dev/null) 2>&1; then
        error_exit "Failed to install 'snort'"
    fi
fi

# Step 6: Install Trivy if the flag is set
if [ "$INSTALL_TRIVY" = "TRUE" ]; then
    info_message "Installing Trivy..."
    download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-trivy/${WAZUH_TRIVY_REPO_REF}/${LINUX_SCRIPT_PATH}" "$TMP_FOLDER/install-trivy.sh" "${LINUX_SCRIPT_PATH}" "install-trivy.sh" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-trivy/${WAZUH_TRIVY_REPO_REF}/checksums.sha256"
    if ! (env WAZUH_TRIVY_REPO_REF="$WAZUH_TRIVY_REPO_REF" bash "$TMP_FOLDER/install-trivy.sh" < /dev/null) 2>&1; then
        error_exit "Failed to install trivy"
    fi
fi

# Step 7: Install USB DLP Active Response scripts
info_message "Installing USB DLP Active Response scripts..."


# Create directory if it doesn't exist
maybe_sudo mkdir -p "$AR_BIN_DIR"

# Ensure wazuh group exists
if ! getent group wazuh >/dev/null 2>&1; then
    info_message "Creating wazuh group..."
    maybe_sudo groupadd wazuh
fi

# Download and install USB DLP scripts
USB_DLP_BASE_URL="https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/$WAZUH_AGENT_REPO_REF/files/active-response/linux"

# Linux-specific scripts
info_message "Installing Linux USB DLP scripts..."
if ! download_and_verify_file "$USB_DLP_BASE_URL/disable-usb-storage.sh" "$TMP_FOLDER/disable-usb-storage.sh" "files/active-response/linux/disable-usb-storage.sh" "disable-usb-storage.sh"; then
    exit 1
fi
if ! download_and_verify_file "$USB_DLP_BASE_URL/alert-usb-hid.sh" "$TMP_FOLDER/alert-usb-hid.sh" "files/active-response/linux/alert-usb-hid.sh" "alert-usb-hid.sh"; then
    exit 1
fi

maybe_sudo cp "$TMP_FOLDER/disable-usb-storage.sh" "$AR_BIN_DIR/"
maybe_sudo cp "$TMP_FOLDER/alert-usb-hid.sh" "$AR_BIN_DIR/"

maybe_sudo chown root:wazuh "$AR_BIN_DIR/disable-usb-storage.sh" "$AR_BIN_DIR/alert-usb-hid.sh"
maybe_sudo chmod 750 "$AR_BIN_DIR/disable-usb-storage.sh" "$AR_BIN_DIR/alert-usb-hid.sh"

success_message "USB DLP Active Response scripts installed successfully."
info_message "Finished USB DLP setup step."

# Network containment: block the remote end of malware / C2 traffic (Suricata rule 100013)
info_message "Installing the C2 containment Active Response script..."
if ! download_and_verify_file "$USB_DLP_BASE_URL/block-c2.sh" "$TMP_FOLDER/block-c2.sh" "files/active-response/linux/block-c2.sh" "block-c2.sh"; then
    exit 1
fi
maybe_sudo cp "$TMP_FOLDER/block-c2.sh" "$AR_BIN_DIR/"
maybe_sudo chown root:wazuh "$AR_BIN_DIR/block-c2.sh"
maybe_sudo chmod 750 "$AR_BIN_DIR/block-c2.sh"
success_message "C2 containment Active Response script installed."

# Step 8: Setup Docker monitoring (only runs if Docker is installed)
info_message "Setting up Docker monitoring (if Docker is present)..."
if ! download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/${WAZUH_AGENT_REPO_REF}/scripts/linux/setup-docker.sh" "$TMP_FOLDER/setup-docker.sh" "scripts/linux/setup-docker.sh" "setup-docker.sh" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/${WAZUH_AGENT_REPO_REF}/checksums.sha256"; then
    warn_message "Skipping Docker monitoring setup due to download failure"
else
    if ! (maybe_sudo env WAZUH_AGENT_REPO_REF="$WAZUH_AGENT_REPO_REF" bash "$TMP_FOLDER/setup-docker.sh" < /dev/null) 2>&1; then
        error_message "Failed to setup Docker monitoring"
    else
        info_message "Docker monitoring setup completed successfully."
    fi
fi

# Step 9: Install NetBird client (if requested), or repair an existing CLI-only
# install so machines that already had NetBird receive the UI/tray as well.
if [ "$INSTALL_NETBIRD" = "TRUE" ] || command_exists netbird; then
    info_message "Installing NetBird client..."
    if command_exists netbird && command_exists netbird-ui; then
        success_message "NetBird client and UI are already installed."
    else
        if command_exists apt-get; then
            # Idempotent: installs or repairs both the CLI and the UI package.
            install_netbird_apt
        elif command_exists netbird; then
            # CLI-only install on a non-apt host: try to add/repair the UI.
            # Only fail the whole setup when NetBird was explicitly requested.
            if ! netbird_install_ui_pkg; then
                if [ "$INSTALL_NETBIRD" = "TRUE" ]; then
                    error_exit "NetBird is installed but 'netbird-ui' is missing and could not be installed automatically."
                fi
                warn_message "NetBird UI is missing and could not be installed automatically; the CLI remains usable."
            fi
            if command_exists netbird-ui; then
                verify_netbird_install
            fi
        else
            install_netbird_upstream
        fi
        success_message "NetBird client installed successfully."
    fi
fi

# Step 10: Install AdORSYS Block Page CA
info_message "Installing AdORSYS Block Page CA..."
if ! download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/$WAZUH_AGENT_REPO_REF/scripts/linux/ca-install.sh" "$TMP_FOLDER/ca-install.sh" "scripts/linux/ca-install.sh" "Linux CA installer"; then
    error_exit "Failed to download Linux CA install script"
fi
if ! env CA_BRANCH="$WAZUH_AGENT_REPO_REF" bash "$TMP_FOLDER/ca-install.sh"; then
    error_exit "Failed to install AdORSYS Block Page CA"
fi
success_message "AdORSYS Block Page CA installed successfully."

# Step 11: Download version file
info_message "Downloading version file..."
download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/$WAZUH_AGENT_REPO_REF/version.txt" "$OSSEC_PATH/version.txt" "version.txt" "version file" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/$WAZUH_AGENT_REPO_REF/checksums.sha256"
info_message "Version file downloaded successfully."

# Step 12: Install GUI Installer
info_message "Installing Wazuh Agent GUI Installer (v1.3.3)..."
# TODO: revisit this once the installer update feature is implemented
if ! curl -s https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent-installer/refs/tags/v1.3.3/install-scripts/ubuntu.sh | bash -s v1.3.3; then
    warn_message "Failed to install GUI Installer. It may require manual installation."
else
    success_message "Wazuh Agent GUI Installer installed successfully."
fi

success_message "Wazuh setup has been completed successfully."
