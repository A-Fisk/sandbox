# Linux gVisor Installation

This document covers installing gVisor runtime on Ubuntu/Debian systems.

## Prerequisites

- Ubuntu 18.04+ or Debian 10+
- Docker installed and running
- sudo access
- Internet connection for package download

## Quick Installation

Run the automated installation script:

```bash
sudo ./scripts/install-gvisor-linux.sh
```

The script will:
1. Validate your OS (Ubuntu/Debian only)
2. Install required APT packages
3. Add the gVisor APT repository
4. Install the `runsc` package
5. Configure Docker daemon with runsc runtime
6. Reload Docker to apply changes
7. Verify the installation

## Manual Installation Steps

If you prefer to install manually:

### 1. Add gVisor APT Repository

```bash
# Install required packages
sudo apt-get update
sudo apt-get install -y apt-transport-https ca-certificates curl gnupg

# Add GPG key
curl -fsSL https://gvisor.dev/archive.key | sudo gpg --dearmor -o /usr/share/keyrings/gvisor-archive-keyring.gpg

# Add repository
echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/gvisor-archive-keyring.gpg] https://storage.googleapis.com/gvisor/releases release main" | sudo tee /etc/apt/sources.list.d/gvisor.list

# Update package list
sudo apt-get update
```

### 2. Install runsc

```bash
sudo apt-get install -y runsc
```

### 3. Configure Docker Daemon

Create or update `/etc/docker/daemon.json`:

```json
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
```

### 4. Reload Docker

```bash
sudo systemctl reload docker
```

## Verification

After installation, verify gVisor is working:

```bash
# Quick verification
make verify-runtime

# Comprehensive tests
make test-gvisor

# Standalone smoke test
./scripts/smoke-test-gvisor.sh
```

## Usage

Run containers with gVisor:

```bash
# Basic usage
docker run --runtime=runsc hello-world

# Interactive shell
docker run --runtime=runsc -it ubuntu:latest bash

# With resource limits
docker run --runtime=runsc --memory=512m --cpus=1.0 alpine:latest
```

## Platform Configuration

gVisor uses the `systrap` platform by default, which works in all environments including VMs. The `kvm` platform is faster but only works on bare metal Linux hosts.

## Troubleshooting

### Runtime Not Found

If `docker info` doesn't show runsc:
1. Check `/etc/docker/daemon.json` syntax with `jq empty /etc/docker/daemon.json`
2. Restart Docker: `sudo systemctl restart docker`
3. Check Docker logs: `sudo journalctl -u docker.service`

### Container Start Failures

If containers fail to start with runsc:
1. Try with verbose logging: `docker run --runtime=runsc --rm -v /tmp:/host-tmp alpine sh -c 'runsc --debug --log=/host-tmp/runsc.log version'`
2. Check for SELinux/AppArmor conflicts
3. Verify platform support: `runsc --platform=systrap version`

### Network Issues

If DNS resolution fails in containers:
1. Add DNS configuration to daemon.json:
   ```json
   {
     "runtimes": { ... },
     "dns": ["8.8.8.8", "1.1.1.1"]
   }
   ```
2. Test with: `docker run --runtime=runsc --rm alpine nslookup google.com`

## Security Notes

- gVisor provides syscall-level isolation via user-space kernel
- Containers cannot access host /proc, /sys, or kernel interfaces directly
- Network traffic still requires firewall/proxy controls (handled in Phase 2)
- File system access is limited to mounted volumes only

## Next Steps

After successful gVisor installation:
1. Proceed to Phase 2: Proxy Interception Core
2. Install mitmproxy on the host system
3. Configure certificate injection for HTTPS interception

For macOS installation, see plan 01-02 documentation.