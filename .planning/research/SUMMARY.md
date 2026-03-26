# Project Research Summary

**Project:** LLM Agent Sandbox (Docker + gVisor + mitmproxy)
**Domain:** Developer tooling / security sandboxing
**Researched:** 2026-03-26
**Confidence:** MEDIUM-HIGH

---

## Executive Summary

This project builds a sandbox that runs LLM coding agents (e.g. Claude Code) inside gVisor-hardened Docker containers with all outbound HTTP/HTTPS traffic routed through a mitmproxy instance that enforces a URL whitelist and surfaces an interactive CLI prompt for non-whitelisted requests. The security model layers gVisor's syscall interception (preventing kernel escapes) over network-level traffic control (preventing unauthorized exfiltration or unexpected API calls). Google uses essentially the same architecture — gVisor + network egress controls — in its production Agent Sandbox product for Cloud Run.

The most important architectural decision is that mitmproxy runs on the HOST (macOS or Linux), not inside the gVisor container. Attempting to run iptables-based transparent proxy interception inside a gVisor container is unreliable because gVisor implements its own userspace network stack (netstack) with only partial iptables support. Instead, the agent container is started with `HTTP_PROXY` / `HTTPS_PROXY` environment variables pointing at `host.docker.internal:8080` (OrbStack) or the equivalent host address, and mitmproxy runs in explicit (`--mode regular`) proxy mode. This completely sidesteps the iptables-in-gVisor problem and keeps the interactive prompt natively on the operator's terminal.

On macOS, the recommended path is OrbStack (v1.5.0+) with the gVisor `runsc` binary installed via a Docker volume bootstrap (an Alpine container that downloads the binary and writes the daemon config to `~/.orbstack/config/docker.json`). OrbStack's Docker VM does not support nested KVM, so gVisor must be configured with `--platform=systrap` explicitly — this is the correct choice for any VM environment. The combined overhead of gVisor (systrap) + OrbStack's VM layer is acceptable for agent workloads, with the filesystem-intensive operations (npm install, pip install) being the most affected.

---

## Key Findings

### gVisor Setup (01-gvisor-setup.md)

gVisor interposes ~274 Linux syscalls through a Go user-space "Sentry" process, requiring an attacker to chain two separate exploits to escape the sandbox. It is used by Google in production for LLM code execution. The systrap platform (default since mid-2023) requires only `SECCOMP_RET_TRAP` kernel support and works in all VM environments; the KVM platform is bare-metal only. Installation via APT auto-configures Docker; manual binary installation requires `runsc install && systemctl reload docker`. The most impactful known limitations for this project are: iptables inside the sandbox is unreliable (partial support only), Docker bridge DNS at `127.0.0.11` is unreachable from gVisor's isolated network namespace (use `--dns` flag), and file I/O has measurable overhead (mitigated by rootfs overlay enabled with `--overlay2=all:self`).

**Core technologies:**
- `runsc` (gVisor runtime): syscall-level container isolation — defense-in-depth against kernel escapes from untrusted agent code
- systrap platform: the only viable gVisor platform in VM/macOS environments — no hardware virtualization required
- `--platform=systrap` in `runtimeArgs`: must be set explicitly; do not rely on default auto-detection when KVM might be attempted

### mitmproxy Interception (02-mitmproxy-interception.md)

mitmproxy in explicit proxy mode (`--mode regular`) is the correct approach for this architecture. The agent container sets `HTTP_PROXY` / `HTTPS_PROXY` environment variables; no iptables rules are needed inside or outside the container. mitmproxy generates per-connection TLS leaf certificates signed by a CA that must be injected into the container's trust store. Critically, each HTTP client library (Python `requests`, Node.js, `curl`, `aiohttp`, `httpx`) maintains its own trust anchor — setting only the system trust store is insufficient. The `requests` library specifically uses its own `certifi` bundle and ignores the system store unless `REQUESTS_CA_BUNDLE` is set as an environment variable. For streaming LLM responses (SSE / chunked transfer), mitmproxy buffers the full response body by default, which breaks real-time token streaming; this is fixed by setting `flow.response.stream = True` in the `responseheaders` hook. The flow intercept API (`flow.intercept()` + `await flow.wait_for_resume()`) supports blocking a request pending an async operator decision without stalling other flows.

**Core technologies:**
- `mitmdump --mode regular`: headless explicit-proxy daemon — no iptables, no NET_ADMIN capability needed
- `flow.intercept()` / `flow.wait_for_resume()`: async flow hold for operator approval — non-blocking, other flows continue
- `flow.response.stream = True` in `responseheaders` hook: prevents buffering of streaming LLM responses
- `REQUESTS_CA_BUNDLE`, `NODE_EXTRA_CA_CERTS`, `SSL_CERT_FILE`: per-library env vars — system store alone is not sufficient

### Process Tracking (03-process-tracking.md)

When mitmproxy intercepts a request, `flow.client_conn.peername` provides the TCP source port of the originating process. On standard Linux, mapping this to a process name involves reading `/proc/net/tcp` to find the socket inode for that port, then scanning `/proc/<pid>/fd/` symlinks to find which PID owns that inode — a well-documented, root-accessible mechanism. Inside a gVisor container this approach is uncertain: `/proc/net/tcp` is implemented by the Sentry and the inode values it reports may not consistently match the fd symlinks it serves (the cross-reference has not been confirmed in public test data). The practical fallback for gVisor containers is to read `/proc/1/comm` (the PID 1 comm name, which is the container's main process) since agent containers typically run a single application process. The `FALLBACK_PROCESS_NAME` environment variable provides a clean override when automatic detection is unreliable.

**Decision for this project:** use `/proc/net/tcp` inode lookup as the primary path, fall back to PID 1 `comm` name for gVisor containers where inode cross-referencing may return nothing. Run the gVisor inode self-test from research file 03 before relying on the full lookup.

### macOS VM Options (04-macos-vm-options.md)

OrbStack is the recommended development environment. It runs a lightweight Linux VM via Apple Hypervisor.framework, forwards the Docker socket transparently to the macOS terminal, and resolves `host.docker.internal` to the macOS host from inside containers — which is exactly what the explicit-proxy architecture requires. OrbStack v1.5.0+ (March 2024) resolved a seccomp suspension bug that could affect gVisor. The `runsc` binary cannot be installed directly onto OrbStack's Docker VM filesystem from the macOS side; instead it is bootstrapped via a Compose file that runs an Alpine container to download the binary into a named Docker volume, then writes the runtime configuration to `~/.orbstack/config/docker.json`. Lima is a solid fallback with better VM shell access but requires manual `DOCKER_HOST` setup. Docker Desktop is not recommended due to config reset behavior when the Preferences UI is used.

---

## Architecture Overview

```
macOS Terminal
  mitmproxy (--mode regular, port 8080)
    - whitelist_addon.py: intercept, check, prompt operator
    - operator approves/denies from this terminal
    - CA cert at ~/.mitmproxy/mitmproxy-ca-cert.pem

OrbStack Linux VM
  Docker Engine
    gVisor container (--runtime=runsc --platform=systrap)
      Agent process (Claude Code, etc.)
        HTTP_PROXY=http://host.docker.internal:8080
        HTTPS_PROXY=http://host.docker.internal:8080
        REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt
        NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt
        mitmproxy CA cert injected into system trust store

Traffic flow:
  Agent -> [gVisor netstack] -> OrbStack VM -> host.docker.internal:8080 -> mitmproxy
                                                                                |
                                                                    Whitelist match?
                                                                   YES -> forward
                                                                    NO -> block + prompt
```

**What runs where:**
- mitmproxy: macOS host — so the interactive prompt appears in the operator's terminal natively
- gVisor container + agent: OrbStack Linux VM — isolated sandbox
- CA cert: baked into the container image at build time (or bind-mounted at runtime)
- Operator control: mitmproxy terminal on macOS; optionally also via mitmweb REST API (port 8081)

---

## Critical Gotchas

1. **iptables inside gVisor is unreliable — use explicit proxy mode.** gVisor's netstack has partial iptables support. Transparent proxy mode (which requires iptables REDIRECT) will fail silently or partially inside a gVisor container. Always use `--mode regular` with `HTTP_PROXY` / `HTTPS_PROXY` env vars. This is the single most important architectural constraint.

2. **OrbStack daemon config is at `~/.orbstack/config/docker.json`, not `/etc/docker/daemon.json`.** The standard `runsc install` command writes to the wrong path. The installer Compose file must bind-mount `~/.orbstack/config` and write the runtime config there manually. Additionally, changing settings in the OrbStack GUI can overwrite this file — always verify the `runtimes` key is present after any OrbStack settings change.

3. **gVisor must use `--platform=systrap` on macOS (and any VM).** KVM nested virtualization is unavailable in OrbStack (planned but unimplemented as of early 2026), Lima (QEMU and VZ), and Docker Desktop on Apple Silicon. Using `--platform=kvm` will produce a fatal error at container start. Set `--platform=systrap` explicitly in `runtimeArgs` — do not rely on the default.

4. **Every HTTP client library needs its own CA trust configuration.** Adding the mitmproxy CA cert to the system trust store (`update-ca-certificates`) is necessary but not sufficient. Python `requests` uses certifi's private bundle; set `REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt`. Node.js needs `NODE_EXTRA_CA_CERTS`. Test every HTTP client the agent uses — each one independently may bypass the system store.

5. **Streaming LLM responses require `flow.response.stream = True`.** Without this, mitmproxy buffers the entire response body before firing the `response` hook. A 32K-token streaming response becomes a blocking buffer. Set streaming in the `responseheaders` hook; the whitelist check happens in the `request` hook (before the response starts) and is unaffected.

6. **gVisor `/proc/net/tcp` inode cross-reference to `/proc/<pid>/fd` is unconfirmed.** The `/proc/net/tcp` file is readable inside gVisor, but whether its inode values consistently match fd symlinks in `/proc/<pid>/fd` has not been validated publicly. Do not assume the full `/proc`-based PID lookup works without running the self-test. Fall back to PID 1 comm name for single-process agent containers.

7. **`runsc` binary must live inside the Docker VM filesystem, not on the macOS filesystem.** The Docker daemon runs inside the OrbStack Linux VM; `runtimeArgs.path` must be a path accessible to the daemon. The volume-based install places the binary at `/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc` inside the VM — this is the correct path to reference in `docker.json`.

8. **Docker bridge DNS (`127.0.0.11`) is unreachable from gVisor's netstack.** If using user-defined Docker networks for service discovery, DNS will fail silently. Pass `--dns <explicit-ip>` to the container, or use `host.docker.internal` / container IPs directly.

---

## Open Questions / Uncertainties

- **gVisor inode cross-reference in practice:** Does `/proc/net/tcp` inode lookup correctly identify PIDs inside a gVisor systrap container running on OrbStack? The research file contains a self-test script; this must be run against the actual environment before the process-tracking feature is considered reliable.

- **Agent proxy adherence:** Does the specific agent being sandboxed (Claude Code, Aider, etc.) honor `HTTP_PROXY` / `HTTPS_PROXY` for all its outbound connections? Some agents may make connections through bundled runtimes (embedded Node, Python subprocess) that need their own CA and proxy configuration. This requires testing with each specific agent binary.

- **mitmproxy on macOS host + OrbStack routing:** `host.docker.internal` reliably resolves to the macOS host from OrbStack containers per the official docs, but the specific combination of gVisor netstack (not standard Linux networking) + host.docker.internal resolution needs a quick smoke test. gVisor's netstack handles DNS internally; if it cannot reach the Docker DNS server (127.0.0.11), it may also fail to resolve `host.docker.internal`.

- **OrbStack config persistence:** The research notes that OrbStack GUI settings changes can overwrite `~/.orbstack/config/docker.json`. The exact conditions that trigger this are not fully documented. A CI or onboarding script should verify the runtime config on each `docker info` and re-run the installer if needed.

- **Certificate regeneration handling:** mitmproxy regenerates its CA on fresh install unless a pre-existing cert directory is mounted. The container image has the cert baked in at build time. If mitmproxy's cert directory is not persisted across host restarts, the baked-in cert in the container image will be stale and TLS interception will silently fail (clients will get cert errors and abort). The cert dir (`~/.mitmproxy` or a custom `--set confdir=` path) must be a persistent volume or a stable file on the host.

- **Non-HTTP traffic from the agent:** The explicit proxy approach only intercepts HTTP/HTTPS (ports 80/443). If the agent makes raw TCP connections (e.g., direct WebSocket without HTTP CONNECT, or connects to a database), those bypass mitmproxy entirely. gVisor does not block outbound TCP by itself. If full network egress control is needed beyond HTTP/HTTPS, an additional layer (host firewall rules from the VM) would be required.

---

## Implications for Roadmap

Based on the research, a natural build order emerges from hard dependencies: the sandbox runtime must exist before the proxy can be tested against it, and the proxy must work correctly before the interactive prompt is meaningful.

### Phase 1: Sandbox Foundation
**Rationale:** Everything else depends on a working gVisor container. This is the riskiest phase technically (platform compatibility on macOS) and must be validated first with a throwaway test image before any other code is written.
**Delivers:** A `docker run --runtime=runsc` command that starts a container on OrbStack with gVisor confirmed active; a documented `~/.orbstack/config/docker.json`; a repeatable installer Compose file checked into the repo.
**Addresses:** gVisor platform selection, OrbStack volume-bootstrap install, systrap configuration.
**Avoids:** Using KVM platform (fails on macOS); writing to wrong daemon.json path; neglecting to pin OrbStack >= 1.5.0 for seccomp support.
**Research flag:** No additional research needed — patterns are well-documented and the installer approach is confirmed.

### Phase 2: Proxy Intercept Core
**Rationale:** With the sandbox confirmed, the proxy layer can be built and tested. Explicit proxy mode is chosen over transparent mode specifically to avoid gVisor iptables complications found in Phase 1 validation.
**Delivers:** mitmproxy running on the macOS host in `--mode regular`; agent container with `HTTP_PROXY` / `HTTPS_PROXY` pointing at `host.docker.internal:8080`; CA cert injection into the container image; all major HTTP client libraries verified to use the injected cert; streaming responses flowing correctly.
**Addresses:** CA trust per library (REQUESTS_CA_BUNDLE, NODE_EXTRA_CA_CERTS), streaming response fix in `responseheaders` hook, mitmproxy startup script.
**Avoids:** Setting only system trust store and missing library-specific overrides; buffering streaming LLM responses without `flow.response.stream = True`.
**Research flag:** No additional research needed — mitmproxy explicit proxy mode is well-documented.

### Phase 3: Whitelist Addon + Operator Prompt
**Rationale:** The proxy is running and intercepting; now add the policy logic. The async intercept/resume pattern from the research is the correct model — it blocks the specific flow without stalling other concurrent requests.
**Delivers:** A `whitelist_addon.py` that allows configured URL patterns immediately, blocks others with `flow.intercept()`, writes pending requests to a queue, and presents an interactive CLI prompt to the operator for approval/denial; denied requests get a clean 403 response (not a connection kill); approved requests resume transparently.
**Addresses:** Whitelist pattern configuration, `flow.intercept()` + `await flow.wait_for_resume()` async pattern, operator decision channel (file, REST API, or stdin).
**Avoids:** Using `flow.kill()` instead of a 403 response (kill drops the TCP connection abruptly, which may confuse the agent); blocking the mitmproxy event loop with synchronous operator I/O.
**Research flag:** The operator notification channel (how to surface the prompt to the macOS terminal) needs a concrete design decision — file polling, mitmweb REST API, or embedding the prompt directly in mitmdump output.

### Phase 4: Process Name in Prompt
**Rationale:** The operator prompt is more useful if it shows which process (and ideally which tool call or sub-agent) made the request. This phase adds the `/proc/net/tcp` inode lookup with gVisor fallback.
**Delivers:** Each intercepted request in the operator prompt includes the originating process name (`curl`, `python`, `node`, etc.) sourced from `/proc/net/tcp` inode lookup with PID 1 comm fallback for gVisor containers.
**Addresses:** gVisor inode cross-reference uncertainty; `FALLBACK_PROCESS_NAME` env var pattern; `CAP_SYS_PTRACE` requirement for cross-UID fd reads (if mitmproxy runs as a different user than the agent).
**Avoids:** Assuming the inode lookup works in gVisor without running the self-test first.
**Research flag:** Run the gVisor inode self-test (from 03-process-tracking.md) in Phase 1 or 2 validation environment. If inode lookup fails, this phase is scoped to the PID 1 fallback only.

### Phase 5: Hardening + Developer Experience
**Rationale:** Once the core sandbox + proxy + prompt loop works, harden the setup for regular use: reproducible cert management, config verification on startup, performance tuning, and documentation.
**Delivers:** Persistent mitmproxy cert directory; startup script that validates gVisor runtime config before launching; `--overlay2=all:self` rootfs overlay for filesystem performance; `--dns` flag wired in to avoid Docker bridge DNS failures; Makefile or shell scripts for common operations.
**Addresses:** Cert regeneration risk; OrbStack config reset detection; filesystem overhead for npm/pip operations.
**Avoids:** Silent TLS failures from stale baked-in cert; mysterious DNS failures in user-defined Docker networks.
**Research flag:** No additional research needed — these are engineering/packaging tasks with known solutions.

### Phase Ordering Rationale

- Phase 1 before everything else because the gVisor+OrbStack combination has unverified details (binary path, config location) that could invalidate assumptions in all later phases.
- Phase 2 before Phase 3 because the proxy must be working end-to-end (including CA trust and streaming) before adding policy logic on top — debugging policy and proxy simultaneously is harder.
- Phase 4 after Phase 3 because process name enrichment is additive to the prompt; the prompt is usable without it.
- Phase 5 last because hardening is only meaningful once the system works correctly.

### Research Flags

Needs validation before committing to implementation:
- **Phase 4:** Run the gVisor inode self-test from 03-process-tracking.md in the Phase 1 environment. Result determines whether Phase 4 implements full lookup or PID 1 fallback only.
- **Phase 2:** Smoke-test `host.docker.internal` DNS resolution from inside a gVisor container on OrbStack (not just a standard runc container). gVisor's netstack handles DNS differently.

Standard patterns (no research needed):
- **Phase 1:** gVisor installation and systrap configuration are fully documented.
- **Phase 2:** mitmproxy explicit proxy mode is well-documented with official examples.
- **Phase 5:** Docker volume management, startup scripts, and config validation are standard DevOps patterns.

---

## Confidence Assessment

| Area | Confidence | Notes |
|------|------------|-------|
| gVisor setup (systrap, installation) | HIGH | Primary sources: official gVisor docs; confirmed by multiple production deployments |
| KVM unavailable on macOS VMs | HIGH | Confirmed via OrbStack GitHub issue #1504; applies to Lima and Docker Desktop equally |
| OrbStack daemon.json path | MEDIUM | Community-confirmed; official OrbStack docs reference the path but installation via volume is not officially documented for OrbStack specifically |
| mitmproxy explicit proxy mode | HIGH | Official mitmproxy docs; well-exercised pattern |
| mitmproxy streaming fix | HIGH | Official API; confirmed behavior documented in mitmproxy GitHub issue #6944 |
| Per-library CA trust requirements | HIGH | Verified against certifi source and mitmproxy cert docs |
| Process tracking on standard Linux | HIGH | Well-documented kernel mechanism; used by ss, netstat, lsof |
| Process tracking inside gVisor | LOW | gVisor implements /proc/net/tcp but inode cross-reference has no public confirmation; empirical test required |
| host.docker.internal from gVisor container | MEDIUM | OrbStack docs confirm general DNS resolution; gVisor netstack behavior is an inference |

**Overall confidence:** MEDIUM-HIGH

### Gaps to Address

- **gVisor inode lookup validity:** Run the self-test from 03-process-tracking.md early (Phase 1 or 2). If it fails, Phase 4 implementation must use PID 1 fallback exclusively and this should be decided before Phase 4 begins.
- **Agent proxy adherence:** Test the specific agent binary with the proxy before declaring Phase 2 complete. Some agents (especially those with bundled Node.js or Python runtimes) may not honor system env vars for all connections.
- **host.docker.internal from gVisor netstack:** Quick connectivity test (`curl http://host.docker.internal:8080`) from inside a `--runtime=runsc` container on OrbStack confirms or denies this assumption early in Phase 2.
- **OrbStack config reset conditions:** Document exactly which OrbStack GUI actions reset `docker.json` and add a `make verify-runtime` target that fails visibly if the runsc runtime is missing.

---

## Sources

### Primary (HIGH confidence)
- [gVisor official docs](https://gvisor.dev/docs/) — installation, platforms, networking, compatibility
- [mitmproxy official docs](https://docs.mitmproxy.org/stable/) — proxy modes, cert management, addon API, flow lifecycle
- [OrbStack Docker docs](https://docs.orbstack.dev/docker/) — daemon config path, socket forwarding, host networking
- [Linux kernel /proc/net/tcp docs](https://www.kernel.org/doc/Documentation/networking/proc_net_tcp.txt) — socket table format

### Secondary (MEDIUM confidence)
- [OrbStack GitHub issue #1504](https://github.com/orbstack/orbstack/issues/1504) — KVM nested virt not supported (October 2024 confirmation)
- [OrbStack GitHub issue #958](https://github.com/orbstack/orbstack/issues/958) — seccomp fixed in v1.5.0
- [mitmproxy GitHub issue #7889](https://github.com/mitmproxy/mitmproxy/issues/7889) — transparent mode bridge network EADDRNOTAVAIL
- [mitmproxy GitHub issue #6944](https://github.com/mitmproxy/mitmproxy/issues/6944) — non-linear performance with large response bodies
- [Using gVisor in Docker Desktop (dev.to)](https://dev.to/rimelek/using-gvisors-container-runtime-in-docker-desktop-374m) — volume-based install pattern

### Tertiary (LOW confidence)
- [Code Sandboxes for LLMs (amirmalik.net)](https://amirmalik.net/2025/03/07/code-sandboxes-for-llm-ai-agents) — community survey of sandbox approaches
- [Sandcat (VirtusLab)](https://github.com/VirtusLab/sandcat) — WireGuard+mitmproxy reference architecture

---
*Research completed: 2026-03-26*
*Ready for roadmap: yes*
