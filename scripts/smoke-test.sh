#!/usr/bin/env bash
set -euo pipefail

# Function to build base image if needed
build_image_if_needed() {
    echo "🔧 Checking if sandbox-base:latest exists..."
    if ! docker image inspect sandbox-base:latest >/dev/null 2>&1; then
        echo "📦 Building sandbox-base:latest..."
        docker build -t sandbox-base:latest .
        echo "✅ Image built successfully"
    else
        echo "✅ sandbox-base:latest already exists"
    fi
    echo ""
}

# Test 1: gVisor kernel verification
test_gvisor_kernel() {
    echo "🧪 Test 1: Verifying gVisor kernel..."

    local output
    if ! output=$(docker run --rm --runtime=runsc --dns 1.1.1.1 sandbox-base:latest cat /proc/version 2>&1); then
        echo "❌ Failed to run container with gVisor runtime"
        echo "Output: $output"
        exit 1
    fi

    echo "Kernel version: $output"

    if echo "$output" | grep -qi "gvisor"; then
        echo "✅ Test 1 passed: gVisor kernel detected"
    else
        echo "❌ Test 1 failed: gVisor kernel not detected in output"
        echo "Expected 'gVisor' (case insensitive) in: $output"
        exit 1
    fi
    echo ""
}

# Test 2: Non-root user verification
test_nonroot_user() {
    echo "🧪 Test 2: Verifying non-root user..."

    local output
    if ! output=$(docker run --rm --runtime=runsc --dns 1.1.1.1 sandbox-base:latest id 2>&1); then
        echo "❌ Failed to check user identity in container"
        echo "Output: $output"
        exit 1
    fi

    echo "User identity: $output"

    if echo "$output" | grep -q "uid=10000" && echo "$output" | grep -q "gid=10001"; then
        echo "✅ Test 2 passed: Running as expected non-root user (UID 10000, GID 10001)"
    else
        echo "❌ Test 2 failed: Not running as expected user"
        echo "Expected uid=10000 and gid=10001 in: $output"
        exit 1
    fi
    echo ""
}

# Test 3: DNS resolution verification
test_dns_resolution() {
    echo "🧪 Test 3: Verifying DNS resolution..."

    local output
    if ! output=$(docker run --rm --runtime=runsc --dns 1.1.1.1 sandbox-base:latest nslookup google.com 1.1.1.1 2>&1); then
        echo "❌ DNS resolution command failed"
        echo "Output: $output"
        exit 1
    fi

    if echo "$output" | grep -q "Address:"; then
        echo "✅ Test 3 passed: DNS resolution working"
        echo "Sample DNS output: $(echo "$output" | grep "Address:" | head -1)"
    else
        echo "❌ Test 3 failed: No address found in DNS resolution"
        echo "Output: $output"
        exit 1
    fi
    echo ""
}

# Test 4: Basic system tools verification
test_system_tools() {
    echo "🧪 Test 4: Verifying system tools availability..."

    local curl_path
    if ! curl_path=$(docker run --rm --runtime=runsc --dns 1.1.1.1 sandbox-base:latest which curl 2>&1); then
        echo "❌ Failed to locate curl binary"
        echo "Output: $curl_path"
        exit 1
    fi

    if [[ "$curl_path" == "/usr/bin/curl" ]]; then
        echo "✅ Test 4 passed: curl available at expected path ($curl_path)"
    else
        echo "❌ Test 4 failed: curl not found at expected path"
        echo "Found at: $curl_path (expected /usr/bin/curl)"
        exit 1
    fi
    echo ""
}

# Main execution
main() {
    echo "🚀 Starting comprehensive gVisor smoke tests..."
    echo "================================================"
    echo ""

    # Build image if needed
    build_image_if_needed

    # Run all tests
    test_gvisor_kernel
    test_nonroot_user
    test_dns_resolution
    test_system_tools

    echo "================================================"
    echo "🎉 SUCCESS: All smoke tests passed!"
    echo ""
    echo "Summary:"
    echo "  ✅ gVisor kernel verified"
    echo "  ✅ Non-root user (UID 10000) verified"
    echo "  ✅ DNS resolution working"
    echo "  ✅ System tools available"
    echo ""
    echo "Your gVisor sandbox environment is ready to use!"
}

# Run main function
main "$@"