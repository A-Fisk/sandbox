# macOS VM Options for gVisor (runsc)

**Project:** Agent Sandbox (Docker + gVisor + mitmproxy)
**Researched:** 2026-03-26
**Overall Confidence:** MEDIUM — Core architecture is well-documented; OrbStack-specific gVisor compatibility has one confirmed gap (KVM platform), community reports of systrap working but no authoritative OrbStack+gVisor confirmation found

---

## The Fundamental Constraint

gVisor requires a Linux kernel. On macOS, every approach to running `docker run --runtime=runsc` requires a Linux VM underneath. The question is which VM layer is thinnest, most transparent, and best-supported for gVisor's requirements.

The three approaches in order of recommended priority:

1. **OrbStack** — best DX, transparent Docker socket, systrap platform required (KVM unavailable)
2. **Lima** — more control, manual setup, solid alternative
3. **Docker Desktop** — works but involves a complex workaround for runtime installation; not recommended

---

## gVisor Platform Selection for VM Environments

Understanding which gVisor platform to use is critical before choosing a VM tool. gVisor has three platforms:

| Platform | Status | How It Works | VM Suitability |
|----------|--------|--------------|----------------|
| **systrap** | Default (since mid-2023) | Uses `SECCOMP_RET_TRAP` to intercept syscalls | **Recommended for VMs** |
| **KVM** | Available | Uses hardware virtualization extensions | Bare-metal only; poor nested-VM performance |
| **ptrace** | Deprecated | Uses `PTRACE_SYSEMU` | Universally compatible but being removed |

**For all macOS VM scenarios: use systrap.** KVM requires nested virtualization. OrbStack does not support nested KVM on Apple Silicon (planned but unimplemented as of October 2024). Lima with QEMU on Apple Silicon similarly cannot offer nested KVM. Lima with VZ on macOS also depends on Apple's Virtualization.framework, which does not expose nested virtualization for guest KVM use.

The systrap platform requires `SECCOMP_RET_TRAP` support in the host kernel — this has been available since Linux 3.x and is present in all modern VM environments including OrbStack (kernel 6.5+ confirmed).

---

## Option 1: OrbStack (Recommended)

### What OrbStack Provides

OrbStack runs a lightweight Linux VM using Apple's Hypervisor.framework (similar to WSL2 architecture, not QEMU). It forwards the Docker Engine socket to macOS, so `docker` commands on the macOS terminal communicate transparently with Docker Engine running inside the VM.

Key properties relevant to this project:
- Docker socket forwarded to macOS host — `docker run --runtime=runsc` works from the macOS terminal
- Containers automatically inherit macOS proxy settings (HTTP/HTTPS/SOCKS)
- Host networking (`--net host`) is natively supported — containers can reach macOS `localhost` and vice versa
- `host.docker.internal` resolves to the macOS host from containers
- Linux kernel version: 6.5.x (as of v1.5, March 2024)
- Seccomp fully supported as of OrbStack v1.5.0 (released March 21, 2024) — earlier versions had a seccomp suspension bug affecting CRIU and potentially gVisor

**GOTCHA:** KVM nested virtualization is explicitly not supported on Apple Silicon. The OrbStack team confirmed in October 2024: "This is planned" but no ETA. The gVisor KVM platform will fail. You must use systrap.

**GOTCHA:** OrbStack has a separate Docker daemon config at `~/.orbstack/config/docker.json`, not the standard `/etc/docker/daemon.json`. The `runsc install` command writes to `/etc/docker/daemon.json` inside the VM — you need to ensure OrbStack's daemon picks this up.

### Installing gVisor in OrbStack

OrbStack does not expose a shell into the Docker Engine VM directly via the standard `orb` commands (those target Linux Machines, not the Docker Engine VM). The recommended path mirrors the Docker Desktop approach: install the `runsc` binary via a Docker volume and configure the daemon.

**Step 1: Verify OrbStack version is 1.5.0+**

```bash
orb --version
```

Update via the OrbStack GUI or `brew upgrade orbstack` if below 1.5.0.

**Step 2: Create the runsc installer Compose file**

Save as `~/runsc-install/compose.yml`:

```yaml
services:
  runsc-installer:
    image: alpine:3.20
    volumes:
      - type: volume
        source: runsc-runtime-binaries
        target: /install/
      - type: bind
        source: ~/.orbstack/config
        target: /etc/docker
    command:
      - sh
      - -c
      - |
        set -e
        ARCH=$(uname -m)
        URL=https://storage.googleapis.com/gvisor/releases/release/latest/$${ARCH}
        echo "Downloading runsc for $${ARCH}..."
        wget $${URL}/runsc $${URL}/runsc.sha512 \
          $${URL}/containerd-shim-runsc-v1 $${URL}/containerd-shim-runsc-v1.sha512
        sha512sum -c runsc.sha512 -c containerd-shim-runsc-v1.sha512
        rm -f *.sha512
        chmod a+rx runsc containerd-shim-runsc-v1
        mv runsc containerd-shim-runsc-v1 /install/
        /install/runsc install --config-file /etc/docker/docker.json

volumes:
  runsc-runtime-binaries:
    name: runsc-runtime-binaries
```

**Step 3: Run the installer**

```bash
cd ~/runsc-install
docker compose run --rm runsc-installer
```

**Step 4: Verify daemon.json was updated**

```bash
cat ~/.orbstack/config/docker.json
```

You should see a `runtimes` entry like:

```json
{
  "runtimes": {
    "runsc": {
      "path": "/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc"
    }
  }
}
```

If the `runsc install` command did not auto-populate (it may not detect OrbStack's config path), add manually:

```json
{
  "runtimes": {
    "runsc": {
      "path": "/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc",
      "runtimeArgs": [
        "--platform=systrap"
      ]
    }
  }
}
```

**Step 5: Restart the Docker Engine**

```bash
orb restart docker
```

Do NOT use the OrbStack app's "Restart" option — use the CLI command to avoid config resets.

**Step 6: Test**

```bash
docker run --rm --runtime=runsc ubuntu dmesg | head -5
```

Expected output contains `Starting gVisor...`.

```bash
docker run --rm --runtime=runsc ubuntu uname -r
```

Expected output shows gVisor's kernel version (typically `4.4.0` — this is the version gVisor presents to sandboxed processes, not the host kernel).

**Step 7: Force systrap explicitly (optional but recommended)**

If you want to be explicit and avoid any fallback:

```json
{
  "runtimes": {
    "runsc": {
      "path": "/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc",
      "runtimeArgs": ["--platform=systrap"]
    },
    "runsc-debug": {
      "path": "/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc",
      "runtimeArgs": [
        "--platform=systrap",
        "--debug-log=/tmp/runsc/",
        "--debug",
        "--strace"
      ]
    }
  }
}
```

### Known OrbStack Limitations for This Project

| Limitation | Impact | Mitigation |
|------------|--------|------------|
| No nested KVM | Cannot use gVisor KVM platform | Use systrap (default) |
| Docker daemon config path is non-standard | `runsc install` may write to wrong location | Edit `~/.orbstack/config/docker.json` manually |
| Config may reset if OrbStack app Settings are changed | Runtime config lost after Settings save | Re-run installer; avoid touching Docker Settings in the app |
| OrbStack Linux Machines and Docker Engine share VM resources | Resource contention if running both | Set CPU/memory limits in OrbStack Settings |

### OrbStack Developer Experience

From the macOS terminal, after setup:

```bash
# This works transparently — no `orb` prefix needed
docker run --runtime=runsc --rm -it ubuntu bash

# Compose works too
docker compose run --runtime=runsc agent-container

# Check what's running
docker ps
```

The Docker socket is forwarded so `DOCKER_HOST` doesn't need to be set. This is the closest experience to running Docker natively on Linux.

---

## Option 2: Lima

Lima is a lower-level VM tool that creates named Linux VMs and can expose a Docker socket. It requires more setup but gives full control over the VM configuration including what's installed inside.

### Lima Architecture

Two VM types matter for macOS:

| Type | Hypervisor | Default on macOS | Notes |
|------|-----------|-----------------|-------|
| **VZ** | Apple Virtualization.framework | Yes (macOS 13.5+, Lima v1.0+) | Fast, uses hardware virtualization |
| **QEMU** | QEMU/TCG | Older Lima versions | Slower, but more configurable; required for cross-arch emulation |

Both VZ and QEMU use `gvisor-tap-vsock` for user-mode networking (confusingly named — this is Lima's networking layer, not the gVisor container runtime).

Neither VZ nor QEMU on Apple Silicon supports nested KVM. The same constraint as OrbStack applies: use gVisor's systrap platform.

### Lima Setup Steps

**Step 1: Install prerequisites**

```bash
brew install lima docker docker-compose
```

**Step 2: Create Lima VM with Docker**

Lima ships with a Docker example template. Start from it:

```bash
limactl start --name=docker template://docker
```

Or with explicit VZ configuration for better performance on macOS 13.5+:

```bash
cat > /tmp/docker-gvisor.yaml << 'EOF'
vmType: vz
os: Linux
arch: host
memory: 4GiB
cpus: 4
disk: 60GiB

images:
  - location: "https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-arm64.img"
    arch: aarch64
  - location: "https://cloud-images.ubuntu.com/releases/24.04/release/ubuntu-24.04-server-cloudimg-amd64.img"
    arch: x86_64

mounts:
  - location: "~"
    writable: true
  - location: "/tmp/lima"
    writable: true

containerd:
  system: false
  user: false

provision:
  - mode: system
    script: |
      #!/bin/bash
      set -eux
      # Install Docker Engine
      curl -fsSL https://get.docker.com | sh
      usermod -aG docker ${LIMA_CIDATA_USER}
      systemctl enable docker
      systemctl start docker

      # Install gVisor
      ARCH=$(uname -m)
      URL="https://storage.googleapis.com/gvisor/releases/release/latest/${ARCH}"
      wget -O /usr/local/bin/runsc "${URL}/runsc"
      wget -O /usr/local/bin/runsc.sha512 "${URL}/runsc.sha512"
      cd /usr/local/bin && sha512sum -c runsc.sha512
      chmod a+rx /usr/local/bin/runsc

      # Configure Docker to use runsc with systrap
      runsc install -- --platform=systrap
      systemctl restart docker

portForwards:
  - guestSocket: "/var/run/docker.sock"
    hostSocket: "{{.Dir}}/sock/docker.sock"
EOF

limactl start /tmp/docker-gvisor.yaml
```

**Step 3: Set DOCKER_HOST**

```bash
export DOCKER_HOST="unix://${HOME}/.lima/docker-gvisor/sock/docker.sock"
# Add to ~/.zshrc for persistence:
echo 'export DOCKER_HOST="unix://${HOME}/.lima/docker-gvisor/sock/docker.sock"' >> ~/.zshrc
```

**Step 4: Test**

```bash
docker run --rm hello-world
docker run --rm --runtime=runsc ubuntu dmesg | head -5
```

**Step 5: Access the VM for maintenance**

```bash
limactl shell docker-gvisor
# Inside the VM:
sudo runsc install -- --platform=systrap
sudo systemctl restart docker
```

### Lima Advantages Over OrbStack

- Full shell access to the VM via `limactl shell` — you can install software, edit files, debug
- Standard Linux VM: `/etc/docker/daemon.json` works normally
- `runsc install` writes to the correct location
- Reproducible setup: Lima YAML is versionable

### Lima Disadvantages

- Requires setting `DOCKER_HOST` manually (or via `docker context`)
- No automatic macOS proxy inheritance — you must configure proxy settings inside the VM
- More setup steps, more maintenance surface
- Bind mount performance is slower than OrbStack's virtiofs implementation

---

## Option 3: Docker Desktop

### How It Works

Docker Desktop on macOS runs Docker Engine inside an internal Linux VM. Custom runtimes can be installed via a Docker volume workaround, as the VM filesystem is not directly user-accessible.

The approach is essentially the same as OrbStack but with two additional pain points:

1. **Config reset problem:** Docker Desktop rewrites `~/.docker/daemon.json` whenever you change any setting in the Preferences UI. Every UI change after the gVisor setup can wipe your runtime config. Mitigation: never touch Docker Settings in the UI after setup, and re-run the installer if config is lost.

2. **Restart behavior:** "Restart Docker Desktop" from the system tray does NOT reliably apply daemon.json changes. You must Quit Docker Desktop completely and relaunch it.

### Docker Desktop Install Steps

```bash
# Create compose.yml (same as OrbStack installer above but with ~/.docker binding)
# Key difference: bind ~/.docker not ~/.orbstack/config

# In compose.yml, change:
#   source: ~/.docker
# instead of ~/.orbstack/config

docker compose run --rm runsc-installer

# Quit Docker Desktop completely (not restart)
# Relaunch Docker Desktop
docker run --rm --runtime=runsc ubuntu dmesg
```

### Docker Desktop Verdict

**Not recommended for this project.** The config reset behavior is fragile in a team setting, and the DX gap versus OrbStack is significant. Use Docker Desktop only if OrbStack is not an option (e.g., corporate device policies).

---

## Developer Experience Comparison

| Aspect | OrbStack | Lima | Docker Desktop |
|--------|----------|------|----------------|
| `docker run` from macOS terminal | Transparent, no setup | Requires `DOCKER_HOST` env var | Transparent, no setup |
| `--runtime=runsc` support | Yes, via volume install | Yes, via `runsc install` in VM | Yes, via volume workaround |
| Shell into Docker VM for debugging | Via debug shell (containers only) | `limactl shell <name>` | Not available |
| macOS proxy auto-inheritance | Yes, automatic | No, manual config | Yes, with Preferences |
| Bind mount performance | Fast (virtiofs) | Moderate | Moderate (virtiofs available) |
| Config stability | Medium (volume-based, survives restarts) | High (standard Linux, `/etc/docker/daemon.json`) | Low (UI resets daemon.json) |
| ARM64 / Apple Silicon support | Yes (native) | Yes (native via VZ) | Yes |
| KVM nested virt for gVisor | No | No | No |
| Setup complexity | Low-Medium | Medium-High | Medium |

---

## Network Considerations: mitmproxy Interactive Prompt

This section addresses the specific challenge of the mitmproxy interactive CLI prompt: when a container inside the gVisor sandbox makes a non-whitelisted HTTP request, the proxy must block the request and display a prompt to the operator on the macOS host.

### The Network Layers

```
macOS terminal (operator sees prompt)
    |
    | Docker socket (Unix socket forwarded by OrbStack/Lima)
    v
Linux VM
    |
    | Docker bridge / host networking
    v
gVisor container (agent runs here)
    |
    | All TCP traffic
    v
mitmproxy (running WHERE?)
```

The critical question is where mitmproxy runs and how it surfaces the interactive prompt to the macOS operator.

### Architecture Option A: mitmproxy Inside the Container (Sidecar or Same Container)

If mitmproxy runs inside the gVisor container alongside the agent, the interactive prompt (mitmproxy's TUI) would be rendered inside the container. The operator can access it by attaching to the container:

```bash
docker attach <container-id>
```

Or by running mitmproxy in the container with stdin/stdout connected to the macOS terminal via `docker run -it`.

**GOTCHA:** gVisor's network stack is more limited than a standard Linux network stack. Transparent mode in mitmproxy requires `iptables` or `nftables` to redirect traffic — these may not be fully functional inside a gVisor container because gVisor implements its own network stack (netstack). Specifically:

- `iptables` inside a gVisor container requires `--net-raw` passed to runsc
- Raw socket operations needed by iptables may be restricted
- From the gVisor docs: to run docker within gVisor, runsc must be enabled to allow raw sockets by passing `--net-raw` to runsc

For `daemon.json`:

```json
{
  "runtimes": {
    "runsc": {
      "path": "/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc",
      "runtimeArgs": [
        "--platform=systrap",
        "--net-raw"
      ]
    }
  }
}
```

**Alternative to iptables inside container:** Use mitmproxy's `--mode regular` (explicit proxy mode) and configure the agent's environment variables to use it:

```bash
HTTP_PROXY=http://127.0.0.1:8080 HTTPS_PROXY=http://127.0.0.1:8080 \
docker run --runtime=runsc -e HTTP_PROXY=http://mitmproxy:8080 ...
```

This avoids the iptables requirement entirely.

### Architecture Option B: mitmproxy on the macOS Host, Container Uses Explicit Proxy

The cleanest architecture for the interactive CLI prompt:

1. mitmproxy runs on the macOS host (outside the VM, outside the container)
2. The agent container is configured with `HTTP_PROXY` / `HTTPS_PROXY` pointing at `host.docker.internal:8080` (OrbStack) or the VM's host IP
3. When a non-whitelisted request arrives, mitmproxy blocks and shows the prompt in the macOS terminal where mitmproxy is running
4. The operator sees the prompt directly — no `docker attach` required

**OrbStack networking:** `host.docker.internal` resolves to the macOS host from inside containers. Containers can reach services running on the macOS host at this hostname.

**Lima networking:** The macOS host is reachable from the VM at `192.168.5.2` (default Lima host IP) or via `host.lima.internal`.

**GOTCHA:** mitmproxy's local capture mode (which captures traffic from the same machine) does NOT work here — it only intercepts traffic on the machine it runs on, not traffic from a container in a VM. You need explicit proxy mode or transparent proxy mode with iptables at the VM network layer.

### Architecture Option C: mitmproxy Inside the VM (Outside the Container)

Run mitmproxy as a service inside the Linux VM. Set up iptables in the VM to redirect all container traffic through mitmproxy (transparent mode). The interactive prompt runs inside the VM, requiring SSH access to the VM terminal.

This is more complex and the prompt is less accessible. Not recommended.

### Recommended Network Architecture

```
macOS Terminal
  - mitmproxy runs here (explicit proxy mode, port 8080)
  - Operator sees interactive CLI prompt here

OrbStack Linux VM
  - Docker Engine runs here
  - gVisor container runs here
    - Agent process
    - HTTP_PROXY=http://host.docker.internal:8080
    - HTTPS_PROXY=http://host.docker.internal:8080
    - mitmproxy CA cert injected into container trust store

Traffic flow:
  Agent -> host.docker.internal:8080 -> mitmproxy (macOS) -> internet
                                              |
                                       Whitelist check
                                              |
                              Allowed: forward transparently
                              Not listed: block + show CLI prompt
```

**GOTCHA for gVisor + explicit proxy:** When using explicit HTTP proxy mode (not transparent), you do not need iptables inside the container. This avoids the entire `--net-raw` / netstack compatibility question. The agent must honor `HTTP_PROXY` / `HTTPS_PROXY` environment variables — confirm this for whichever agent (Claude Code, etc.) is being sandboxed.

**GOTCHA for HTTPS:** mitmproxy needs its CA certificate trusted inside the gVisor container. Inject it at container startup:

```dockerfile
COPY mitmproxy-ca-cert.pem /usr/local/share/ca-certificates/mitmproxy.crt
RUN update-ca-certificates
```

---

## Performance Implications

### Overhead Stack on macOS

Running an agent container on macOS involves multiple layers, each adding overhead:

```
Agent workload
  -> gVisor (systrap) overhead  ~5-20% CPU for syscall-heavy work
  -> Linux VM overhead          ~3-8% compared to native Linux
  -> Apple Hypervisor.framework ~2-5% vs bare metal
```

For agent workloads (which are typically I/O and network bound, not syscall-heavy), the combined overhead should be acceptable. gVisor's own production data shows 70% of workloads have less than 1% overhead and 95% have less than 3% overhead — but this applies to production application workloads, not necessarily agent workloads with frequent file system and process management syscalls (npm install, git, etc.).

### gVisor Performance by Workload Type

| Workload | Overhead | Notes |
|----------|----------|-------|
| CPU-bound (compilation, math) | Minimal (<5%) | gVisor doesn't intercept non-syscall instructions |
| Network throughput | Moderate (10-20%) | gVisor has its own TCP stack (netstack) |
| File system intensive (npm install, pip install) | High (20-50%) | VFS path is slower; rootfs overlay helps |
| Process spawn heavy (shell scripts, build systems) | High | Each `fork`/`exec` goes through gVisor Sentry |
| Small HTTP requests (agent API calls) | Low-Moderate | Overhead per-connection, amortized over data volume |

**Mitigation for file system overhead:** Enable gVisor's rootfs overlay in runsc config:

```json
{
  "runtimes": {
    "runsc": {
      "path": "/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc",
      "runtimeArgs": [
        "--platform=systrap",
        "--overlay2=all:self"
      ]
    }
  }
}
```

The rootfs overlay (added 2023) stores a writable overlay in memory, significantly reducing gofer round-trips for write-heavy filesystem operations.

### OrbStack vs Lima Performance

OrbStack is generally faster than Lima for macOS developer use:
- OrbStack's VM startup: ~1-2 seconds
- Lima VZ startup: ~15-30 seconds
- Bind mount performance: OrbStack uses an optimized virtiofs; Lima VZ also supports virtiofs but with slightly higher overhead
- OrbStack is specifically tuned for macOS developer DX; Lima is more general-purpose

---

## Known Incompatibilities and Gotchas

### Critical Issues

**1. gVisor KVM platform cannot be used on macOS**

Neither OrbStack, Lima (QEMU or VZ), nor Docker Desktop supports nested KVM on Apple Silicon as of early 2026. The gVisor KVM platform will fail with an error like:

```
FATAL Aborting: error creating container: cannot create sandbox: cannot run sandbox: error starting sandbox: error reading sandbox header from sandbox process: EOF
```

Always configure `--platform=systrap` explicitly. Do not rely on the default being systrap if there is any ambiguity.

**2. OrbStack config reset**

OrbStack's Docker configuration at `~/.orbstack/config/docker.json` can be overwritten by the OrbStack app under certain conditions (e.g., changing memory/CPU settings in the GUI). After any OrbStack settings change, verify the runtime config is still present:

```bash
cat ~/.orbstack/config/docker.json | python3 -m json.tool | grep -A5 runtimes
```

**3. runsc binary path inside volume**

The `runsc install` command writes the binary path into daemon.json. When installing via a Docker volume (the recommended approach for OrbStack and Docker Desktop), the binary is inside a Docker volume at a path like:

```
/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc
```

This path is inside the Linux VM. The Docker daemon can access it because the daemon runs inside the VM too. Do not use a bind mount path visible on the macOS side — Docker daemon cannot access macOS filesystem paths for binary execution.

**4. gVisor ARM64 binaries inside x86-emulated containers**

If you run an x86 container image on Apple Silicon (via Rosetta or QEMU emulation), the gVisor Sentry itself still runs as ARM64 (it's part of the host runtime), but the sandboxed userspace runs as x86. This should work, but is an additional emulation layer. Run ARM64 container images when possible.

**5. Seccomp in OrbStack for x86 emulated VMs**

If creating an x86 Linux VM in OrbStack (for running Intel binaries), seccomp may not be supported due to Rosetta emulation limitations. This does NOT affect gVisor running in the main Docker Engine VM (which is ARM64 on Apple Silicon). Only create x86 OrbStack machines if strictly needed for non-Docker purposes.

### Moderate Issues

**6. mitmproxy transparent mode requires iptables / netfilter**

Inside a gVisor container, `iptables` may not work without `--net-raw` and potentially `--allow-packet-socket-write` (Docker 28+). Use explicit proxy mode instead of transparent mode to avoid this entirely.

**7. gVisor gofer process and file system mounts**

gVisor uses a gofer process to mediate file system access between the sandbox and the host. Bind mounts are slower than in standard containers. For the agent sandbox use case (mounting a codebase into the container), performance on large repos can be noticeably slower. Mitigation: use Docker volumes instead of bind mounts where possible, and enable rootfs overlay.

**8. Lima DOCKER_HOST not set automatically**

After Lima VM restart, `DOCKER_HOST` must be set before any Docker commands work. Automate this in shell startup:

```bash
# In ~/.zshrc:
export DOCKER_HOST="unix://${HOME}/.lima/docker/sock/docker.sock"
```

Or use Docker contexts:

```bash
docker context create lima-docker \
  --docker "host=unix://${HOME}/.lima/docker/sock/docker.sock"
docker context use lima-docker
```

### Minor Issues

**9. Container startup time**

gVisor container startup is slightly slower than runc (~0.5-1 second additional) due to Sentry initialization. For interactive agent sessions this is imperceptible; for batch jobs starting many containers it accumulates.

**10. dmesg output**

Inside a gVisor container, `dmesg` shows gVisor's internal log, not the host kernel log. This is expected and can be used to confirm gVisor is active:

```bash
docker run --rm --runtime=runsc ubuntu dmesg | grep -i gvisor
```

---

## Step-by-Step: macOS to Working gVisor Container

### Fastest Path (OrbStack)

```bash
# 1. Install OrbStack
brew install --cask orbstack
# Or download from orbstack.dev

# 2. Open OrbStack — it installs the Docker CLI wrappers automatically
# Verify:
docker info | grep -i runtime

# 3. Create installer directory
mkdir -p ~/runsc-install && cd ~/runsc-install

# 4. Create compose.yml for runsc installer
cat > compose.yml << 'YAML'
services:
  runsc-installer:
    image: alpine:3.20
    volumes:
      - runsc-runtime-binaries:/install/
      - type: bind
        source: ${HOME}/.orbstack/config
        target: /dockerconfig
    command:
      - sh
      - -c
      - |
        set -e
        ARCH=$(uname -m)
        URL=https://storage.googleapis.com/gvisor/releases/release/latest/$${ARCH}
        echo "Arch: $${ARCH}"
        wget -q $${URL}/runsc $${URL}/runsc.sha512
        sha512sum -c runsc.sha512
        rm runsc.sha512
        chmod a+rx runsc
        mv runsc /install/
        # Write daemon config manually (runsc install may not find OrbStack's path)
        DAEMON_JSON=/dockerconfig/docker.json
        if [ ! -f $${DAEMON_JSON} ]; then echo '{}' > $${DAEMON_JSON}; fi
        # Use python to merge JSON safely
        python3 -c "
import json, sys
with open('$${DAEMON_JSON}') as f:
    cfg = json.load(f)
cfg.setdefault('runtimes', {})['runsc'] = {
    'path': '/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc',
    'runtimeArgs': ['--platform=systrap']
}
with open('$${DAEMON_JSON}', 'w') as f:
    json.dump(cfg, f, indent=2)
print('Runtime registered.')
"
volumes:
  runsc-runtime-binaries:
    name: runsc-runtime-binaries
YAML

# 5. Run the installer
docker compose run --rm runsc-installer

# 6. Verify the config
echo "daemon.json contents:"
cat ~/.orbstack/config/docker.json

# 7. Restart Docker Engine (NOT the full OrbStack app)
orb restart docker
# Wait ~5 seconds for the engine to come back up

# 8. Verify runtime is registered
docker info | grep -A5 Runtimes

# 9. Test gVisor
docker run --rm --runtime=runsc ubuntu dmesg | head -3
# Expected: "Starting gVisor..."

# 10. Test that it's actually isolated
docker run --rm --runtime=runsc ubuntu cat /proc/version
# Expected: output contains "gVisor"
```

### Full Path with mitmproxy (OrbStack)

```bash
# After completing the steps above, on the macOS host:

# Install mitmproxy
brew install mitmproxy

# Start mitmproxy in explicit proxy mode on port 8080
# (The Python addon for interactive prompts will go here)
mitmproxy --listen-port 8080 --listen-host 0.0.0.0

# In a separate terminal, run the agent container:
docker run --rm -it \
  --runtime=runsc \
  --net bridge \
  -e HTTP_PROXY=http://host.docker.internal:8080 \
  -e HTTPS_PROXY=http://host.docker.internal:8080 \
  -e NODE_EXTRA_CA_CERTS=/usr/local/share/ca-certificates/mitmproxy.crt \
  -v ~/.mitmproxy/mitmproxy-ca-cert.pem:/usr/local/share/ca-certificates/mitmproxy.crt:ro \
  ubuntu bash

# Inside the container, test proxy interception:
curl https://example.com
# mitmproxy terminal on macOS should show the request
```

---

## Confidence Assessment

| Area | Confidence | Basis |
|------|------------|-------|
| gVisor systrap platform for VMs | HIGH | Official gVisor docs, multiple sources |
| KVM not available in any macOS VM | HIGH | OrbStack GitHub issue confirmed, Apple Silicon limitation |
| OrbStack Docker socket forwarding | HIGH | Official OrbStack docs |
| OrbStack daemon.json path | MEDIUM | Documented in community; official docs confirm `~/.orbstack/config/docker.json` |
| Volume-based runsc install working | MEDIUM | Verified approach for Docker Desktop; OrbStack-specific not officially documented |
| Lima gVisor setup | MEDIUM | General Lima + Docker + gVisor principles confirmed separately; combined setup from docs/examples |
| mitmproxy + gVisor explicit proxy | MEDIUM | mitmproxy docs confirm explicit proxy approach; gVisor networking compatibility inferred |
| iptables inside gVisor | LOW | Docs say `--net-raw` needed; full iptables support not confirmed; use explicit proxy instead |
| Performance numbers | MEDIUM | Official gVisor benchmarks; macOS VM overhead is estimated |

---

## Sources

- [gVisor Platform Guide](https://gvisor.dev/docs/architecture_guide/platforms/) — systrap, KVM, ptrace comparison
- [gVisor Docker Quick Start](https://gvisor.dev/docs/user_guide/quick_start/docker/) — installation and daemon.json
- [gVisor Performance Guide](https://gvisor.dev/docs/architecture_guide/performance/) — overhead benchmarks by workload
- [Systrap Release Blog](https://gvisor.dev/blog/2023/04/28/systrap-release/) — why systrap replaced ptrace
- [Using gVisor in Docker Desktop (dev.to)](https://dev.to/rimelek/using-gvisors-container-runtime-in-docker-desktop-374m) — volume-based install approach
- [OrbStack Docker Docs](https://docs.orbstack.dev/docker/) — daemon config path, socket forwarding
- [OrbStack Docker Networking](https://docs.orbstack.dev/docker/network) — host.docker.internal, proxy inheritance
- [OrbStack Host Networking](https://docs.orbstack.dev/docker/host-networking) — --net host behavior
- [OrbStack Nested Virtualization Issue #1504](https://github.com/orbstack/orbstack/issues/1504) — KVM not supported, planned
- [OrbStack Seccomp Fix Issue #958](https://github.com/orbstack/orbstack/issues/958) — fixed in v1.5.0 (March 2024)
- [OrbStack daemon.json Issue #51](https://github.com/orbstack/orbstack/issues/51) — config modification support
- [Lima VM Types](https://lima-vm.io/docs/config/vmtype/) — QEMU vs VZ on macOS
- [mitmproxy Proxy Modes](https://docs.mitmproxy.org/stable/concepts/modes/) — explicit proxy vs transparent
- [Docker Alternative Runtimes](https://docs.docker.com/engine/daemon/alternative-runtimes/) — daemon.json format for OCI runtimes
- [gVisor Networking Docs](https://gvisor.dev/docs/user_guide/networking/) — --net-raw requirement
