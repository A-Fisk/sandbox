#!/bin/bash
# OrbStack gVisor Setup Script
#
# Sets up gVisor (runsc) runtime on OrbStack for macOS
# Requires: OrbStack 1.5.0+, Docker installed via OrbStack

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Helper functions
log() { echo -e "${GREEN}[INFO]${NC} $1"; }
warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
error() { echo -e "${RED}[ERROR]${NC} $1"; exit 1; }

# Check if running on macOS
if [[ "$OSTYPE" != "darwin"* ]]; then
    error "This script is designed for macOS only"
fi

# Check if OrbStack is installed
if ! command -v orb >/dev/null 2>&1; then
    error "OrbStack not found. Please install OrbStack first: brew install --cask orbstack"
fi

# Check OrbStack version (require 1.5.0+)
ORB_VERSION=$(orbctl --version 2>/dev/null | head -n1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' || echo "0.0.0")
if ! python3 -c "
import sys
current = [int(x) for x in '$ORB_VERSION'.split('.')]
required = [1, 5, 0]
sys.exit(0 if current >= required else 1)
" 2>/dev/null; then
    error "OrbStack version $ORB_VERSION is too old. Please update to 1.5.0+: brew upgrade orbstack"
fi

log "OrbStack version $ORB_VERSION detected (✓)"

# Check if Docker is available
if ! docker info >/dev/null 2>&1; then
    error "Docker not available. Make sure OrbStack is running and Docker is enabled"
fi

log "Docker available via OrbStack (✓)"

# Create installer directory
INSTALLER_DIR="$HOME/.agent-sandbox/orbstack-installer"
mkdir -p "$INSTALLER_DIR"

# Copy compose file to installer directory
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cp "$SCRIPT_DIR/compose.yml" "$INSTALLER_DIR/"

log "Created installer in $INSTALLER_DIR"

# Run the installer
log "Running gVisor installer container..."
cd "$INSTALLER_DIR"
docker compose run --rm runsc-installer

# Verify daemon.json was updated
DAEMON_JSON="$HOME/.orbstack/config/docker.json"
if [[ -f "$DAEMON_JSON" ]] && grep -q "runsc" "$DAEMON_JSON"; then
    log "daemon.json updated successfully"
    log "Configuration: $(cat "$DAEMON_JSON" | python3 -c "import json,sys; cfg=json.load(sys.stdin); print(json.dumps(cfg.get('runtimes',{}), indent=2))")"
else
    warn "daemon.json may not have been updated. Check manually: $DAEMON_JSON"
fi

# Restart Docker Engine
log "Restarting Docker Engine..."
orb restart docker

# Wait for Docker to come back up
log "Waiting for Docker Engine to restart..."
sleep 5
for i in {1..10}; do
    if docker info >/dev/null 2>&1; then
        break
    fi
    sleep 2
done

if ! docker info >/dev/null 2>&1; then
    error "Docker Engine failed to restart. Check OrbStack status"
fi

# Verify runtime is available
log "Verifying gVisor runtime..."
if docker info 2>/dev/null | grep -q "runsc"; then
    log "gVisor runtime registered successfully (✓)"
else
    error "gVisor runtime not found in Docker info. Installation may have failed"
fi

# Test gVisor container
log "Testing gVisor container..."
if docker run --rm --runtime=runsc ubuntu echo "gVisor test successful" >/dev/null 2>&1; then
    log "gVisor container test passed (✓)"
else
    error "gVisor container test failed"
fi

# Verify it's actually using gVisor
GVISOR_KERNEL=$(docker run --rm --runtime=runsc ubuntu uname -r 2>/dev/null || echo "failed")
if [[ "$GVISOR_KERNEL" == "4.4.0" ]]; then
    log "gVisor kernel version confirmed: $GVISOR_KERNEL (✓)"
else
    warn "Unexpected kernel version: $GVISOR_KERNEL (should be 4.4.0)"
fi

# Check systrap platform is working
log "Verifying systrap platform..."
if docker run --rm --runtime=runsc ubuntu dmesg 2>/dev/null | grep -q "Starting gVisor"; then
    log "gVisor systrap platform working (✓)"
else
    warn "Could not verify systrap platform in dmesg output"
fi

# Clean up installer directory
rm -rf "$INSTALLER_DIR"
log "Cleaned up installer files"

echo ""
log "🎉 OrbStack gVisor setup completed successfully!"
echo ""
echo "Usage:"
echo "  # Run containers with gVisor isolation"
echo "  docker run --runtime=runsc ubuntu"
echo ""
echo "  # Use in Docker Compose"
echo "  services:"
echo "    agent:"
echo "      image: my-agent"
echo "      runtime: runsc"
echo ""
echo "Notes:"
echo "  - Platform: systrap (optimized for VM environments)"
echo "  - Config file: ~/.orbstack/config/docker.json"
echo "  - Volume: runsc-runtime-binaries (persistent across restarts)"
echo ""