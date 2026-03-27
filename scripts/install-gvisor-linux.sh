#!/bin/bash
#
# Linux gVisor installation script
#
# Installs gVisor (runsc) runtime on Ubuntu/Debian systems via APT,
# configures Docker daemon, and verifies the installation.
#
# Usage: sudo ./scripts/install-gvisor-linux.sh

set -euo pipefail

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# Check if running as root
if [[ $EUID -ne 0 ]]; then
   log_error "This script must be run as root (use sudo)"
   exit 1
fi

# Validate OS - only Ubuntu/Debian supported
if ! command -v apt-get &> /dev/null; then
    log_error "This script only supports Ubuntu/Debian systems with APT"
    exit 1
fi

# Get OS info
OS_ID=$(grep '^ID=' /etc/os-release | cut -d= -f2 | tr -d '"')
OS_VERSION=$(grep '^VERSION_ID=' /etc/os-release | cut -d= -f2 | tr -d '"')

log_info "Detected OS: $OS_ID $OS_VERSION"

if [[ "$OS_ID" != "ubuntu" && "$OS_ID" != "debian" ]]; then
    log_error "Unsupported OS: $OS_ID. Only Ubuntu and Debian are supported."
    exit 1
fi

# Check if Docker is installed
if ! command -v docker &> /dev/null; then
    log_error "Docker is not installed. Please install Docker first."
    exit 1
fi

log_info "Docker found: $(docker --version)"

# Check if runsc is already installed
if command -v runsc &> /dev/null; then
    log_warn "runsc is already installed: $(runsc --version | head -1)"

    # Check if it's already in Docker daemon config
    if docker info --format '{{json .Runtimes}}' 2>/dev/null | grep -q '"runsc"'; then
        log_info "runsc runtime is already configured in Docker"
        log_info "Installation appears complete. Use 'make verify-runtime' to test."
        exit 0
    else
        log_info "runsc binary found but not configured in Docker. Continuing with configuration..."
    fi
fi

log_info "Starting gVisor installation..."

# Step 1: Install required packages
log_info "Installing required packages..."
apt-get update
apt-get install -y \
    apt-transport-https \
    ca-certificates \
    curl \
    gnupg

# Step 2: Add gVisor APT repository
log_info "Adding gVisor APT repository..."

# Add GPG key
curl -fsSL https://gvisor.dev/archive.key | gpg --dearmor -o /usr/share/keyrings/gvisor-archive-keyring.gpg

# Add repository
echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/gvisor-archive-keyring.gpg] https://storage.googleapis.com/gvisor/releases release main" > /etc/apt/sources.list.d/gvisor.list

# Update package list
apt-get update

# Step 3: Install runsc
log_info "Installing runsc package..."
apt-get install -y runsc

# Verify installation
if ! command -v runsc &> /dev/null; then
    log_error "runsc installation failed"
    exit 1
fi

log_info "runsc installed successfully: $(runsc --version | head -1)"

# Step 4: Configure Docker daemon
log_info "Configuring Docker daemon..."

DOCKER_DAEMON_JSON="/etc/docker/daemon.json"

# Backup existing daemon.json if it exists
if [[ -f "$DOCKER_DAEMON_JSON" ]]; then
    log_info "Backing up existing daemon.json..."
    cp "$DOCKER_DAEMON_JSON" "$DOCKER_DAEMON_JSON.backup.$(date +%s)"
fi

# Create or update daemon.json
if [[ -f "$DOCKER_DAEMON_JSON" ]]; then
    # Parse existing JSON and add runsc runtime
    log_info "Updating existing daemon.json..."

    # Check if runtimes section already exists
    if ! jq -e '.runtimes' "$DOCKER_DAEMON_JSON" > /dev/null 2>&1; then
        # Add runtimes section
        jq '. + {"runtimes": {}}' "$DOCKER_DAEMON_JSON" > "$DOCKER_DAEMON_JSON.tmp"
        mv "$DOCKER_DAEMON_JSON.tmp" "$DOCKER_DAEMON_JSON"
    fi

    # Add runsc runtime configuration
    jq '.runtimes.runsc = {"path": "/usr/bin/runsc", "runtimeArgs": ["--platform=systrap"]}' "$DOCKER_DAEMON_JSON" > "$DOCKER_DAEMON_JSON.tmp"
    mv "$DOCKER_DAEMON_JSON.tmp" "$DOCKER_DAEMON_JSON"
else
    # Create new daemon.json
    log_info "Creating new daemon.json..."
    cat > "$DOCKER_DAEMON_JSON" << EOF
{
  "runtimes": {
    "runsc": {
      "path": "/usr/bin/runsc",
      "runtimeArgs": [
        "--platform=systrap"
      ]
    }
  }
}
EOF
fi

# Validate JSON syntax
if ! jq empty "$DOCKER_DAEMON_JSON" 2>/dev/null; then
    log_error "Invalid JSON in daemon.json after modification"
    if [[ -f "$DOCKER_DAEMON_JSON.backup."* ]]; then
        log_info "Restoring from backup..."
        cp "$DOCKER_DAEMON_JSON.backup."* "$DOCKER_DAEMON_JSON"
    fi
    exit 1
fi

log_info "Docker daemon configuration updated"

# Step 5: Reload Docker daemon
log_info "Reloading Docker daemon..."
systemctl reload docker

# Wait a moment for the reload
sleep 2

# Step 6: Verify runtime is available
log_info "Verifying runtime configuration..."

if docker info --format '{{json .Runtimes}}' 2>/dev/null | grep -q '"runsc"'; then
    log_info "✅ runsc runtime is now available in Docker"
else
    log_error "❌ runsc runtime not found in Docker info"
    exit 1
fi

# Step 7: Test basic functionality
log_info "Testing basic gVisor functionality..."

if docker run --runtime=runsc --rm hello-world > /dev/null 2>&1; then
    log_info "✅ Basic gVisor test passed"
else
    log_warn "❌ Basic gVisor test failed. This might be normal in some environments."
    log_warn "    Run 'make verify-runtime' for detailed testing."
fi

log_info ""
log_info "🎉 gVisor installation completed successfully!"
log_info ""
log_info "Next steps:"
log_info "  - Run 'make verify-runtime' to perform comprehensive tests"
log_info "  - Use 'docker run --runtime=runsc <image>' to run containers with gVisor"
log_info ""