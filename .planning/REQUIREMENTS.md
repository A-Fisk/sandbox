# Requirements: Agent Sandbox

**Defined:** 2026-03-26
**Core Value:** An agent that can't exfiltrate data or hit arbitrary endpoints is safe to run on production codebases — the URL review prompt is the critical control point that makes this trustworthy.

## v1 Requirements

### Sandbox Runtime

- [ ] **SAND-01**: Docker container runs with gVisor (`--runtime=runsc`) using the systrap platform
- [ ] **SAND-02**: gVisor installation is scripted and repeatable on Ubuntu/Debian (Linux)
- [ ] **SAND-03**: gVisor installation works on macOS via OrbStack (runsc bootstrapped via Docker volume)
- [ ] **SAND-04**: Container runs as a non-root user inside the sandbox
- [ ] **SAND-05**: DNS resolves correctly inside the gVisor container (explicit `--dns` flag, not Docker's 127.0.0.11 resolver)

### Proxy Interception

- [ ] **PROX-01**: mitmproxy runs on the host (not inside the container) in explicit proxy mode (`--mode regular`)
- [ ] **PROX-02**: Agent container is configured with `HTTP_PROXY` and `HTTPS_PROXY` pointing to the host mitmproxy (`host.docker.internal:8080` on macOS, host bridge IP on Linux)
- [ ] **PROX-03**: HTTPS traffic is intercepted and decrypted (mitmproxy CA cert injected into container trust store)
- [ ] **PROX-04**: CA cert trust is configured for: system store, Python `requests`/`certifi`, `httpx`, `aiohttp`, Node.js, `curl`
- [ ] **PROX-05**: Streaming LLM API responses are not buffered (`flow.response.stream = True` in `responseheaders` hook)
- [ ] **PROX-06**: Non-HTTP/HTTPS traffic (SSH, raw TCP) bypasses the proxy unaffected

### URL Filtering

- [ ] **FILT-01**: Whitelist is a YAML/JSON file listing allowed domains and/or URL patterns
- [ ] **FILT-02**: Requests matching the whitelist pass through silently with no operator interaction
- [ ] **FILT-03**: Requests not matching the whitelist are blocked and held until the operator responds
- [ ] **FILT-04**: Operator prompt shows: the full request URL and the calling process name
- [ ] **FILT-05**: Operator prompt offers three choices: Allow Once / Allow Always / Deny
- [ ] **FILT-06**: "Allow Once" grants a single-request pass — the URL is NOT added to the whitelist
- [ ] **FILT-07**: "Allow Always" adds the domain/URL to the whitelist and allows the current request
- [ ] **FILT-08**: "Deny" kills the request and returns an error to the agent

### Process Identification

- [ ] **PROC-01**: Calling process name is resolved from the mitmproxy source port via `/proc/net/tcp` inode lookup
- [ ] **PROC-02**: Falls back to reading PID 1's comm name when inode lookup fails (handles single-process gVisor containers)
- [ ] **PROC-03**: Process name resolution failure is non-fatal — prompt shows "unknown" rather than crashing

### Agent Entry Points

- [ ] **AGNT-01**: Launch script for Claude Code inside the sandbox (with proxy env vars and cert trust pre-configured)
- [ ] **AGNT-02**: Launch script for OpenCode inside the sandbox
- [ ] **AGNT-03**: Generic entry point for custom SDK-based agents (documented env vars to set)
- [ ] **AGNT-04**: Whitelist ships with a default set of entries covering Anthropic API, npm, PyPI, GitHub

### Platform Support

- [ ] **PLAT-01**: Full setup guide for Linux (Ubuntu/Debian) — native gVisor, mitmproxy on host
- [ ] **PLAT-02**: Full setup guide for macOS — OrbStack + gVisor volume bootstrap, mitmproxy on macOS host

### Documentation

- [ ] **DOCS-01**: Architecture overview explaining what runs where and why (host proxy, gVisor container, explicit proxy mode)
- [ ] **DOCS-02**: Whitelist configuration reference (format, domain matching rules, examples)
- [ ] **DOCS-03**: How the interactive prompt works (the three choices and their semantics, especially Allow Once vs Allow Always)
- [ ] **DOCS-04**: Troubleshooting guide covering common failures (cert trust, DNS, gVisor systrap, OrbStack daemon.json reset)

## v2 Requirements

### Enhanced Filtering

- **FILT-V2-01**: Per-agent identity — separate whitelist profiles for different agents running in the same environment
- **FILT-V2-02**: Request body inspection — show a snippet of the request body in the operator prompt for context
- **FILT-V2-03**: Audit log of all allowed/denied requests with timestamps and decisions

### Observability

- **OBS-V2-01**: Web UI dashboard showing real-time request stream (allowed, blocked, pending)
- **OBS-V2-02**: Session summary report — which URLs were accessed, which were denied, total request counts

### Distribution

- **DIST-V2-01**: Published Docker image on Docker Hub / GHCR with pre-baked cert and proxy config
- **DIST-V2-02**: Homebrew formula or install script for one-command macOS setup

### Kubernetes Deployment

- **K8S-V2-01**: gVisor RuntimeClass configuration for Kubernetes clusters
- **K8S-V2-02**: Network policies and egress gateway for URL filtering at cluster level
- **K8S-V2-03**: Mutating admission webhook to inject proxy settings into agent pods
- **K8S-V2-04**: Custom controller for whitelist management and request review workflow
- **K8S-V2-05**: Helm chart for deploying the sandbox system on Kubernetes/runAI clusters

## Out of Scope

| Feature | Reason |
|---------|--------|
| Windows support | Not a target platform for the team |
| Web UI for request review | Interactive CLI prompt covers the use case; web UI is v2 |
| Rate limiting / bandwidth controls | Network isolation is the goal, not QoS |
| Per-request body diffing / content inspection | Too noisy for v1; address in v2 prompt enhancements |
| VPN-based egress filtering | Proxy approach is simpler and gives HTTPS inspection |
| Kubernetes / multi-node deployment | Single-host focus for v1 |

## Traceability

| Requirement | Phase | Status |
|-------------|-------|--------|
| SAND-01 | Phase 1 | Pending |
| SAND-02 | Phase 1 | Pending |
| SAND-03 | Phase 1 | Pending |
| SAND-04 | Phase 1 | Pending |
| SAND-05 | Phase 1 | Pending |
| PROX-01 | Phase 2 | Pending |
| PROX-02 | Phase 2 | Pending |
| PROX-03 | Phase 2 | Pending |
| PROX-04 | Phase 2 | Pending |
| PROX-05 | Phase 2 | Pending |
| PROX-06 | Phase 2 | Pending |
| FILT-01 | Phase 3 | Pending |
| FILT-02 | Phase 3 | Pending |
| FILT-03 | Phase 3 | Pending |
| FILT-04 | Phase 3 | Pending |
| FILT-05 | Phase 3 | Pending |
| FILT-06 | Phase 3 | Pending |
| FILT-07 | Phase 3 | Pending |
| FILT-08 | Phase 3 | Pending |
| PROC-01 | Phase 4 | Pending |
| PROC-02 | Phase 4 | Pending |
| PROC-03 | Phase 4 | Pending |
| AGNT-01 | Phase 5 | Pending |
| AGNT-02 | Phase 5 | Pending |
| AGNT-03 | Phase 5 | Pending |
| AGNT-04 | Phase 5 | Pending |
| PLAT-01 | Phase 5 | Pending |
| PLAT-02 | Phase 5 | Pending |
| DOCS-01 | Phase 5 | Pending |
| DOCS-02 | Phase 5 | Pending |
| DOCS-03 | Phase 5 | Pending |
| DOCS-04 | Phase 5 | Pending |

**Coverage:**
- v1 requirements: 32 total
- Mapped to phases: 32
- Unmapped: 0 ✓

---
*Requirements defined: 2026-03-26*
*Last updated: 2026-03-26 after adding Kubernetes v2 requirements*
