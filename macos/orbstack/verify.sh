#!/bin/bash
# OrbStack gVisor Verification Script
#
# Verifies that gVisor (runsc) is properly configured on OrbStack
# Can be used for troubleshooting or CI validation

set -e

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Helper functions
log() { echo -e "${GREEN}✓${NC} $1"; }
warn() { echo -e "${YELLOW}!${NC} $1"; }
error() { echo -e "${RED}✗${NC} $1"; }
info() { echo -e "${BLUE}ℹ${NC} $1"; }

# Test results tracking
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_TOTAL=0

run_test() {
    local test_name="$1"
    local test_command="$2"
    local expected_pattern="${3:-}"

    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    echo ""
    info "Testing: $test_name"

    if eval "$test_command" >/tmp/test_output 2>&1; then
        if [[ -n "$expected_pattern" ]]; then
            if grep -q "$expected_pattern" /tmp/test_output; then
                log "$test_name: PASSED"
                TESTS_PASSED=$((TESTS_PASSED + 1))
                return 0
            else
                error "$test_name: FAILED (pattern not found: $expected_pattern)"
                echo "Output: $(cat /tmp/test_output)"
                TESTS_FAILED=$((TESTS_FAILED + 1))
                return 1
            fi
        else
            log "$test_name: PASSED"
            TESTS_PASSED=$((TESTS_PASSED + 1))
            return 0
        fi
    else
        error "$test_name: FAILED (command failed)"
        echo "Output: $(cat /tmp/test_output)"
        TESTS_FAILED=$((TESTS_FAILED + 1))
        return 1
    fi
}

echo "🔍 OrbStack gVisor Verification"
echo "=============================="

# Prerequisites
info "Checking prerequisites..."

if [[ "$OSTYPE" != "darwin"* ]]; then
    error "Not running on macOS"
    exit 1
fi
log "Running on macOS"

if ! command -v orb >/dev/null 2>&1; then
    error "OrbStack not installed"
    exit 1
fi
log "OrbStack installed"

if ! command -v docker >/dev/null 2>&1; then
    error "Docker command not available"
    exit 1
fi
log "Docker command available"

# Basic connectivity
run_test "Docker daemon connectivity" "docker info"

# Runtime registration
run_test "gVisor runtime registered" "docker info" "runsc"

# Configuration file check
DAEMON_JSON="$HOME/.orbstack/config/docker.json"
if [[ -f "$DAEMON_JSON" ]]; then
    log "OrbStack daemon.json exists"
    if grep -q "runsc" "$DAEMON_JSON"; then
        log "runsc configuration found in daemon.json"
        info "Runtime config: $(cat "$DAEMON_JSON" | python3 -c "import json,sys; cfg=json.load(sys.stdin); print(json.dumps(cfg.get('runtimes',{}).get('runsc',{}), indent=2))" 2>/dev/null || echo "Could not parse JSON")"
    else
        warn "runsc not found in daemon.json"
    fi
else
    warn "OrbStack daemon.json not found at $DAEMON_JSON"
fi

# Volume check
run_test "gVisor runtime volume exists" "docker volume ls" "runsc-runtime-binaries"

# Basic gVisor container test
run_test "Basic gVisor container execution" "docker run --rm --runtime=runsc hello-world"

# Kernel version test (should show gVisor's fake kernel)
run_test "gVisor kernel version" "docker run --rm --runtime=runsc ubuntu uname -r" "4.4.0"

# gVisor boot message test
run_test "gVisor boot message in dmesg" "docker run --rm --runtime=runsc ubuntu dmesg" "Starting gVisor"

# Process isolation test
info "Testing process isolation..."
HOST_PROC_COUNT=$(ps aux | wc -l)
CONTAINER_PROC_COUNT=$(docker run --rm --runtime=runsc ubuntu sh -c "ps aux | wc -l" 2>/dev/null || echo "0")
if [[ "$CONTAINER_PROC_COUNT" -gt 0 && "$CONTAINER_PROC_COUNT" -lt "$HOST_PROC_COUNT" ]]; then
    log "Process isolation working (container sees $CONTAINER_PROC_COUNT processes vs host $HOST_PROC_COUNT)"
    TESTS_PASSED=$((TESTS_PASSED + 1))
else
    error "Process isolation may not be working (container: $CONTAINER_PROC_COUNT, host: $HOST_PROC_COUNT)"
    TESTS_FAILED=$((TESTS_FAILED + 1))
fi
TESTS_TOTAL=$((TESTS_TOTAL + 1))

# Network connectivity test
run_test "Network connectivity from gVisor container" "docker run --rm --runtime=runsc ubuntu ping -c 1 google.com"

# File system test
run_test "File system operations" "docker run --rm --runtime=runsc ubuntu sh -c 'echo test > /tmp/test && cat /tmp/test'" "test"

# DNS resolution test
run_test "DNS resolution" "docker run --rm --runtime=runsc ubuntu nslookup google.com"

# Platform verification (should be using systrap)
info "Checking platform configuration..."
if docker run --rm --runtime=runsc ubuntu dmesg 2>/dev/null | grep -q "systrap"; then
    log "Systrap platform confirmed"
elif docker run --rm --runtime=runsc ubuntu dmesg 2>/dev/null | grep -q "Starting gVisor"; then
    log "gVisor running (platform detection inconclusive)"
else
    warn "Could not confirm gVisor platform"
fi

# Performance baseline test
info "Running performance baseline..."
NATIVE_TIME=$(time -p sh -c 'docker run --rm ubuntu echo "test"' 2>&1 | grep real | awk '{print $2}' || echo "0")
GVISOR_TIME=$(time -p sh -c 'docker run --rm --runtime=runsc ubuntu echo "test"' 2>&1 | grep real | awk '{print $2}' || echo "0")
info "Container startup time: native=${NATIVE_TIME}s, gVisor=${GVISOR_TIME}s"

# Summary
echo ""
echo "📊 Test Results"
echo "==============="
echo "✓ Passed: $TESTS_PASSED"
echo "✗ Failed: $TESTS_FAILED"
echo "📈 Total:  $TESTS_TOTAL"

if [[ $TESTS_FAILED -eq 0 ]]; then
    echo ""
    log "🎉 All tests passed! gVisor is working correctly on OrbStack"
    echo ""
    echo "Your OrbStack gVisor setup is ready for agent sandbox use."
    echo ""
    echo "Usage examples:"
    echo "  docker run --runtime=runsc my-agent-image"
    echo "  docker compose run --runtime=runsc agent"
    echo ""
    exit 0
else
    echo ""
    error "❌ Some tests failed. gVisor may not be configured correctly"
    echo ""
    echo "Troubleshooting steps:"
    echo "1. Ensure OrbStack 1.5.0+ is installed: orb --version"
    echo "2. Check daemon.json: cat ~/.orbstack/config/docker.json"
    echo "3. Restart Docker: orb restart docker"
    echo "4. Re-run setup: ./setup.sh"
    echo ""
    exit 1
fi