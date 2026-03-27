#!/bin/bash
#
# gVisor smoke test script
#
# Quick validation that gVisor runtime is working correctly.
# Used by CI and developers for fast verification.

set -euo pipefail

# Colors
GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() {
    echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
    echo -e "${YELLOW}[WARN]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

log_info "🚦 Starting gVisor smoke test..."

# Check Docker availability
if ! command -v docker &> /dev/null; then
    log_error "Docker is not available"
    exit 1
fi

# Check if runsc runtime exists
if ! docker info --format '{{json .Runtimes}}' 2>/dev/null | grep -q '"runsc"'; then
    log_error "runsc runtime not found in Docker"
    log_error "Run 'make install-linux' or 'make install-macos' first"
    exit 1
fi

log_info "✅ runsc runtime found"

# Test 1: Basic hello-world
log_info "Testing hello-world container..."
if docker run --runtime=runsc --rm hello-world > /tmp/gvisor-smoke.log 2>&1; then
    log_info "✅ hello-world test passed"
else
    log_error "❌ hello-world test failed"
    log_error "Output:"
    cat /tmp/gvisor-smoke.log
    exit 1
fi

# Test 2: Process isolation
log_info "Testing process isolation..."
CONTAINER_PID=$(docker run --runtime=runsc --rm -d alpine:latest sleep 30)
sleep 2

if docker ps | grep -q "$CONTAINER_PID"; then
    log_info "✅ Container started successfully"
    docker stop "$CONTAINER_PID" > /dev/null
else
    log_error "❌ Container failed to start or maintain isolation"
    exit 1
fi

# Test 3: Non-root user
log_info "Testing non-root user execution..."
USER_ID=$(docker run --runtime=runsc --rm --user 1000:1000 alpine:latest id -u 2>/dev/null)
if [[ "$USER_ID" == "1000" ]]; then
    log_info "✅ Non-root user test passed"
else
    log_error "❌ Non-root user test failed (expected 1000, got $USER_ID)"
    exit 1
fi

# Test 4: DNS resolution (if network available)
log_info "Testing DNS resolution..."
if docker run --runtime=runsc --rm alpine:latest nslookup google.com > /dev/null 2>&1; then
    log_info "✅ DNS resolution test passed"
else
    log_warn "⚠️  DNS resolution test failed (may be expected in restricted environments)"
fi

# Cleanup
rm -f /tmp/gvisor-smoke.log

log_info ""
log_info "🎉 gVisor smoke test completed successfully!"
log_info "   Your gVisor runtime is working correctly."
log_info ""