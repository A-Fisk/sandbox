# Sandbox Container Image Documentation

## Overview

The `sandbox-base` container image provides a hardened, security-focused foundation for running agent workloads in gVisor-isolated environments. This image is specifically designed for the Agent Sandbox project and implements defense-in-depth security practices.

## Security Features

### Non-Root User Configuration
- **User**: `sandbox` (UID 10000, GID 10001)
- **Rationale**: Prevents privilege escalation and reduces attack surface
- **Implementation**: All processes run as non-root by default, with explicit numeric UID for consistency across environments

### Minimal Package Set
The image includes only essential packages to minimize the attack surface:
- `ca-certificates` - SSL/TLS certificate validation for HTTPS connections
- `curl` - HTTP client for API calls and web requests
- `dnsutils` - DNS resolution tools (`nslookup`, `dig`) for network testing
- `procps` - Process utilities (`ps`, `top`) for system monitoring

### gVisor Isolation
- Designed to run exclusively with `--runtime=runsc` for kernel-level isolation
- User-space kernel prevents container escape via syscall interception
- Network stack isolation protects host networking

## Usage Examples

### Basic Container Run
```bash
docker run --rm -it --runtime=runsc --dns 1.1.1.1 sandbox-base:latest
```

### Mount Workspace for Development
```bash
docker run --rm -it --runtime=runsc --dns 1.1.1.1 \
  -v $(pwd):/workspace \
  sandbox-base:latest
```

### Execute Specific Command
```bash
docker run --rm --runtime=runsc --dns 1.1.1.1 \
  sandbox-base:latest \
  curl -s https://api.github.com/repos/google/gvisor/releases/latest
```

### Run with Resource Limits
```bash
docker run --rm -it --runtime=runsc --dns 1.1.1.1 \
  --memory=512m --cpus=1 \
  sandbox-base:latest
```

## Required Flags Explanation

### `--runtime=runsc`
**Purpose**: Enables gVisor isolation instead of default runc runtime
**Requirement**: Essential for sandbox security - provides user-space kernel with syscall interception
**Effect**: All container system calls are handled by gVisor's sandboxed kernel rather than the host kernel

### `--dns 1.1.1.1`
**Purpose**: Explicit DNS server for name resolution inside gVisor containers
**Requirement**: gVisor's network stack cannot reach Docker's default DNS server (127.0.0.11)
**Alternative**: You can also use `--dns 8.8.8.8` or other public DNS servers
**Effect**: Ensures reliable DNS resolution for external API calls and package installations

## User and Permission Model

### Security Context
- **Process UID**: 10000 (sandbox user)
- **Process GID**: 10001 (sandbox group)
- **Home Directory**: None (--no-create-home for security)
- **Shell**: `/bin/bash`
- **Working Directory**: `/workspace` (owned by sandbox user)

### File Permissions
- Container processes cannot write to system directories
- `/workspace` directory is writable by the sandbox user
- Mount points inherit host permissions but are accessed as UID 10000

### Privilege Restrictions
- No sudo access or privilege escalation capabilities
- Cannot access host devices or kernel interfaces
- Limited to user-space operations only

## Installed Packages

| Package | Purpose | Justification |
|---------|---------|---------------|
| `ca-certificates` | SSL/TLS certificate validation | Required for HTTPS API calls and secure connections |
| `curl` | HTTP client library | Essential tool for web requests, API calls, and downloads |
| `dnsutils` | DNS resolution tools | Network diagnostics and connectivity testing |
| `procps` | Process monitoring utilities | System monitoring and process management |

## Build and Testing

### Building the Image
```bash
# Using Makefile (recommended)
make build

# Direct Docker build
docker build -t sandbox-base:latest .
```

### Running Tests
```bash
# Full test suite including gVisor verification
make smoke-test

# All tests with prerequisites
make test-all

# Just verify gVisor runtime availability
make verify-runtime
```

## Troubleshooting

### DNS Resolution Failures
**Symptoms**: `nslookup` or `curl` commands fail with "Name or service not known"
**Cause**: Missing `--dns` flag causes gVisor to be unable to reach Docker's DNS server
**Solution**: Always include `--dns 1.1.1.1` flag when running containers

### Runtime Not Found Errors
**Symptoms**: `docker: Error response from daemon: Unknown runtime specified runsc`
**Cause**: gVisor runtime not installed or not configured in Docker daemon
**Solution**:
- Linux: Run `sudo ./scripts/install/linux-gvisor-install.sh`
- macOS: Run `make install-macos` (requires OrbStack)

### Permission Denied Errors
**Symptoms**: Cannot write files or execute commands in mounted directories
**Cause**: Host file permissions conflict with container UID 10000
**Solution**:
```bash
# Fix host directory permissions
chown -R 10000:10001 ./your-project-directory

# Or run with user override (less secure)
docker run --user 0:0 --runtime=runsc --dns 1.1.1.1 sandbox-base:latest
```

### Container Start Failures
**Symptoms**: Container exits immediately or fails to start
**Cause**: gVisor platform configuration issues (especially on macOS VMs)
**Solution**: Ensure gVisor uses `systrap` platform (KVM not available in VMs)
- Check daemon.json includes: `"runtimeArgs": ["--platform=systrap"]`

### Network Connectivity Issues
**Symptoms**: External network requests time out or fail
**Cause**: gVisor network isolation preventing expected connectivity
**Solution**:
- Verify DNS resolution works first: `nslookup google.com 1.1.1.1`
- Test with minimal network commands before complex applications
- Ensure host network connectivity is stable

## Integration with Agent Workflows

This container image is designed as the foundation for:
- Claude Code execution environments
- OpenCode sandboxed development
- Custom LLM agent workflows with network monitoring
- Automated testing in isolated environments

For agent-specific usage patterns, see the main project documentation and the Phase 2 proxy integration guides.