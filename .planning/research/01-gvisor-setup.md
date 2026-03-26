# gVisor (runsc) Docker Runtime: Research Findings

**Researched:** 2026-03-26
**Overall Confidence:** HIGH (primary sources: gvisor.dev official docs + verified via multiple sources)

---

## 1. What gVisor Is (and Why It Matters for LLM Agents)

gVisor is an **application kernel written in Go** that sits between a containerized workload and the host Linux kernel. It is not a VM hypervisor and not just a seccomp filter — it reimplements approximately 274 of 350 Linux syscalls entirely in user space. The sandboxed process never directly invokes the host kernel; instead, the gVisor Sentry intercepts every syscall and either handles it internally or translates it into a minimal, highly-restricted set of ~70 host calls.

For LLM agent workloads executing untrusted code, this matters because a kernel escape from inside a gVisor container requires the attacker to (1) find a bug in gVisor's Go implementation and then (2) escape from the Sentry using only those 70 restricted host calls. This is substantially harder than escaping standard runc containers, which rely entirely on Linux namespaces and cgroups with no syscall reimplementation.

Google uses gVisor in production for Cloud Run, GKE Sandbox, and their Agent Sandbox product specifically for LLM code execution.

---

## 2. System Requirements

### Minimum Kernel Version
- **Linux 4.14.77+** required (for GSO/Generic Segmentation Offload support)
- Older kernels need `--gso=false`, which severely degrades network throughput
- Linux 5.1–5.3.15, 5.4.2, and 5.5 have a specific bug: add `LimitMEMLOCK=infinity` to the Docker systemd unit as a workaround, or upgrade

### Architecture
- **x86_64 (AMD64)** — fully supported
- **ARM64** — fully supported
- Other architectures: not supported

### Hardware
- **systrap platform** (default): no special hardware needed, works in VMs, works with nested virtualization
- **KVM platform**: requires hardware virtualization extensions (Intel VT-x / AMD-V) and `/dev/kvm` accessible; bare-metal only for good performance — nested KVM has poor performance and introduces security risks
- **ptrace platform**: deprecated, scheduled for removal, do not use

### Checking KVM availability
```bash
ls /dev/kvm       # must exist
kvm-ok            # from cpu-checker package
```

---

## 3. Installation on Ubuntu/Debian

### Method A: APT (Recommended)

```bash
# Install prerequisites
sudo apt-get update && sudo apt-get install -y \
    apt-transport-https \
    ca-certificates \
    curl \
    gnupg

# Add GPG key and repository
curl -fsSL https://gvisor.dev/archive.key | \
    sudo gpg --dearmor -o /usr/share/keyrings/gvisor-archive-keyring.gpg

echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/gvisor-archive-keyring.gpg] \
    https://storage.googleapis.com/gvisor/releases release main" | \
    sudo tee /etc/apt/sources.list.d/gvisor.list > /dev/null

# Install runsc
sudo apt-get update && sudo apt-get install -y runsc
```

APT installation **automatically configures Docker** if Docker is present. No manual `daemon.json` edits needed.

### Method B: Manual Binary Install

```bash
# Download latest release binaries + checksums
ARCH=$(uname -m)
URL=https://storage.googleapis.com/gvisor/releases/release/latest/${ARCH}

wget -O /tmp/runsc "${URL}/runsc"
wget -O /tmp/runsc.sha512 "${URL}/runsc.sha512"

# Verify integrity
sha512sum -c /tmp/runsc.sha512

# Install to system path (must be readable/executable by all users)
sudo mv /tmp/runsc /usr/local/bin/runsc
sudo chmod 555 /usr/local/bin/runsc

# Register with Docker and reload
sudo runsc install
sudo systemctl reload docker
```

### Verification

```bash
docker run --rm --runtime=runsc hello-world

# Confirm it's running in gVisor (will show a different kernel string)
docker run --rm --runtime=runsc ubuntu uname -r
# Output looks like: 4.4.0 (gVisor fake kernel version, not host kernel)
```

---

## 4. Docker Daemon Configuration

The `runsc install` command writes to `/etc/docker/daemon.json` automatically. The resulting config looks like this:

```json
{
    "runtimes": {
        "runsc": {
            "path": "/usr/local/bin/runsc"
        }
    }
}
```

### Explicitly Specifying Platform (systrap vs KVM)

For a VM host (most common), systrap is correct:

```json
{
    "runtimes": {
        "runsc": {
            "path": "/usr/local/bin/runsc",
            "runtimeArgs": [
                "--platform=systrap"
            ]
        }
    }
}
```

For bare-metal with KVM:

```json
{
    "runtimes": {
        "runsc-kvm": {
            "path": "/usr/local/bin/runsc",
            "runtimeArgs": [
                "--platform=kvm"
            ]
        }
    }
}
```

### Setting as Default Runtime

To make every `docker run` use gVisor by default (no `--runtime` flag required):

```json
{
    "default-runtime": "runsc",
    "runtimes": {
        "runsc": {
            "path": "/usr/local/bin/runsc",
            "runtimeArgs": [
                "--platform=systrap"
            ]
        }
    }
}
```

After any edit: `sudo systemctl restart docker`

---

## 5. Running Containers with --runtime=runsc

```bash
# Basic usage
docker run --runtime=runsc --rm ubuntu uname -r

# Interactive shell
docker run --runtime=runsc --rm -it ubuntu /bin/bash

# Port mapping, volume mounts, resource limits all work normally
docker run --runtime=runsc \
    --rm \
    -p 8080:8080 \
    -v /host/path:/container/path:ro \
    --cpus=1 \
    --memory=512m \
    my-agent-image

# Compose: add runtime field per service
# docker-compose.yml
# services:
#   agent:
#     image: my-agent
#     runtime: runsc
```

---

## 6. Security Isolation: What gVisor Provides

### The Sentry (Application Kernel)

The Sentry is a user-space process that intercepts all syscalls from the sandboxed container. It:

- Reimplements ~274 Linux syscalls in Go
- Has its own process scheduler, virtual filesystem, network stack, and memory management
- Makes only ~70 restricted host syscalls (file descriptors, synchronization, timers, signals)
- Cannot open new files, create host sockets, or perform unrestricted host operations

### Defense-in-Depth Layer

Standard runc isolation: Linux namespaces + cgroups + seccomp filter
gVisor isolation: Linux namespaces + cgroups + seccomp filter + **full syscall reimplementation**

To escape a gVisor container, an attacker must chain two exploits:
1. A bug in gVisor's Go syscall implementation to compromise the Sentry
2. A second exploit using only the ~70 allowed host syscalls to break out of the Sentry

### Kernel Escape Vectors Blocked

| Attack Class | Standard Docker | gVisor |
|---|---|---|
| Kernel CVEs via arbitrary syscalls | Partial (seccomp filter) | Blocked (no direct kernel access) |
| CVE-2020-14386 (AF_PACKET privilege escalation) | Vulnerable | Blocked (own network stack) |
| Dirty COW and similar kernel memory bugs | Potentially vulnerable | Blocked (no direct kernel memory) |
| io_uring-based kernel escapes | Risky | Blocked by default (io_uring disabled) |
| Container breakout via /proc | Partial | Strongly mitigated (isolated /proc) |
| Raw socket crafting attacks | Partial | Blocked (no raw sockets by default) |

### What gVisor Does NOT Protect Against

**IMPORTANT — these are real gaps:**

- **Hardware side-channel attacks** (Spectre, Meltdown, Rowhammer) — gVisor explicitly does not protect against these
- **System ABI exploits** — vulnerabilities in hardware-level implicit actions
- **Network-level attacks** from the sandboxed workload toward other services (the workload can still make normal TCP/UDP connections unless blocked externally)
- **Resource exhaustion** (DoS) — CPU/memory limits still rely on cgroups, not gVisor
- **GPU side channels** — GPU passthrough (when enabled) reduces isolation

---

## 7. Known Limitations and Incompatibilities

### Filesystem

- **Block device filesystems not supported inside the sandbox**: fat32, ext3, ext4 cannot be mounted from within a running container. Mount on the host first, then bind-mount into the container.
- **`docker cp` cache bug**: gVisor caches directory contents. Files added via `docker cp` may not appear until a file in the same directory is created (forces cache invalidation). Workaround: `docker exec <container> touch /path/somefile` after the copy.
- **io_uring disabled by default**: Some high-performance I/O applications rely on io_uring. It can be enabled but with limited support. Most language runtimes fall back to epoll/select automatically.
- **`copy_file_range` syscall**: Not implemented (returns ENOSYS). Applications must fall back to read+write.
- **`vmsplice` syscall**: Not implemented.
- **`preadv2`/`pwritev2` RWF flags**: Not supported.

### Networking (Critical for This Project)

- **iptables: only partially supported** inside the sandbox — "the general goal is to support what is necessary to run Docker-in-gVisor, not necessarily further." nftables has the same limitation.
- **User-defined Docker bridge DNS fails** with default netstack: the gVisor network namespace cannot reach the Docker DNS server at 127.0.0.11. Workaround: use `--network=host` inside the sandbox or configure explicit DNS via `--dns` Docker flag.
- **Raw sockets disabled by default**: `--net-raw` flag to runsc is required to enable `AF_PACKET` / raw socket usage inside the container.
- **No KVM from inside the sandbox**: Cannot run nested KVM workloads inside a gVisor container.

### Process / IPC

- **`clone()` limitations**: CLONE_PIDFD, CLONE_NEWCGROUP, CLONE_PARENT, CLONE_NEWTIME, CLONE_CLEAR_SIGHAND, CLONE_SYSVSEM not supported
- **`unshare()` limitations**: Time and cgroup namespaces not supported
- **`sched_setattr`/`sched_getattr`**: Not implemented (gVisor has no external scheduler interface)
- **`perf_event_open`**: Not implemented — profiling tools like `perf` won't work
- **`getrusage`**: Partial — missing `ru_maxrss`, `ru_minflt`, `ru_majflt`, and block I/O fields
- **`setrlimit`**: Not all rlimits are enforced
- **Resource limits between processes in the same sandbox**: Cannot be enforced (no per-process rlimit isolation within a single gVisor sandbox)
- **IPC message queues** (`msgget`, `msgsnd`, `msgrcv`): Not implemented

### SELinux

- gVisor cannot set SELinux labels on containers
- Workaround: `docker run --security-opt label=disable --runtime=runsc ...`
- On SELinux-enforcing systems, running gVisor inside a container requires the outer container to use `container_engine_t` label, not the default `container_t`

### Custom Devices

- Custom hardware device files: not supported
- Exception: NVIDIA GPUs and TPU devices have dedicated support

---

## 8. Performance Overhead

### CPU

**No overhead for CPU-bound code.** Code executes natively — gVisor only intercepts at syscall boundaries.

### Syscall Latency

- Native Linux syscall: ~70ns
- gVisor systrap syscall: ~800ns (approximately 11x overhead)
- This matters most for syscall-heavy workloads (file I/O, network I/O)
- CPU-bound compute (LLM inference math, data processing): essentially zero overhead

### I/O and Filesystem

File I/O is the most impacted characteristic:
- With **Directfs** (default since 2023): significant improvement; stat(2) is >2x faster than older gofer-based approach
- With **rootfs overlay** (default since 2023): halved overhead for build-heavy workloads
- Real-world: 70% of applications show <1% overhead; 25% show <3% overhead
- I/O-heavy workloads (databases, static file serving) can show larger overhead

### Network

Networking is the second most impacted characteristic:
- gVisor's netstack adds overhead vs native Linux networking
- `--network=host` bypasses netstack entirely for maximum performance (but reduces isolation)
- For typical agent HTTP/HTTPS traffic: measurable but acceptable overhead
- For high-throughput scenarios: consider `--network=host`

### Memory

- Fixed overhead for the Sentry process (~some tens of MB)
- Per-container overhead scales with OS resource usage (file handles, sockets)

---

## 9. Networking Deep Dive: mitmproxy Interception

This section addresses the specific concern about routing all container traffic through an external mitmproxy for inspection.

### How gVisor Handles Network Traffic

gVisor implements its own userspace TCP/IP stack (netstack). The Sentry:
1. Manages all TCP connection state, packet assembly, and control messages internally
2. Receives a single `AF_PACKET` socket from the host at startup
3. Ingresses and egresses all non-loopback traffic through that one socket

The traffic **does traverse the host network namespace** before/after the AF_PACKET socket. This means **host-level iptables rules CAN intercept and redirect gVisor container traffic** — this has been confirmed by production deployments that use host iptables for egress throttling of gVisor containers.

### Recommended Architecture for mitmproxy

**Option A: iptables REDIRECT on the host (Recommended)**

Traffic flow: `container -> gVisor netstack -> AF_PACKET socket -> host veth/bridge -> iptables REDIRECT rule -> mitmproxy`

Host iptables rules intercept traffic from the Docker bridge network before it leaves the host. This works with gVisor because gVisor's traffic still passes through standard Docker bridge/veth infrastructure.

```bash
# On the host, intercept all traffic from the gVisor container's subnet
# Redirect HTTP/HTTPS to mitmproxy
iptables -t nat -A PREROUTING -s 172.17.0.0/16 \
    -p tcp --dport 80 -j REDIRECT --to-port 8080
iptables -t nat -A PREROUTING -s 172.17.0.0/16 \
    -p tcp --dport 443 -j REDIRECT --to-port 8080
```

**Option B: Sidecar/network namespace proxy**

Route the gVisor container through a proxy container using Docker's `network_mode: "service:proxy"`. The proxy container handles all iptables rules. The agent container gets the proxy's network namespace (like the Sandcat/WireGuard approach). This avoids touching gVisor's netstack for interception.

**Option C: --network=host on the gVisor container**

Use `--network=host` so gVisor uses the host's Linux network stack instead of netstack. Then run mitmproxy on the host and use iptables REDIRECT. This trades some network isolation for performance and maximum iptables compatibility.

**GOTCHA: iptables inside the gVisor container is unreliable.** Do not try to run mitmproxy inside the gVisor sandbox and use in-container iptables for REDIRECT/TPROXY — partial iptables support means this will likely fail silently or partially. Proxy interception should happen at the host or sidecar level, not inside the sandbox.

**GOTCHA: DNS with default netstack.** If using the default gVisor netstack and Docker bridge networking, DNS resolution to names like `database` (user-defined Docker networks) may fail. Use `--dns` flag to specify an explicit DNS server, or use `--network=host`, or use container IPs directly.

### mitmproxy Certificate Injection

For HTTPS interception, the mitmproxy CA certificate must be trusted inside the container. Add it to the container image:

```dockerfile
COPY mitmproxy-ca.crt /usr/local/share/ca-certificates/mitmproxy.crt
RUN update-ca-certificates
```

Or bind-mount at runtime:
```bash
docker run --runtime=runsc \
    -v /path/to/mitmproxy-ca.crt:/usr/local/share/ca-certificates/mitmproxy.crt \
    my-agent-image
```

---

## 10. Configuration Reference: Full daemon.json Example

Production-ready configuration for a VM host (no KVM) running agent workloads:

```json
{
    "runtimes": {
        "runsc": {
            "path": "/usr/local/bin/runsc",
            "runtimeArgs": [
                "--platform=systrap",
                "--network=sandbox"
            ]
        },
        "runsc-host-net": {
            "path": "/usr/local/bin/runsc",
            "runtimeArgs": [
                "--platform=systrap",
                "--network=host"
            ]
        },
        "runsc-debug": {
            "path": "/usr/local/bin/runsc",
            "runtimeArgs": [
                "--platform=systrap",
                "--debug",
                "--debug-log=/tmp/runsc-debug.log",
                "--strace",
                "--log-packets"
            ]
        }
    }
}
```

Key `runtimeArgs` flags:

| Flag | Default | Effect |
|---|---|---|
| `--platform=systrap` | systrap | Use systrap platform (best for VMs) |
| `--platform=kvm` | — | Use KVM platform (bare-metal only) |
| `--network=sandbox` | sandbox | Use gVisor netstack (isolated, default) |
| `--network=host` | — | Use host Linux network stack (more perf, less isolation) |
| `--network=none` | — | No network (loopback only) |
| `--net-raw` | false | Allow AF_PACKET/raw sockets inside container |
| `--overlay2=all:memory` | — | Overlay all mounts with in-memory tmpfs |
| `--file-access-mounts=exclusive` | shared | Aggressive caching for bind mounts |
| `--directfs` | true | Direct filesystem access (faster, default) |
| `--debug-log=/tmp/runsc.log` | — | Enable debug logging |
| `--strace` | false | Log all intercepted syscalls |
| `--log-packets` | false | Log all network packets |

---

## 11. Debugging Failing Containers

When a workload runs under runc but fails under runsc:

```bash
# Run with full syscall tracing
docker run --runtime=runsc-debug --rm my-failing-image

# Check logs
tail -f /tmp/runsc-debug.log

# Look for "Unsupported syscall" messages — these are the blockers
grep -i "unsupported\|unimplemented\|ENOSYS" /tmp/runsc-debug.log
```

Common failure patterns:
- `Unsupported syscall: io_uring_setup` — enable io_uring or ensure app falls back
- `Unsupported syscall: sched_setattr` — typically safe to ignore (app uses fallback)
- Network failures — check DNS config and iptables partial support

---

## 12. Known Issues Summary (GOTCHA List)

**GOTCHA 1 — iptables inside the container is unreliable.**
Do not rely on in-container iptables/nftables for transparent proxy REDIRECT or TPROXY. Only partial iptables support exists. Traffic interception must happen at the host level or via sidecar network namespace.

**GOTCHA 2 — Docker bridge DNS fails with netstack.**
User-defined Docker networks use 127.0.0.11 as DNS. gVisor's isolated network namespace cannot reach this. Always pass `--dns <host-ip>` when using user-defined Docker networks with runsc, or test with `--network=host`.

**GOTCHA 3 — `docker cp` may not be seen by running container.**
Files copied in via `docker cp` are not visible until the directory cache is invalidated. Touch any file in the same directory after copying.

**GOTCHA 4 — SELinux requires `label=disable`.**
On SELinux-enforcing systems: `docker run --security-opt label=disable --runtime=runsc ...`

**GOTCHA 5 — KVM + nested virtualization = bad.**
If your host is itself a VM (common in cloud deployments), use `--platform=systrap`, not `--platform=kvm`. Nested KVM performs poorly and has security tradeoffs.

**GOTCHA 6 — io_uring disabled by default.**
Some modern Linux tools and runtimes prefer io_uring. They must fall back gracefully or io_uring must be explicitly enabled with reduced isolation guarantees.

**GOTCHA 7 — Kernel version 5.1–5.5 bug.**
If host kernel is in this range, add to `/etc/systemd/system/docker.service.d/override.conf`:
```ini
[Service]
LimitMEMLOCK=infinity
```

**GOTCHA 8 — No `perf`, `strace`, or `/proc/<pid>/maps` inside container.**
Performance profiling tools that rely on `perf_event_open` or detailed procfs access will not work. Use gVisor's built-in `--strace` flag from outside.

**GOTCHA 9 — `copy_file_range` returns ENOSYS.**
This syscall is unimplemented. Rust's `std::fs::copy` uses it on Linux. Some Rust binaries may fail unless they handle ENOSYS fallback.

**GOTCHA 10 — Resource limits between processes within the same sandbox cannot be enforced.**
You cannot isolate one process from another within the same gVisor sandbox using rlimits. Use separate containers (separate sandboxes) for process-level isolation.

---

## 13. Sources

- [gVisor Installation Guide](https://gvisor.dev/docs/user_guide/install/) — HIGH confidence
- [gVisor Docker Quick Start](https://gvisor.dev/docs/user_guide/quick_start/docker/) — HIGH confidence
- [gVisor FAQ](https://gvisor.dev/docs/user_guide/faq/) — HIGH confidence
- [gVisor Security Model](https://gvisor.dev/docs/architecture_guide/security/) — HIGH confidence
- [gVisor Platform Guide](https://gvisor.dev/docs/architecture_guide/platforms/) — HIGH confidence
- [gVisor Networking](https://gvisor.dev/docs/user_guide/networking/) — HIGH confidence
- [gVisor Networking Architecture](https://gvisor.dev/docs/architecture_guide/networking/) — HIGH confidence
- [gVisor Compatibility (Linux/amd64)](https://gvisor.dev/docs/user_guide/compatibility/linux/amd64/) — HIGH confidence
- [gVisor Compatibility Overview](https://gvisor.dev/docs/user_guide/compatibility/) — HIGH confidence
- [gVisor Filesystem Guide](https://gvisor.dev/docs/user_guide/filesystem/) — HIGH confidence
- [gVisor Production Guide](https://gvisor.dev/docs/user_guide/production/) — HIGH confidence
- [gVisor Changing Platforms](https://gvisor.dev/docs/user_guide/platforms/) — HIGH confidence
- [Systrap Release Blog](https://gvisor.dev/blog/2023/04/28/systrap-release/) — HIGH confidence
- [rootfs Overlay Blog](https://opensource.googleblog.com/2023/04/gvisor-improves-performance-with-root-filesystem-overlay.html) — HIGH confidence
- [gVisor Networking Security Blog](https://gvisor.dev/blog/2020/04/02/gvisor-networking-security/) — HIGH confidence
- [gVisor + Dangerzone Blog](https://gvisor.dev/blog/2024/09/23/safe-ride-into-the-dangerzone/) — HIGH confidence
- [GKE Agent Sandbox Docs](https://docs.cloud.google.com/kubernetes-engine/docs/how-to/agent-sandbox) — HIGH confidence
- [Sandcat (WireGuard+mitmproxy reference)](https://github.com/VirtusLab/sandcat) — MEDIUM confidence (third-party project)
- [Code Sandboxes for LLMs](https://amirmalik.net/2025/03/07/code-sandboxes-for-llm-ai-agents) — MEDIUM confidence (community)
