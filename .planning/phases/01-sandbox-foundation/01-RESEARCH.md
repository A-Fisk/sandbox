# Phase 1: Sandbox Foundation - Research

**Researched:** 2026-03-26
**Domain:** gVisor (runsc) runtime installation, Docker daemon configuration, OrbStack integration, container hardening
**Confidence:** HIGH (primary sources: gvisor.dev official docs, OrbStack docs, Docker docs, verified against running OrbStack environment)

---

<phase_requirements>
## Phase Requirements

| ID | Description | Research Support |
|----|-------------|------------------|
| SAND-01 | Docker container runs with gVisor (`--runtime=runsc`) using the systrap platform | Systrap platform config, daemon.json format, runtimeArgs |
| SAND-02 | gVisor installation is scripted and repeatable on Ubuntu/Debian (Linux) | APT install method, idempotency patterns, runsc install command |
| SAND-03 | gVisor installation works on macOS via OrbStack (runsc bootstrapped via Docker volume) | Volume bootstrap Compose pattern, OrbStack daemon.json path confirmed |
| SAND-04 | Container runs as a non-root user inside the sandbox | useradd/USER instruction pattern, numeric UID best practices |
| SAND-05 | DNS resolves correctly inside the gVisor container (explicit `--dns` flag, not Docker's 127.0.0.11 resolver) | --dns flag behavior, 127.0.0.11 bypass via explicit resolver |

</phase_requirements>

---

## Summary

Phase 1 installs the gVisor runtime on two platforms (Linux/Ubuntu-Debian and macOS/OrbStack) and validates it with a base container image. All prior research is confirmed and no blockers exist.

On **Linux**, the APT installation method is authoritative. The `runsc` APT package automatically configures Docker if Docker is already installed (calls `runsc install` as a post-install hook). For idempotent scripting, `dpkg-query -W -f='${Status}'` is the canonical pre-check. The `daemon.json` merge problem is handled cleanly with a Python one-liner (or jq); `systemctl reload docker` applies daemon.json changes without stopping running containers — `systemctl restart docker` is needed only for major runtime changes and will terminate containers.

On **macOS/OrbStack**, the confirmed path is: an Alpine-based Docker Compose service downloads the `runsc` binary into a named volume, then uses Python to JSON-merge the OrbStack daemon config at `~/.orbstack/config/docker.json`. The `orb restart docker` command (not the GUI restart) is the correct way to apply config changes. The OrbStack config directory and `docker.json` file are confirmed present on this machine (`~/.orbstack/config/docker.json` exists, currently `{}`). gVisor **must** use `--platform=systrap` — KVM is unavailable in all macOS VM environments including OrbStack (confirmed by OrbStack GitHub issue #1504). OrbStack's `docker.json` can be overwritten by the GUI settings panel; the `make verify-runtime` target must detect this and re-apply.

The **base sandbox Dockerfile** needs: non-root user (numeric UID 10000 per Docker best practice), explicit `--dns` flag (bypass gVisor's inability to reach Docker's `127.0.0.11` DNS server), and a smoke-test script that checks for the gVisor kernel string in `/proc/version` or `dmesg`.

**Primary recommendation:** Use APT for Linux (idempotent by default, auto-configures Docker). Use Alpine volume bootstrap + Python JSON merge for OrbStack. Use UID 10000 for the non-root user. Pass `--dns 1.1.1.1` in the Makefile `run` target and bake it into the Dockerfile's `CMD`/`ENTRYPOINT` documentation. For `make verify-runtime`, use `docker info --format '{{json .Runtimes}}'` piped through `grep runsc` with a clear human-readable error on failure.

---

## Standard Stack

### Core

| Library / Tool | Version | Purpose | Why Standard |
|----------------|---------|---------|--------------|
| `runsc` (gVisor APT package) | Latest from gvisor.dev/releases | gVisor container runtime for Linux | Official APT distribution from Google; auto-configures Docker daemon |
| Alpine Linux | 3.20 | Download container for OrbStack volume bootstrap | Minimal size, `wget` and `sha512sum` available, ARM64 + x86_64 supported |
| Python 3 (stdlib) | Any 3.x (Alpine ships 3.12+) | JSON merge for daemon.json inside the Alpine installer | No external deps; Alpine ships python3 |
| `orb` CLI | Ships with OrbStack >= 1.5.0 | Restart Docker engine cleanly | Official OrbStack CLI; `orb restart docker` is the correct reload mechanism |

### Supporting

| Tool | Version | Purpose | When to Use |
|------|---------|---------|-------------|
| `dpkg-query` | Debian stdlib | Idempotency check in Linux install script | Before every apt-get install step |
| `jq` | 1.6+ | Alternative to Python for JSON merge in installer | When jq is available; Python preferred as fallback since it is always present in Alpine |
| `sha512sum` | GNU coreutils | Verify runsc binary integrity before installing | Always in the OrbStack volume bootstrap |
| GNU Make | 3.81+ (system) | `verify-runtime`, `smoke-test` targets | Phase 1 delivery format |

### Alternatives Considered

| Instead of | Could Use | Tradeoff |
|------------|-----------|----------|
| APT (Linux) | Manual binary download | APT handles upgrades; manual binary requires pinning. APT is strictly better for scripted installs. |
| Python JSON merge (OrbStack) | `jq` | `jq` is cleaner but not in all Alpine base images; Python is always present. |
| `orb restart docker` | `orb restart` (full OrbStack restart) | Full restart is slower and may reset other OrbStack state; `orb restart docker` targets only the Docker engine. |
| Numeric UID 10000 | Named user like `sandbox` | Numeric UID ensures consistent identity across distros; named user is fine but UID must also be set explicitly. |

**Installation (Linux):**
```bash
# gVisor APT install — this is what the script does
curl -fsSL https://gvisor.dev/archive.key | sudo gpg --dearmor -o /usr/share/keyrings/gvisor-archive-keyring.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/gvisor-archive-keyring.gpg] https://storage.googleapis.com/gvisor/releases release main" | sudo tee /etc/apt/sources.list.d/gvisor.list > /dev/null
sudo apt-get update && sudo apt-get install -y runsc
```

**Installation (macOS/OrbStack):**
```bash
docker compose -f scripts/install/orbstack-runsc.yml run --rm runsc-installer
orb restart docker
```

---

## Architecture Patterns

### Recommended Project Structure
```
scripts/
├── install/
│   ├── linux-gvisor-install.sh   # SAND-02: idempotent APT script
│   └── orbstack-runsc.yml        # SAND-03: Alpine volume bootstrap Compose file
├── smoke-test.sh                  # SAND-01: verifies runsc kernel string
Dockerfile                         # SAND-04: non-root user, base image
Makefile                           # verify-runtime, smoke-test, run targets
```

### Pattern 1: Idempotent APT Install Script

**What:** Each step checks before acting — GPG key presence, APT source presence, package installation — so re-running the script on an already-configured host is a no-op.

**When to use:** Linux install script (`linux-gvisor-install.sh`). Must be safe to run multiple times.

**Example:**
```bash
#!/usr/bin/env bash
set -euo pipefail

KEYRING=/usr/share/keyrings/gvisor-archive-keyring.gpg
SOURCES=/etc/apt/sources.list.d/gvisor.list

# Step 1: Prerequisites (apt-get install is idempotent by default)
apt-get install -y apt-transport-https ca-certificates curl gnupg

# Step 2: GPG key — only add if not present
if [ ! -f "$KEYRING" ]; then
    curl -fsSL https://gvisor.dev/archive.key | \
        gpg --dearmor -o "$KEYRING"
    echo "Added gVisor GPG key."
else
    echo "GPG key already present, skipping."
fi

# Step 3: APT source — only add if not present
if [ ! -f "$SOURCES" ]; then
    echo "deb [arch=$(dpkg --print-architecture) signed-by=${KEYRING}] \
        https://storage.googleapis.com/gvisor/releases release main" \
        | tee "$SOURCES" > /dev/null
    echo "Added gVisor APT source."
else
    echo "APT source already present, skipping."
fi

# Step 4: Install runsc — dpkg-query exit code 0 means installed
if dpkg-query -W -f='${Status}' runsc 2>/dev/null | grep -q "install ok installed"; then
    echo "runsc already installed: $(runsc --version)"
else
    apt-get update && apt-get install -y runsc
    echo "runsc installed: $(runsc --version)"
fi

# Step 5: Apply daemon.json — APT post-install hook calls 'runsc install'
# but we force systrap explicitly. Merge, do not overwrite.
DAEMON_JSON=/etc/docker/daemon.json
if [ ! -f "$DAEMON_JSON" ]; then echo '{}' > "$DAEMON_JSON"; fi

python3 -c "
import json
with open('$DAEMON_JSON') as f:
    cfg = json.load(f)
cfg.setdefault('runtimes', {})['runsc'] = {
    'path': '/usr/local/bin/runsc',
    'runtimeArgs': ['--platform=systrap']
}
with open('$DAEMON_JSON', 'w') as f:
    json.dump(cfg, f, indent=2)
print('daemon.json updated.')
"

# Step 6: Reload (not restart) Docker to pick up daemon.json — preserves running containers
systemctl reload docker
echo "Docker daemon reloaded."

# Step 7: Verify
if docker info --format '{{range \$k, \$v := .Runtimes}}{{println \$k}}{{end}}' | grep -q runsc; then
    echo "SUCCESS: runsc runtime registered."
else
    echo "ERROR: runsc not in docker info Runtimes. Check /var/log/docker.log"
    exit 1
fi
```

**Source:** gvisor.dev/docs/user_guide/install, dpkg-query documented in Debian Policy Manual

### Pattern 2: OrbStack Volume Bootstrap Compose

**What:** An Alpine container writes the `runsc` binary into a named Docker volume (accessible to the Docker daemon at a known path inside the OrbStack VM), then merges the runtime registration into `~/.orbstack/config/docker.json`.

**When to use:** macOS OrbStack bootstrap (`orbstack-runsc.yml`). The Docker daemon runs inside the OrbStack VM; files on macOS are not directly executable by the daemon. The volume path `/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc` is inside the VM and accessible to Docker daemon.

**Example:**
```yaml
# scripts/install/orbstack-runsc.yml
services:
  runsc-installer:
    image: alpine:3.20
    volumes:
      - type: volume
        source: runsc-runtime-binaries
        target: /install/
      - type: bind
        source: ${HOME}/.orbstack/config
        target: /dockerconfig
    command:
      - sh
      - -c
      - |
        set -e

        # Idempotency: skip download if binary already present and functional
        if [ -x /install/runsc ] && /install/runsc --version > /dev/null 2>&1; then
          echo "runsc already installed: $(/install/runsc --version)"
        else
          ARCH=$(uname -m)
          URL=https://storage.googleapis.com/gvisor/releases/release/latest/${ARCH}
          echo "Downloading runsc for ${ARCH}..."
          wget -q ${URL}/runsc ${URL}/runsc.sha512
          sha512sum -c runsc.sha512
          rm runsc.sha512
          chmod a+rx runsc
          mv runsc /install/
          echo "runsc installed: $(/install/runsc --version)"
        fi

        # Merge runtimes key into daemon config — use python3 to avoid overwriting existing keys
        DAEMON_JSON=/dockerconfig/docker.json
        if [ ! -f "${DAEMON_JSON}" ]; then echo '{}' > "${DAEMON_JSON}"; fi
        python3 - <<'PYEOF'
import json, os
path = os.environ.get('DAEMON_JSON', '/dockerconfig/docker.json')
with open(path) as f:
    cfg = json.load(f)
cfg.setdefault('runtimes', {})['runsc'] = {
    'path': '/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc',
    'runtimeArgs': ['--platform=systrap']
}
with open(path, 'w') as f:
    json.dump(cfg, f, indent=2)
print('daemon.json updated.')
PYEOF

volumes:
  runsc-runtime-binaries:
    name: runsc-runtime-binaries
```

After running: `orb restart docker`

**Key insight:** `runsc install --config-file /path` may also work inside the Alpine container (it writes to the specified path), but using Python for the JSON merge is more reliable because `runsc install` may not correctly detect the OrbStack-specific path without the `--config-file` flag.

**Source:** OrbStack docs (docs.orbstack.dev/docker), research file 04-macos-vm-options.md, dev.to gVisor-in-Docker-Desktop article (confirmed volume path pattern)

### Pattern 3: Non-Root User in Dockerfile

**What:** Create a group and user with explicit numeric UID/GID in the Dockerfile and switch to it before the ENTRYPOINT.

**When to use:** Every container Dockerfile in this project. Required for SAND-04.

**Example:**
```dockerfile
FROM ubuntu:24.04

# Install system dependencies first (as root)
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    curl \
    dnsutils \
    && rm -rf /var/lib/apt/lists/*

# Create non-root user with numeric UID 10000
# Using groupadd + useradd (Debian/Ubuntu) is preferred over adduser
# because it gives explicit control over GID/UID without prompts
ARG UID=10000
ARG GID=10001
RUN groupadd --gid ${GID} sandbox \
    && useradd --uid ${UID} --gid ${GID} --no-create-home --shell /bin/bash sandbox

# Set workdir and own it
WORKDIR /workspace
RUN chown ${UID}:${GID} /workspace

# Switch to non-root user
USER ${UID}:${GID}

CMD ["/bin/bash"]
```

**Why numeric UID:** UIDs below 10000 can collide with system users across distros. Using 10000/10001 is a widely-adopted convention (referenced in Docker community best practices). The UID is explicit so `chown 10000:10001` works predictably outside the container (e.g., for volume permission setup).

**Source:** Docker blog "Understanding the Docker USER Instruction", Nick Janetakis blog on non-root containers

### Pattern 4: DNS Configuration for gVisor Containers

**What:** Pass `--dns 1.1.1.1` (or `--dns 8.8.8.8`) to `docker run`. This bypasses Docker's embedded DNS server at `127.0.0.11`, which gVisor's isolated netstack cannot reach.

**When to use:** Any `docker run --runtime=runsc` invocation. The `--dns` flag is a Docker flag, not a gVisor flag — it works by writing `/etc/resolv.conf` inside the container with the specified nameserver. gVisor's netstack reads this file and uses the specified server directly, bypassing `127.0.0.11`.

**Example (Makefile run target):**
```make
run:
    docker run --rm -it \
        --runtime=runsc \
        --dns 1.1.1.1 \
        --dns 8.8.8.8 \
        sandbox-base:latest
```

**Why not bake into Dockerfile:** DNS is a launch-time concern, not a build-time concern. The `--dns` flag writes `/etc/resolv.conf` at container startup; if baked with `RUN echo "nameserver 1.1.1.1"` the value is correct but it is overwritten by Docker at launch anyway (Docker always manages `resolv.conf`). The `--dns` flag is the right place.

**Why `127.0.0.11` fails:** Docker's user-defined bridge networks use an embedded DNS server bound to the loopback interface at `127.0.0.10`/`127.0.0.11`. gVisor's sandboxed netstack is isolated from the host network namespace and cannot reach this loopback address. The problem is closed "not planned" in gVisor GitHub issue #7523 — explicit DNS is the permanent solution.

**Source:** gVisor GitHub issue #7523, Docker networking docs, gVisor FAQ

### Pattern 5: verify-runtime Makefile Target

**What:** A Makefile target that checks whether `runsc` is registered in Docker's runtime list. Exits non-zero with a clear human-readable error if not found.

**When to use:** Phase 1 validation gate. Run before any test that requires `--runtime=runsc`.

**Example:**
```make
.PHONY: verify-runtime smoke-test

verify-runtime:
	@echo "Checking for runsc runtime..."
	@if ! docker info --format '{{range $$k, $$v := .Runtimes}}{{println $$k}}{{end}}' 2>/dev/null | grep -q '^runsc$$'; then \
		echo ""; \
		echo "ERROR: runsc runtime not registered with Docker."; \
		echo ""; \
		echo "  On Linux:  sudo ./scripts/install/linux-gvisor-install.sh"; \
		echo "  On macOS:  docker compose -f scripts/install/orbstack-runsc.yml run --rm runsc-installer"; \
		echo "             orb restart docker"; \
		echo ""; \
		exit 1; \
	fi
	@echo "OK: runsc runtime registered."

smoke-test: verify-runtime
	@echo "Running gVisor smoke test..."
	@OUTPUT=$$(docker run --rm --runtime=runsc --dns 1.1.1.1 ubuntu:24.04 \
		sh -c 'cat /proc/version && dmesg 2>/dev/null | head -3' 2>&1); \
	if echo "$$OUTPUT" | grep -qi "gvisor\|gVisor\|Starting gVisor"; then \
		echo "OK: gVisor kernel confirmed."; \
		echo "$$OUTPUT" | head -3; \
	else \
		echo "ERROR: Container started but gVisor kernel not detected."; \
		echo "Output was: $$OUTPUT"; \
		exit 1; \
	fi
	@echo "Running DNS smoke test..."
	@docker run --rm --runtime=runsc --dns 1.1.1.1 ubuntu:24.04 \
		nslookup google.com 1.1.1.1 | grep -q "Address" \
		&& echo "OK: DNS resolves inside gVisor container." \
		|| (echo "ERROR: DNS resolution failed inside gVisor container." && exit 1)
```

**Source:** GNU Make docs, gVisor quick-start docs (dmesg/uname verification pattern)

### Pattern 6: Docker Daemon Reload vs. Restart

**What:** After editing `daemon.json`, the Docker daemon must be told to re-read it. `systemctl reload docker` is preferred over `systemctl restart docker` for installations with running containers.

| Command | Effect | Use When |
|---------|--------|----------|
| `systemctl reload docker` | Sends SIGHUP; re-reads daemon.json; running containers are unaffected | Adding a new runtime (runsc) to daemon.json |
| `systemctl restart docker` | Stops daemon + all containers; restarts fresh | Major changes (default-runtime change, storage driver change) |
| `orb restart docker` (macOS) | Restarts OrbStack's Docker engine only; does not touch Linux Machines | After editing `~/.orbstack/config/docker.json` |

**Critical note:** On OrbStack, `orb restart docker` is the correct command. Do NOT use the OrbStack GUI's "Restart" button — GUI restarts may overwrite `~/.orbstack/config/docker.json` if the GUI has buffered settings. Use the CLI.

**Source:** Docker live-restore docs, docs.docker.com/engine/daemon/live-restore, OrbStack docs

### Anti-Patterns to Avoid

- **Overwriting daemon.json instead of merging:** If the file already contains `"log-driver"` or `"storage-opts"` keys, overwriting breaks the existing Docker config. Always read-parse-merge-write.
- **Using `runsc install` without `--config-file` on OrbStack:** The auto-detected config path is `/etc/docker/daemon.json` inside the VM, not `~/.orbstack/config/docker.json` on macOS. Always use the Python merge with the explicit path.
- **Using `--platform=kvm` on macOS:** Fails with a fatal error at container start. OrbStack explicitly does not support nested KVM (GitHub issue #1504, closed "planned" with no ETA as of October 2024). Use `--platform=systrap` always.
- **Using `adduser` instead of `useradd` in Dockerfiles:** `adduser` prompts for input on some systems without `-D` flag. `useradd` with explicit `--uid`/`--gid` flags is unambiguous in scripts.
- **Running `systemctl restart docker` in the install script:** Terminates any running containers on the host. `systemctl reload docker` is sufficient to register a new runtime.

---

## Don't Hand-Roll

| Problem | Don't Build | Use Instead | Why |
|---------|-------------|-------------|-----|
| JSON daemon config update | String manipulation / sed / grep | Python `json.load` + `json.dump` or `jq` | JSON merge via string tools silently corrupts if existing config has trailing commas, comments, or unexpected whitespace |
| Binary integrity verification | File size check or skip | `sha512sum -c` against the downloaded `.sha512` file | gVisor supplies signed checksums; using them prevents installing a corrupted binary |
| Runtime presence detection | Parsing `docker info` text output | `docker info --format '{{json .Runtimes}}'` piped to `grep` | Text parsing of `docker info` is brittle across Docker versions; `--format` is stable |
| DNS workaround for gVisor | Custom DNS resolver sidecar container | `--dns 1.1.1.1` flag on `docker run` | The sidecar approach requires network namespace sharing and creates a dependency; the `--dns` flag is a one-liner at launch |
| Dockerfile user creation | `adduser` with interactive flags | `groupadd` + `useradd --uid --gid --no-create-home` | `useradd` gives deterministic UID/GID assignment; `adduser` behavior varies by distro |

**Key insight:** The daemon.json merge is the most common source of subtle failures in gVisor setup scripts — overwriting the file works on a fresh machine but corrupts production Docker configs that already have settings.

---

## Common Pitfalls

### Pitfall 1: OrbStack daemon.json Overwritten by GUI

**What goes wrong:** Developer opens OrbStack preferences, adjusts memory or CPU limits, clicks Save. OrbStack writes a new `docker.json` from its internal settings model, dropping any keys it doesn't know about — including the `runtimes` block that registers `runsc`.

**Why it happens:** OrbStack GUI manages a subset of Docker daemon settings. When it writes the file, it writes only what it knows. Unknown keys (like `runtimes`) are silently dropped in some versions.

**How to avoid:** After any OrbStack settings change, run `make verify-runtime` or check `docker info | grep runsc`. The `verify-runtime` Makefile target should print a clear re-install instruction when `runsc` is missing.

**Warning signs:** `docker: Error response from daemon: Unknown runtime specified runsc.`

**Confirmed:** OrbStack GitHub issue #1796 (registry mirror config lost), issue #836 (Docker volume path lost after sleep). The pattern of config loss is documented; the fix in v1.5.0 addressed the sleep/wake case but GUI-triggered writes are a separate mechanism.

### Pitfall 2: Wrong Binary Path in daemon.json on OrbStack

**What goes wrong:** `daemon.json` references `/usr/local/bin/runsc` (the standard Linux path) but the Docker daemon running inside OrbStack's VM cannot find it there because the binary was installed into a named volume at `/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc`.

**Why it happens:** Copy-pasting the Linux daemon.json example without adjusting for the volume-based install.

**How to avoid:** The OrbStack installer compose file explicitly writes the volume path. Never hardcode `/usr/local/bin/runsc` in the OrbStack daemon config.

**Warning signs:** `runsc: no such file or directory` in Docker engine logs after `orb restart docker`, even though `docker info` shows the runtime registered (because the check is path-syntax, not path-exists).

### Pitfall 3: DNS Failure Inside gVisor Container

**What goes wrong:** `nslookup google.com` or `curl https://example.com` hangs or returns `NXDOMAIN` from inside a `--runtime=runsc` container.

**Why it happens:** Docker's default DNS configuration writes `nameserver 127.0.0.11` into the container's `/etc/resolv.conf`. gVisor's network stack is isolated from the host's loopback interface and cannot reach this address.

**How to avoid:** Always pass `--dns 1.1.1.1` (or `--dns 8.8.8.8`) to `docker run`. This replaces `127.0.0.11` with a public resolver that gVisor's netstack can reach via the normal network path.

**Warning signs:** External connectivity works (ping by IP succeeds) but hostnames don't resolve. This is the signature pattern of DNS-but-not-network failure.

**Note:** This is a closed "not planned" issue in gVisor (issue #7523). The `--dns` flag is the permanent solution, not a workaround.

### Pitfall 4: `systemctl restart docker` During Install Kills Running Agents

**What goes wrong:** An install script that calls `systemctl restart docker` terminates all running containers on the host — including any agent sessions or other containers the developer has open.

**Why it happens:** `restart` is the common pattern for "apply changes." But adding a new runtime to daemon.json only needs a `reload` (SIGHUP).

**How to avoid:** Use `systemctl reload docker` after daemon.json edits. Reserve `restart` for storage driver changes or default-runtime changes that genuinely require a full daemon restart.

**Warning signs:** All running containers stop unexpectedly after running the gVisor install script.

### Pitfall 5: KVM Platform Selected Instead of Systrap

**What goes wrong:** Container start fails with `FATAL Aborting: error creating sandbox` or EOF on the sandbox header. The gVisor runtime is registered but containers cannot start.

**Why it happens:** gVisor auto-detects the platform. If `/dev/kvm` is present (even if non-functional), it may attempt KVM. Inside the OrbStack VM, KVM is not available.

**How to avoid:** Always set `"runtimeArgs": ["--platform=systrap"]` explicitly in daemon.json. Do not leave platform unspecified.

**Warning signs:** Error at container start that references "kvm" or "creating sandbox"; the container never reaches running state.

### Pitfall 6: `dmesg` Not Showing gVisor Inside OrbStack Alpine Images

**What goes wrong:** Smoke test runs `dmesg` inside the container and gets an empty output or "Operation not permitted" — making it seem like gVisor is not running.

**Why it happens:** `dmesg` requires `/proc/kmsg` access. Minimal images (Alpine, distroless) may not have `dmesg` installed. Some configurations restrict `dmesg` for non-root users.

**How to avoid:** Use `/proc/version` as the primary verification path — it always works and contains the string "gVisor" when the container is running under runsc. Use `dmesg` as supplementary output only.

```bash
cat /proc/version
# Output under gVisor: Linux version 4.4.0 (#1 SMP Sun Jan 10 15:06:54 PST 2021) (gVisor)
```

**Warning signs:** Smoke test reports failure but the container actually started fine; check `/proc/version` directly.

---

## Code Examples

### Verifying gVisor Is Active (Inside Container)
```bash
# Source: gvisor.dev/docs/user_guide/quick_start/docker/ + /proc/version pattern
# Primary check — works in all images without dmesg
cat /proc/version
# Expected: Linux version 4.4.0 ... (gVisor)

# Secondary check — requires dmesg binary + ubuntu/debian base
dmesg 2>/dev/null | head -5
# Expected: [ 0.000000] Starting gVisor...

# Portable one-liner for smoke-test script
grep -qi gvisor /proc/version && echo "gVisor: active" || echo "gVisor: NOT detected"
```

### Verifying runsc Registered with Docker (From Host)
```bash
# Source: Docker docs --format flag
docker info --format '{{range $k, $v := .Runtimes}}{{println $k}}{{end}}' | grep runsc
# Exit code 0 = registered; exit code 1 = not registered
```

### Minimal daemon.json for Linux (Merge Fragment)
```json
{
    "runtimes": {
        "runsc": {
            "path": "/usr/local/bin/runsc",
            "runtimeArgs": ["--platform=systrap"]
        }
    }
}
```

### Minimal daemon.json for OrbStack (Merge Fragment)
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

### Python JSON Merge (Used in Both Installers)
```python
# Source: Python stdlib json module
import json

path = '/etc/docker/daemon.json'  # or '/dockerconfig/docker.json' for OrbStack

# Read existing (or start with empty object)
try:
    with open(path) as f:
        cfg = json.load(f)
except (FileNotFoundError, json.JSONDecodeError):
    cfg = {}

# Merge runtimes key — preserves all other existing keys
cfg.setdefault('runtimes', {})['runsc'] = {
    'path': '/usr/local/bin/runsc',  # adjust path per platform
    'runtimeArgs': ['--platform=systrap']
}

# Write back
with open(path, 'w') as f:
    json.dump(cfg, f, indent=2)
```

### Non-Root User Dockerfile Fragment
```dockerfile
# Source: Docker blog "Understanding the Docker USER Instruction"
ARG UID=10000
ARG GID=10001
RUN groupadd --gid ${GID} sandbox \
    && useradd --uid ${UID} --gid ${GID} --no-create-home --shell /bin/bash sandbox
WORKDIR /workspace
RUN chown ${UID}:${GID} /workspace
USER ${UID}:${GID}
```

### DNS Verification Inside gVisor Container
```bash
# Source: SAND-05 requirement; gVisor GitHub issue #7523
docker run --rm --runtime=runsc --dns 1.1.1.1 ubuntu:24.04 \
    nslookup google.com 1.1.1.1
# Expected: "Address: 142.250.x.x" — external DNS resolves
```

---

## Environment Availability

| Dependency | Required By | Available | Version | Fallback |
|------------|------------|-----------|---------|----------|
| Docker Engine | All plans | Yes | 27.5.1 (OrbStack) | — |
| OrbStack | 01-02 (macOS) | Yes | Active on this machine | Lima (more setup) |
| `~/.orbstack/config/docker.json` | 01-02 | Yes | `{}` (empty, ready) | Create it |
| `orb` CLI | 01-02 (restart) | Yes | Present at `/usr/local/bin/orb` | — |
| Python 3 | Installer scripts | Yes | 3.14.3 (macOS) / 3.x (Alpine) | jq (less portable) |
| GNU Make | Makefile targets | Yes | 3.81 | — |
| `runsc` binary | 01-01, 01-02 | Not yet installed | — | Install is the deliverable |
| Ubuntu/Debian VM | 01-01 (Linux script) | Not on this machine | — | Script must be authored and tested on a Linux target |

**Missing dependencies with no fallback:**
- `runsc` runtime — this is the deliverable of Phase 1, not a pre-existing dependency.
- Linux Ubuntu/Debian environment for 01-01 testing — script must be written on macOS but tested against a Linux target (CI, VM, or remote host).

**Missing dependencies with fallback:**
- None. All tooling for OrbStack-side work is available.

---

## Validation Architecture

`nyquist_validation` is enabled in `.planning/config.json`. Phase 1 has no conventional unit-testable code (it is infrastructure scripts, not application logic), so the test framework is shell-based validation via Makefile targets.

### Test Framework

| Property | Value |
|----------|-------|
| Framework | Shell scripts + Makefile targets (no test runner like pytest/jest) |
| Config file | `Makefile` (root of repo) |
| Quick run command | `make verify-runtime` |
| Full suite command | `make smoke-test` |

### Phase Requirements → Test Map

| Req ID | Behavior | Test Type | Automated Command | File Exists? |
|--------|----------|-----------|-------------------|-------------|
| SAND-01 | `docker run --runtime=runsc` starts a container | smoke | `make smoke-test` | Wave 0 (Makefile target) |
| SAND-01 | Container kernel is actually gVisor, not runc | smoke | `grep -qi gvisor /proc/version` inside smoke test | Wave 0 (inside smoke-test.sh) |
| SAND-02 | Linux install script is idempotent (re-run = no change) | integration | `./scripts/install/linux-gvisor-install.sh` run twice; second run exits 0 with no package changes | Wave 0 (requires Linux target) |
| SAND-03 | OrbStack Compose installer succeeds and registers runtime | integration | `make verify-runtime` after running orbstack installer | Wave 0 (Makefile target) |
| SAND-04 | Container process runs as non-root | smoke | `docker run --rm --runtime=runsc sandbox-base id` output contains `uid=10000` | Wave 0 (inside smoke-test.sh) |
| SAND-05 | DNS resolves inside gVisor container with --dns flag | smoke | `docker run --rm --runtime=runsc --dns 1.1.1.1 ubuntu nslookup google.com` | Wave 0 (inside smoke-test.sh) |

### Sampling Rate
- **Per-task:** `make verify-runtime` (fast, no container launch)
- **Per-wave merge:** `make smoke-test` (launches a container, ~10 seconds)
- **Phase gate:** Full `make smoke-test` green on both Linux and macOS before Phase 2 begins

### Wave 0 Gaps

- `Makefile` — root Makefile with `verify-runtime` and `smoke-test` targets
- `scripts/install/linux-gvisor-install.sh` — idempotent APT installer
- `scripts/install/orbstack-runsc.yml` — Alpine volume bootstrap Compose file
- `scripts/smoke-test.sh` — shell script that runs the SAND-01/04/05 checks inside a gVisor container
- `Dockerfile` — base sandbox image with non-root user (UID 10000)

---

## Sources

### Primary (HIGH confidence)
- [gVisor Installation Guide](https://gvisor.dev/docs/user_guide/install/) — APT method, daemon.json format, runsc install command
- [gVisor Docker Quick Start](https://gvisor.dev/docs/user_guide/quick_start/docker/) — dmesg verification, hello-world test
- [gVisor Platform Guide](https://gvisor.dev/docs/architecture_guide/platforms/) — systrap vs KVM, VM environment requirements
- [gVisor Networking Guide](https://gvisor.dev/docs/user_guide/networking/) — DNS limitations, --network options
- [OrbStack Docker Docs](https://docs.orbstack.dev/docker/) — daemon.json path, `orb restart docker` command
- [Docker Live Restore Docs](https://docs.docker.com/engine/daemon/live-restore/) — reload vs restart behavior
- [Docker USER instruction blog](https://www.docker.com/blog/understanding-the-docker-user-instruction/) — non-root user best practices
- Research file `04-macos-vm-options.md` — full OrbStack volume bootstrap Compose, confirmed paths

### Secondary (MEDIUM confidence)
- [gVisor GitHub issue #7523](https://github.com/google/gvisor/issues/7523) — DNS resolution failure on user-defined networks; closed "not planned"
- [OrbStack GitHub issue #1504](https://github.com/orbstack/orbstack/issues/1504) — KVM nested virt not supported, confirmed October 2024
- [OrbStack GitHub issue #836](https://github.com/orbstack/orbstack/issues/836) — docker path loss after sleep; fixed v1.5.0
- [OrbStack GitHub issue #1796](https://github.com/orbstack/orbstack/issues/1796) — daemon config overwritten by GUI (registry mirrors case)
- [dev.to: gVisor in Docker Desktop](https://dev.to/rimelek/using-gvisors-container-runtime-in-docker-desktop-374m) — volume-based install pattern (same pattern used for OrbStack)
- [Nick Janetakis: Running Docker containers as non-root](https://nickjanetakis.com/blog/running-docker-containers-as-a-non-root-user-with-a-custom-uid-and-gid) — numeric UID pattern

### Tertiary (LOW confidence)
- None required — all critical claims are sourced from HIGH or MEDIUM sources.

---

## Metadata

**Confidence breakdown:**
- Standard stack: HIGH — tools are official packages from gvisor.dev and OrbStack; versions confirmed against running environment
- Architecture patterns: HIGH — idempotent bash patterns are canonical; daemon.json merge via Python is straightforward; OrbStack volume path confirmed in research
- Pitfalls: HIGH for most; MEDIUM for "OrbStack GUI reset" (conditions partially documented, fix confirmed in v1.5.0 but GUI-triggered writes are a separate mechanism)
- DNS behavior: HIGH — gVisor DNS limitation is a closed upstream issue; --dns flag bypass is confirmed behavior

**Research date:** 2026-03-26
**Valid until:** 2026-06-26 (stable — gVisor APT channel, OrbStack paths, and Docker daemon.json format are stable APIs; re-check if OrbStack major version changes)
