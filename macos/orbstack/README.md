# macOS OrbStack gVisor Setup

This directory contains tools for setting up gVisor (runsc) runtime on macOS using OrbStack.

## Overview

OrbStack provides the best developer experience for running Docker on macOS with gVisor sandbox isolation. This setup uses a volume-based installer approach that persists across OrbStack restarts and configures the systrap platform (required for VM environments).

## Prerequisites

- macOS (Intel or Apple Silicon)
- [OrbStack](https://orbstack.dev/) 1.5.0 or later
- Docker available through OrbStack

### Install OrbStack

```bash
# Via Homebrew
brew install --cask orbstack

# Or download directly from https://orbstack.dev
```

## Quick Start

Run the automated setup script:

```bash
./setup.sh
```

This will:
1. Validate OrbStack version and Docker availability
2. Run the Alpine installer container to download and configure gVisor
3. Update `~/.orbstack/config/docker.json` with systrap runtime configuration
4. Restart Docker Engine and verify the installation

## Manual Setup

If you prefer to run the steps manually:

1. **Run the installer:**
   ```bash
   docker compose run --rm runsc-installer
   ```

2. **Restart Docker Engine:**
   ```bash
   orb restart docker
   ```

3. **Verify installation:**
   ```bash
   docker run --rm --runtime=runsc hello-world
   ```

## Verification

Use the verification script to test your installation:

```bash
./verify.sh
```

This runs a comprehensive test suite including:
- Runtime registration check
- gVisor kernel isolation verification
- Process isolation test
- Network connectivity test
- Performance baseline

## Usage

### Command Line

```bash
# Run a container with gVisor isolation
docker run --runtime=runsc ubuntu

# Interactive shell
docker run -it --runtime=runsc ubuntu bash

# With port mapping and volumes
docker run --runtime=runsc -p 8080:8080 -v ./code:/workspace my-agent-image
```

### Docker Compose

```yaml
services:
  agent:
    image: my-agent-image
    runtime: runsc
    ports:
      - "8080:8080"
    volumes:
      - ./code:/workspace
```

## Configuration

### daemon.json Location

OrbStack uses a non-standard daemon configuration path:
- **OrbStack:** `~/.orbstack/config/docker.json`
- **Standard Docker:** `/etc/docker/daemon.json`

### Runtime Configuration

The installer configures the runtime with systrap platform:

```json
{
  "runtimes": {
    "runsc": {
      "path": "/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc",
      "runtimeArgs": ["--platform=systrap"]
    }
  }
}
```

**Why systrap?** The systrap platform is required for VM environments like OrbStack. The KVM platform is not available in nested virtualization scenarios.

### Volume Persistence

The gVisor binaries are stored in a Docker volume named `runsc-runtime-binaries`. This persists across:
- OrbStack restarts
- Docker Engine restarts
- macOS reboots

## Troubleshooting

### Common Issues

**"runtime not found" error:**
- Check if daemon.json was updated: `cat ~/.orbstack/config/docker.json`
- Restart Docker Engine: `orb restart docker`
- Re-run the installer

**Container startup failures:**
- Verify OrbStack version: `orb --version` (need 1.5.0+)
- Check Docker is running: `docker info`
- Run verification script: `./verify.sh`

**Performance concerns:**
- gVisor adds minimal overhead for typical agent workloads
- Use `--network=host` for maximum network performance if isolation requirements allow
- Enable rootfs overlay for file-intensive operations

### Debugging

Enable debug logging by modifying daemon.json:

```json
{
  "runtimes": {
    "runsc": {
      "path": "/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc",
      "runtimeArgs": [
        "--platform=systrap",
        "--debug",
        "--debug-log=/tmp/runsc-debug.log"
      ]
    }
  }
}
```

Then check logs: `tail -f /tmp/runsc-debug.log`

## Architecture Notes

### Network Flow for mitmproxy

This setup is designed to work with mitmproxy running on the macOS host:

```
Agent Container (gVisor) → host.docker.internal:8080 → mitmproxy (macOS)
```

Key points:
- Use `host.docker.internal` to reach the macOS host from containers
- Configure `HTTP_PROXY` and `HTTPS_PROXY` environment variables
- Inject mitmproxy's CA certificate into the container trust store

### Security Model

gVisor provides defense-in-depth beyond standard Docker isolation:
- **Syscall interception:** All system calls go through gVisor's userspace kernel
- **Reduced attack surface:** Only ~70 restricted host syscalls vs ~350+ direct kernel calls
- **Application kernel:** Written in memory-safe Go vs unsafe kernel C

This makes kernel escape significantly more difficult while maintaining application compatibility.

## Files

- `compose.yml` - Alpine installer container definition
- `setup.sh` - Automated setup script with validation
- `verify.sh` - Comprehensive verification and testing
- `README.md` - This documentation

## Related Documentation

- [OrbStack Docker Documentation](https://docs.orbstack.dev/docker/)
- [gVisor Installation Guide](https://gvisor.dev/docs/user_guide/install/)
- [gVisor Platform Guide](https://gvisor.dev/docs/architecture_guide/platforms/)