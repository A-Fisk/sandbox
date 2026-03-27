# Agent Sandbox Makefile
#
# Build and validation targets for the gVisor-based agent sandbox.

.PHONY: help verify-runtime test-gvisor install-linux install-macos clean build smoke-test test-all

# Default target
help:
	@echo "Agent Sandbox - Available targets:"
	@echo ""
	@echo "Installation:"
	@echo "  install-linux    - Install gVisor runtime on Linux (requires sudo)"
	@echo "  install-macos    - Install gVisor runtime on macOS via OrbStack"
	@echo ""
	@echo "Validation:"
	@echo "  verify-runtime   - Verify gVisor runtime is available and working"
	@echo "  test-gvisor      - Run comprehensive gVisor functionality tests"
	@echo ""
	@echo "Build & Testing:"
	@echo "  build           - Build the sandbox base Docker image"
	@echo "  smoke-test      - Run comprehensive smoke tests (requires gVisor)"
	@echo "  test-all        - Run all verification and smoke tests"
	@echo ""
	@echo "Cleanup:"
	@echo "  clean           - Remove temporary test files"

# Build the sandbox base Docker image
build:
	@echo "🔨 Building sandbox base Docker image..."
	docker build -t sandbox-base:latest .
	@echo "✅ Build complete: sandbox-base:latest"

# Run comprehensive smoke tests with dependency chain
smoke-test: verify-runtime build
	@echo "🧪 Running comprehensive gVisor smoke tests..."
	./scripts/smoke-test.sh

# Run all tests in proper order
test-all: verify-runtime build smoke-test
	@echo "🎯 All verification and smoke tests completed successfully!"

# Verify that the runsc runtime is available in Docker
verify-runtime:
	@echo "🔍 Verifying gVisor runtime availability..."
	@echo ""

	@# Check if Docker is available
	@if ! command -v docker >/dev/null 2>&1; then \
		echo "❌ Docker is not installed or not in PATH"; \
		exit 1; \
	fi

	@# Check if runsc runtime is listed in Docker info
	@echo "Checking Docker runtime list..."
	@if ! docker info --format '{{json .Runtimes}}' 2>/dev/null | grep -q '"runsc"'; then \
		echo "❌ runsc runtime not found in Docker"; \
		echo ""; \
		echo "Available runtimes:"; \
		docker info --format '{{range $$k, $$v := .Runtimes}}{{$$k}} {{end}}' 2>/dev/null || echo "Unable to list runtimes"; \
		echo ""; \
		echo "To fix this:"; \
		echo "  Linux: sudo ./scripts/install-gvisor-linux.sh"; \
		echo "  macOS: make install-macos"; \
		exit 1; \
	fi

	@echo "✅ runsc runtime found in Docker"
	@echo ""

	@# Test basic functionality with hello-world
	@echo "Testing basic gVisor functionality..."
	@if docker run --runtime=runsc --rm hello-world >/dev/null 2>&1; then \
		echo "✅ Basic gVisor test passed"; \
	else \
		echo "❌ Basic gVisor test failed"; \
		echo ""; \
		echo "This could indicate:"; \
		echo "  - gVisor runtime is not properly configured"; \
		echo "  - Container runtime conflicts"; \
		echo "  - Platform-specific issues (try --platform=systrap)"; \
		echo ""; \
		echo "Run 'make test-gvisor' for detailed diagnostics"; \
		exit 1; \
	fi

	@echo ""
	@echo "🎉 gVisor runtime verification successful!"

# Run comprehensive gVisor tests
test-gvisor: verify-runtime
	@echo "🧪 Running comprehensive gVisor tests..."
	@echo ""

	@# Test with different container images
	@echo "Testing with Alpine Linux..."
	@docker run --runtime=runsc --rm alpine:latest echo "Alpine test passed" || \
		(echo "❌ Alpine test failed" && exit 1)

	@echo "Testing with Ubuntu..."
	@docker run --runtime=runsc --rm ubuntu:latest echo "Ubuntu test passed" || \
		(echo "❌ Ubuntu test failed" && exit 1)

	@# Test DNS resolution
	@echo "Testing DNS resolution inside gVisor container..."
	@docker run --runtime=runsc --rm alpine:latest nslookup google.com >/dev/null 2>&1 || \
		(echo "❌ DNS resolution test failed" && exit 1)
	@echo "✅ DNS resolution test passed"

	@# Test non-root user
	@echo "Testing non-root user execution..."
	@USER_TEST=$$(docker run --runtime=runsc --rm --user 1000:1000 alpine:latest id -u 2>/dev/null); \
	if [ "$$USER_TEST" = "1000" ]; then \
		echo "✅ Non-root user test passed"; \
	else \
		echo "❌ Non-root user test failed (got UID: $$USER_TEST)"; \
		exit 1; \
	fi

	@# Test resource limits
	@echo "Testing resource constraints..."
	@docker run --runtime=runsc --rm --memory=64m alpine:latest echo "Memory limit test passed" || \
		(echo "❌ Memory limit test failed" && exit 1)

	@echo ""
	@echo "🎉 All gVisor tests passed!"

# Install gVisor on Linux
install-linux:
	@if [ "$$(uname)" != "Linux" ]; then \
		echo "❌ This target is for Linux systems only"; \
		echo "   For macOS, use: make install-macos"; \
		exit 1; \
	fi
	@echo "🐧 Installing gVisor on Linux..."
	@sudo ./scripts/install-gvisor-linux.sh

# Install gVisor on macOS (placeholder - will be implemented in plan 01-02)
install-macos:
	@if [ "$$(uname)" != "Darwin" ]; then \
		echo "❌ This target is for macOS systems only"; \
		echo "   For Linux, use: make install-linux"; \
		exit 1; \
	fi
	@echo "🍎 macOS gVisor installation..."
	@echo "❌ Not yet implemented - will be available in plan 01-02"
	@exit 1

# Clean up temporary files
clean:
	@echo "🧹 Cleaning up temporary files..."
	@# Remove any test containers that might be stuck
	@docker container prune -f >/dev/null 2>&1 || true
	@echo "✅ Cleanup complete"