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

# Try to source local utils.sh first, fallback to downloading
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [ -f "$SCRIPT_DIR/../shared/utils.sh" ]; then
    . "$SCRIPT_DIR/../shared/utils.sh"
else
    if ! curl --proto '=https' --tlsv1.2 -fsSL "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/${WAZUH_AGENT_REPO_REF}/scripts/shared/utils.sh" -o "$TMP_FOLDER/utils.sh"; then
        error_exit "Failed to download utils.sh"
    fi
    . "$TMP_FOLDER/utils.sh"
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
info_message "Downloading checksums..."
if ! download_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/${WAZUH_AGENT_REPO_REF}/checksums.sha256" "$TMP_FOLDER/checksums.sha256"; then
    error_exit "Failed to download checksums.sha256"
fi
CHECKSUMS_FILE="$TMP_FOLDER/checksums.sha256"

# 2. Verify utils.sh integrity (only if we downloaded it)
if [ ! -f "$SCRIPT_DIR/../shared/utils.sh" ]; then
    EXPECTED_HASH=$(grep "scripts/shared/utils.sh" "$TMP_FOLDER/checksums.sha256" | awk '{print $1}')
    ACTUAL_HASH=$(calculate_sha256_bootstrap "$TMP_FOLDER/utils.sh")

    if [ -z "$EXPECTED_HASH" ] || [ "$EXPECTED_HASH" != "$ACTUAL_HASH" ]; then
        echo "Error: Checksum verification failed for utils.sh" >&2
        echo "Expected hash: $EXPECTED_HASH" >&2
        echo "Actual hash: $ACTUAL_HASH" >&2
        exit 1
    fi
fi

# ==============================================================================
# Default Configuration
# ==============================================================================
LOG_LEVEL=${LOG_LEVEL:-"INFO"}
APP_NAME=${APP_NAME:-"wazuh-cert-oauth2-client"}
WOPS_VERSION=${WOPS_VERSION:-"0.4.3"}
WAZUH_YARA_VERSION=${WAZUH_YARA_VERSION:-"0.4.2"}
WAZUH_SURICATA_VERSION=${WAZUH_SURICATA_VERSION:-"0.2.3"}
SURICATA_ENGINE="suricata"
YARA_INSTALLATION_TYPE=${YARA_INSTALLATION_TYPE:-"desktop"}

# macOS-specific OSSEC configuration path
OSSEC_PATH="/Library/Ossec/etc"
OSSEC_CONF_PATH="$OSSEC_PATH/ossec.conf"
AR_BIN_DIR="/Library/Ossec/active-response/bin"

USER=${USER:-"root"}
GROUP=${GROUP:-"wazuh"}
MACOS_SCRIPT_PATH="scripts/macos/install.sh"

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
    echo -e "${BOLD}Wazuh Agent Comprehensive Installation Script for macOS${NORMAL}"
    echo ""
    echo -e "${BOLD}DESCRIPTION:${NORMAL}"
    echo "  This script automates the full setup of a Wazuh agent and a suite of essential"
    echo "  security integrations on macOS. It installs core components automatically and lets you"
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
    echo -e "  ${YELLOW}-b${NORMAL}         Optionally install ${BOLD}NetBird${NORMAL} as the VPN/mesh-network client."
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
            SURICATA_MODE=$(echo "$OPTARG" | tr '[:upper:]' '[:lower:]') # store mode in lowercase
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
            error_message "Invalid option: -$OPTARG" >&2
            help_message
            exit 1
            ;;
        :)
            error_message "Option -$OPTARG requires an argument." >&2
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
if [ "$IDS_ENGINE" = "suricata" ] && [ -z "$SURICATA_MODE" ]; then
    info_message "No mode specified for Suricata, defaulting to 'ids' mode."
    SURICATA_MODE="ids"
fi

# Helper functions to uninstall snort and suricata
uninstall_snort() {
    if command_exists snort; then
        info_message "Uninstalling Snort..."
        download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-snort/${WAZUH_SNORT_REPO_REF}/scripts/macos/uninstall.sh" "$TMP_FOLDER/uninstall-snort.sh" "scripts/macos/uninstall.sh" "uninstall-snort.sh" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-snort/${WAZUH_SNORT_REPO_REF}/checksums.sha256"
        if ! (bash "$TMP_FOLDER/uninstall-snort.sh") 2>&1; then
            error_exit "Failed to uninstall 'snort'"
        fi
    fi
}

uninstall_suricata() {
    if command_exists suricata; then
        info_message "Uninstalling Suricata..."
        download_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-suricata/${WAZUH_SURICATA_REPO_REF}/scripts/macos/uninstall.sh" "$TMP_FOLDER/uninstall-suricata.sh" "Suricata uninstall script"
        if ! (bash "$TMP_FOLDER/uninstall-suricata.sh") 2>&1; then
            error_exit "Failed to uninstall 'suricata'"
        fi
    fi
}

# ==============================================================================
# Main Installation Logic
# ==============================================================================

info_message "Starting setup. Using temporary directory: \"$TMP_FOLDER\""

# Step -1: Download and verify all core scripts
info_message "Downloading and verifying core component scripts..."

for script in "deps.sh" "install.sh" "setup-agent.sh" "setup-docker.sh"; do
    download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/${WAZUH_AGENT_REPO_REF}/scripts/macos/$script" "$TMP_FOLDER/$script" "scripts/macos/$script" "$script" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/${WAZUH_AGENT_REPO_REF}/checksums.sha256"
done

# Map filenames for later use
mv "$TMP_FOLDER/deps.sh" "$TMP_FOLDER/install-deps.sh"
mv "$TMP_FOLDER/install.sh" "$TMP_FOLDER/install-wazuh-agent.sh"

download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-cert-oauth2/${WAZUH_CERT_OAUTH2_REPO_REF}/${MACOS_SCRIPT_PATH}" "$TMP_FOLDER/install-wazuh-cert-oauth2.sh" "${MACOS_SCRIPT_PATH}" "install-wazuh-cert-oauth2.sh" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-cert-oauth2/${WAZUH_CERT_OAUTH2_REPO_REF}/checksums.sha256"

download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent-status/${WAZUH_AGENT_STATUS_REPO_REF}/${MACOS_SCRIPT_PATH}" "$TMP_FOLDER/install-wazuh-agent-status.sh" "${MACOS_SCRIPT_PATH}" "install-wazuh-agent-status.sh" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent-status/${WAZUH_AGENT_STATUS_REPO_REF}/checksums.sha256"

download_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-yara/${WAZUH_YARA_REPO_REF}/scripts/macos/install.sh" "$TMP_FOLDER/install-yara.sh" "Yara install script"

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
if ! (maybe_sudo env INSTALLATION_TYPE=$YARA_INSTALLATION_TYPE WAZUH_YARA_VERSION="$WAZUH_YARA_VERSION" bash "$TMP_FOLDER/install-yara.sh" < /dev/null) 2>&1; then
    error_exit "Failed to install 'yara'"
fi

# Step 5: Install the selected IDS Engine (Snort or Suricata)
info_message "Selected IDS engine: $IDS_ENGINE"
if [ "$IDS_ENGINE" = "$SURICATA_ENGINE" ]; then
    uninstall_snort
    info_message "Installing Suricata in ${BOLD}${SURICATA_MODE}${NORMAL} mode..."
    download_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-suricata/${WAZUH_SURICATA_REPO_REF}/scripts/macos/install.sh" "$TMP_FOLDER/install-suricata.sh" "Suricata install script"
    # Pass the selected mode to the suricata install script
    if ! (maybe_sudo env bash "$TMP_FOLDER/install-suricata.sh" --mode "$SURICATA_MODE" < /dev/null) 2>&1; then
        error_exit "Failed to install 'suricata'"
    fi
elif [ "$IDS_ENGINE" = "snort" ]; then
    uninstall_suricata
    info_message "Installing Snort..."
    download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-snort/${WAZUH_SNORT_REPO_REF}/${MACOS_SCRIPT_PATH}" "$TMP_FOLDER/install-snort.sh" "${MACOS_SCRIPT_PATH}" "install-snort.sh" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-snort/${WAZUH_SNORT_REPO_REF}/checksums.sha256"
    if ! (env WAZUH_SNORT_REPO_REF="$WAZUH_SNORT_REPO_REF" OSSEC_CONF_PATH="$OSSEC_CONF_PATH" bash "$TMP_FOLDER/install-snort.sh" < /dev/null) 2>&1; then
        error_exit "Failed to install 'snort'"
    fi
fi

# Step 6: Install Trivy if the flag is set
if [ "$INSTALL_TRIVY" = "TRUE" ]; then
    info_message "Installing Trivy..."
    download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-trivy/${WAZUH_TRIVY_REPO_REF}/${MACOS_SCRIPT_PATH}" "$TMP_FOLDER/install-trivy.sh" "${MACOS_SCRIPT_PATH}" "install-trivy.sh" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-trivy/${WAZUH_TRIVY_REPO_REF}/checksums.sha256"
    if ! (env WAZUH_TRIVY_REPO_REF="$WAZUH_TRIVY_REPO_REF" bash "$TMP_FOLDER/install-trivy.sh" < /dev/null) 2>&1; then
        error_exit "Failed to install trivy"
    fi
fi

# Step 7: Install USB DLP Active Response scripts
info_message "Installing USB DLP Active Response scripts..."

# Create directory if it doesn't exist
maybe_sudo mkdir -p "$AR_BIN_DIR"

# Function to find next available GID
get_next_gid() {
    dscl . -list /Groups PrimaryGroupID \
        | awk '{print $2}' \
        | grep -E '^[0-9]+$' \
        | sort -n \
        | awk '
            BEGIN { gid = 1000 }
            {
                if ($1 == gid) { gid++ }
                # if $1 > gid, the slot is free — keep going to confirm
                # (do NOT exit early; continue scanning)
            }
            END { print gid }
        '
}

# Ensure wazuh group exists
if ! dscl . -list /Groups | grep -q "^wazuh$"; then
    info_message "Creating wazuh group..."

    GID=$(get_next_gid)

    maybe_sudo dscl . -create /Groups/wazuh
    maybe_sudo dscl . -create /Groups/wazuh PrimaryGroupID "$GID"

    info_message "Assigned GID: $GID"
fi

# Download and install USB DLP scripts
USB_DLP_BASE_URL="https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/$WAZUH_AGENT_REPO_REF/files/active-response/macos"

# macOS-specific scripts
info_message "Installing macOS USB DLP scripts..."
if ! download_and_verify_file "$USB_DLP_BASE_URL/disable-usb-storage.sh" "$TMP_FOLDER/disable-usb-storage.sh" "files/active-response/macos/disable-usb-storage.sh" "disable-usb-storage.sh" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/$WAZUH_AGENT_REPO_REF/checksums.sha256"; then
    exit 1
fi
if ! download_and_verify_file "$USB_DLP_BASE_URL/alert-usb-hid.sh" "$TMP_FOLDER/alert-usb-hid.sh" "files/active-response/macos/alert-usb-hid.sh" "alert-usb-hid.sh" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/$WAZUH_AGENT_REPO_REF/checksums.sha256"; then
    exit 1
fi

maybe_sudo cp "$TMP_FOLDER/disable-usb-storage.sh" "$AR_BIN_DIR/"
maybe_sudo cp "$TMP_FOLDER/alert-usb-hid.sh" "$AR_BIN_DIR/"

maybe_sudo chown root:wazuh "$AR_BIN_DIR/disable-usb-storage.sh" "$AR_BIN_DIR/alert-usb-hid.sh"
maybe_sudo chmod 750 "$AR_BIN_DIR/disable-usb-storage.sh" "$AR_BIN_DIR/alert-usb-hid.sh"

success_message "USB DLP Active Response scripts installed successfully."
info_message "Finished USB DLP setup step."

# Step 8: Setup Docker monitoring (only runs if Docker is installed)
info_message "Setting up Docker monitoring (if Docker is present)..."
if ! download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/${WAZUH_AGENT_REPO_REF}/scripts/macos/setup-docker.sh" "$TMP_FOLDER/setup-docker.sh" "scripts/macos/setup-docker.sh" "setup-docker.sh" "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/${WAZUH_AGENT_REPO_REF}/checksums.sha256"; then
    warn_message "Skipping Docker monitoring setup due to download failure"
else
    if ! (maybe_sudo env WAZUH_AGENT_REPO_REF="$WAZUH_AGENT_REPO_REF" bash "$TMP_FOLDER/setup-docker.sh" < /dev/null) 2>&1; then
        error_message "Failed to setup Docker monitoring"
    else
        info_message "Docker monitoring setup completed successfully."
    fi
fi

# Verify that both the NetBird CLI and macOS UI app are present. On macOS the
# UI ships as an app bundle in /Applications (there is no netbird-ui command).
verify_netbird_install() {
    if ! command_exists netbird; then
        error_exit "NetBird CLI installation failed: 'netbird' was not found."
    fi
    if [ ! -d "/Applications/NetBird UI.app" ]; then
        error_exit "NetBird UI installation failed: /Applications/NetBird UI.app is missing."
    fi
    success_message "NetBird CLI and UI are installed."
}

# Install just the UI app bundle when the NetBird CLI already exists. Upstream's
# installer refuses to run over an existing install, so fetch the signed
# netbird-ui_<version>_darwin_<arch>_signed.zip directly from GitHub releases.
install_netbird_ui_macos() {
    info_message "NetBird CLI detected; installing the NetBird UI app..."

    version=$(netbird version 2>/dev/null | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n 1 || true)
    if [ -z "$version" ]; then
        version=$(curl -fsSL --proto '=https' --tlsv1.2 https://api.github.com/repos/netbirdio/netbird/releases/latest \
            | grep -oE '"tag_name": *"v?[0-9]+\.[0-9]+\.[0-9]+"' | head -n 1 \
            | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' || true)
    fi
    if [ -z "$version" ]; then
        error_exit "Could not determine the NetBird version to download the UI for."
    fi

    case "$(uname -m)" in
        x86_64) arch="amd64" ;;
        arm64|aarch64) arch="arm64" ;;
        *) error_exit "Unsupported macOS architecture for NetBird UI: $(uname -m)" ;;
    esac

    zip_name="netbird-ui_${version}_darwin_${arch}_signed.zip"
    url="https://github.com/netbirdio/netbird/releases/download/v${version}/${zip_name}"
    workdir=$(mktemp -d)

    info_message "Downloading NetBird UI v${version} (${arch})..."
    if ! curl -fsSL --proto '=https' --tlsv1.2 -o "$workdir/$zip_name" "$url"; then
        rm -rf "$workdir"
        error_exit "Failed to download the NetBird UI from $url"
    fi

    if ! unzip -q -o "$workdir/$zip_name" -d "$workdir"; then
        rm -rf "$workdir"
        error_exit "Failed to extract the NetBird UI archive."
    fi

    app_src=""
    for candidate in "$workdir/netbird_ui_darwin" "$workdir/netbird_ui_darwin_${arch}"; do
        if [ -d "$candidate" ]; then
            app_src="$candidate"
            break
        fi
    done
    if [ -z "$app_src" ]; then
        rm -rf "$workdir"
        error_exit "Unexpected NetBird UI archive layout."
    fi

    # Verify the Apple code signature before replacing anything in /Applications
    # (we are about to run mv as root).
    if ! codesign --verify --deep --strict "$app_src"; then
        rm -rf "$workdir"
        error_exit "Code signature verification failed for the downloaded NetBird UI app."
    fi

    maybe_sudo rm -rf "/Applications/NetBird UI.app"
    if ! maybe_sudo mv "$app_src" "/Applications/NetBird UI.app"; then
        rm -rf "$workdir"
        error_exit "Failed to install /Applications/NetBird UI.app"
    fi
    rm -rf "$workdir"
    success_message "NetBird UI app installed."
}

# Step 9: Install NetBird client (if requested), or repair an existing CLI-only
# install so machines that already had NetBird receive the UI app as well.
if [ "$INSTALL_NETBIRD" = "TRUE" ] || command_exists netbird; then
    info_message "Installing NetBird client..."
    if command_exists netbird && [ -d "/Applications/NetBird UI.app" ]; then
        success_message "NetBird client and UI are already installed."
    else
        if command_exists netbird; then
            install_netbird_ui_macos
        else
            # The binary installer ships both the CLI and the signed NetBird UI
            # app (/Applications/NetBird UI.app); keep SKIP_UI_APP=false so it
            # is never omitted because of a stray environment variable.
            if ! download_file "https://pkgs.netbird.io/install.sh" "$TMP_FOLDER/netbird-install.sh" "NetBird install script"; then
                error_exit "Failed to download NetBird install script"
            fi
            if ! env USE_BIN_INSTALL=true SKIP_UI_APP=false sh "$TMP_FOLDER/netbird-install.sh" < /dev/null; then
                error_exit "Failed to install NetBird client"
            fi
        fi
        verify_netbird_install
    fi
fi

# Step 10: Install AdORSYS Block Page CA
info_message "Installing AdORSYS Block Page CA..."
if ! download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/$WAZUH_AGENT_REPO_REF/scripts/macos/ca-install.sh" "$TMP_FOLDER/ca-install.sh" "scripts/macos/ca-install.sh" "macOS CA installer"; then
    error_exit "Failed to download macOS CA install script"
fi
if ! env CA_BRANCH="$WAZUH_AGENT_REPO_REF" bash "$TMP_FOLDER/ca-install.sh"; then
    error_exit "Failed to install AdORSYS Block Page CA"
fi
success_message "AdORSYS Block Page CA installed successfully."

# Step 11: Download version file
info_message "Downloading version file..."
download_and_verify_file "https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent/$WAZUH_AGENT_REPO_REF/version.txt" "$OSSEC_PATH/version.txt" "version.txt" "version file"
info_message "Version file downloaded successfully."

# Step 12: Install GUI Installer
info_message "Installing Wazuh Agent GUI Installer (v1.3.3)..."
# TODO: revisit this once the installer update feature is implemented
if ! curl -s https://raw.githubusercontent.com/ADORSYS-GIS/wazuh-agent-installer/refs/tags/v1.3.3/install-scripts/macos.sh | bash -s v1.3.3; then
    warn_message "Failed to install GUI Installer. It may require manual installation."
else
    success_message "Wazuh Agent GUI Installer installed successfully."
fi

success_message "Wazuh setup has been completed successfully."