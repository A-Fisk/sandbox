# Roadmap: Agent Sandbox

## Overview

Build a Docker + gVisor sandbox for LLM agents with mitmproxy-based URL filtering
and an interactive CLI prompt for non-whitelisted requests. The build sequence is
driven by hard dependencies: the gVisor runtime must exist before the proxy can be
tested against it; the proxy must intercept correctly before filtering policy is
meaningful; process name enrichment is additive once the prompt exists; and agent
entry points plus documentation close out v1 once the core control loop works.

## Phases

**Phase Numbering:**
- Integer phases (1, 2, 3): Planned milestone work
- Decimal phases (2.1, 2.2): Urgent insertions (marked with INSERTED)

Decimal phases appear between their surrounding integers in numeric order.

- [x] **Phase 1: Sandbox Foundation** - gVisor runtime installed and validated on Linux and macOS (completed 2026-03-27)
- [ ] **Phase 2: Proxy Interception Core** - mitmproxy on host intercepts all agent HTTPS with cert trust and streaming working
- [ ] **Phase 3: URL Filtering + Operator Prompt** - Whitelist addon blocks non-whitelisted requests and presents Allow Once / Allow Always / Deny prompt
- [ ] **Phase 4: Process Identification** - Operator prompt enriched with calling process name via /proc lookup with gVisor fallback
- [ ] **Phase 5: Agent Entry Points + Documentation** - Launch scripts for Claude Code and OpenCode, default whitelist, platform guides, and architecture docs

## Phase Details

### Phase 1: Sandbox Foundation
**Goal**: A `docker run --runtime=runsc` command starts a gVisor-isolated container on both Linux and macOS (OrbStack), confirmed via `dmesg` or `runsc` boot log.
**Depends on**: Nothing (first phase)
**Requirements**: SAND-01, SAND-02, SAND-03, SAND-04, SAND-05
**Success Criteria** (what must be TRUE):
  1. `docker run --runtime=runsc hello-world` succeeds on Ubuntu/Debian with the gVisor APT install script
  2. `docker run --runtime=runsc hello-world` succeeds on macOS via OrbStack after volume-bootstrapped runsc install and `~/.orbstack/config/docker.json` update
  3. Container process runs as a non-root user and `id` inside the container confirms this
  4. DNS resolves external hostnames inside the gVisor container (`--dns` flag wired in; `nslookup google.com` succeeds)
  5. `docker info` shows `runsc` in the runtimes list; a `make verify-runtime` target fails visibly if it is missing
**Plans**: TBD

Plans:
- [ ] 01-01: Linux gVisor install script (APT-based, scripted, idempotent; configures daemon.json, reloads Docker)
- [ ] 01-02: macOS OrbStack bootstrap (Alpine volume-install Compose file, writes ~/.orbstack/config/docker.json with systrap runtimeArgs)
- [ ] 01-03: Base sandbox Dockerfile and validation (non-root user, --dns flag, verify-runtime Makefile target, smoke-test script)

**Parallelization note:** 01-01 (Linux) and 01-02 (macOS) can be developed in parallel; 01-03 depends on both.

### Phase 2: Proxy Interception Core
**Goal**: All HTTP/HTTPS traffic from the gVisor container flows through mitmproxy on the host, TLS is decrypted correctly, every major HTTP client library trusts the injected CA cert, and streaming LLM responses are not buffered.
**Depends on**: Phase 1
**Requirements**: PROX-01, PROX-02, PROX-03, PROX-04, PROX-05, PROX-06
**Success Criteria** (what must be TRUE):
  1. `mitmdump --mode regular -p 8080` running on the host logs intercepted HTTPS requests made from inside the gVisor container
  2. `curl`, `python -c "import requests; requests.get(...)"`, `node -e "require('https')..."`, `httpx`, and `aiohttp` calls from inside the container all succeed and appear in mitmproxy logs (CA cert trusted by each library)
  3. A streaming SSE response from the Anthropic API (or a local mock) streams tokens to the agent in real time — no buffering delay before the first token
  4. An SSH connection or raw TCP connection from inside the container reaches its destination without being intercepted or broken
  5. `host.docker.internal:8080` resolves correctly from inside a `--runtime=runsc` container on OrbStack (smoke-test confirmed)
**Plans**: TBD

Plans:
- [ ] 02-01: mitmproxy host setup and startup script (--mode regular, port 8080, confdir persisted; macOS and Linux variants)
- [ ] 02-02: CA cert injection into container image (update-ca-certificates + REQUESTS_CA_BUNDLE, NODE_EXTRA_CA_CERTS, SSL_CERT_FILE env vars baked into Dockerfile)
- [ ] 02-03: Proxy env var wiring and streaming fix (HTTP_PROXY/HTTPS_PROXY in container; flow.response.stream=True in responseheaders hook; per-library trust verification script)

**Parallelization note:** 02-01 (host side) and 02-02 (container image side) can be developed in parallel; 02-03 wires them together and must follow both.

**UI hint**: no

### Phase 3: URL Filtering + Operator Prompt
**Goal**: The mitmproxy addon enforces a YAML/JSON whitelist — whitelisted requests pass silently, non-whitelisted requests block and present an interactive terminal prompt offering Allow Once, Allow Always, and Deny, each with correct semantics.
**Depends on**: Phase 2
**Requirements**: FILT-01, FILT-02, FILT-03, FILT-04, FILT-05, FILT-06, FILT-07, FILT-08
**Success Criteria** (what must be TRUE):
  1. A request to a domain listed in the YAML/JSON whitelist completes without any operator interaction and appears in mitmproxy logs as allowed
  2. A request to an unlisted domain blocks (the agent hangs) until the operator responds at the terminal prompt
  3. The prompt displays the full request URL and the calling process name (or "unknown" if unavailable)
  4. Choosing "Allow Once" lets the request through; a second identical request from the same agent session triggers the prompt again (URL not added to whitelist)
  5. Choosing "Allow Always" adds the domain to the in-memory whitelist; subsequent requests to that domain pass silently for the rest of the session
  6. Choosing "Deny" returns a clean HTTP 403 to the agent process immediately; the agent does not hang
**Plans**: TBD

Plans:
- [ ] 03-01: Whitelist loader (YAML/JSON parser, domain and URL pattern matching, hot-reload support)
- [ ] 03-02: Flow intercept logic (flow.intercept() + asyncio queue for pending requests; allow/deny resume path; 403 response on deny)
- [ ] 03-03: Operator terminal prompt (stdin-based interactive prompt in mitmdump output; displays URL + process placeholder; Allow Once / Allow Always / Deny choices with correct semantics)

**Parallelization note:** 03-01 (whitelist loader) and 03-03 (prompt UI skeleton) can be developed in parallel; 03-02 integrates both.

**UI hint**: yes

### Phase 4: Process Identification
**Goal**: The operator prompt shows the name of the process inside the container that originated each intercepted request, sourced from /proc/net/tcp inode lookup with PID 1 comm fallback for gVisor containers where inode cross-reference is unreliable.
**Depends on**: Phase 3
**Requirements**: PROC-01, PROC-02, PROC-03
**Success Criteria** (what must be TRUE):
  1. When `curl` makes a request from inside the container, the operator prompt displays "curl" (or the correct process comm name) next to the URL
  2. When the /proc/net/tcp inode lookup returns no result (expected in some gVisor configurations), the prompt falls back to the PID 1 comm name without crashing
  3. When process resolution fails entirely, the prompt shows "unknown" and the request proceeds to the normal allow/deny flow — mitmproxy does not crash or stall
**Plans**: TBD

Plans:
- [ ] 04-01: /proc/net/tcp inode lookup implementation (source port -> inode -> PID -> comm chain; includes gVisor self-test to confirm inode cross-reference works in the target environment)
- [ ] 04-02: PID 1 fallback and error handling (reads /proc/1/comm when inode lookup returns nothing; FALLBACK_PROCESS_NAME env var override; "unknown" sentinel on all remaining failures)

**Parallelization note:** 04-01 and 04-02 are sequential (fallback depends on primary path result).

### Phase 5: Agent Entry Points + Documentation
**Goal**: Claude Code, OpenCode, and generic SDK-based agents can be launched inside the sandbox with a single command, a default whitelist covers standard AI tooling endpoints, and complete platform guides plus architecture documentation ship with the project.
**Depends on**: Phase 4
**Requirements**: AGNT-01, AGNT-02, AGNT-03, AGNT-04, PLAT-01, PLAT-02, DOCS-01, DOCS-02, DOCS-03, DOCS-04
**Success Criteria** (what must be TRUE):
  1. Running `make run-claude-code` (or equivalent) starts a gVisor container with proxy env vars, CA cert, and all required env vars pre-configured, and Claude Code connects to the Anthropic API through mitmproxy
  2. Running `make run-opencode` starts OpenCode inside the sandbox under the same proxy setup
  3. The default whitelist ships with entries covering `api.anthropic.com`, `api.openai.com`, `registry.npmjs.org`, `pypi.org`, and `github.com` so agents can work without prompts for standard tooling
  4. A developer on Ubuntu/Debian can follow the Linux setup guide from zero to a running sandboxed agent without consulting any other resource
  5. A developer on macOS with OrbStack can follow the macOS setup guide from zero to a running sandboxed agent without consulting any other resource
  6. The architecture overview, whitelist config reference, prompt semantics guide, and troubleshooting guide are present and accurate
**Plans**: TBD

Plans:
- [ ] 05-01: Agent launch scripts (Claude Code and OpenCode Dockerfiles/entrypoints with proxy env vars; generic SDK agent documented env var list; AGNT-01, AGNT-02, AGNT-03)
- [ ] 05-02: Default whitelist (whitelist.yaml with Anthropic, OpenAI, npm, PyPI, GitHub entries; AGNT-04)
- [ ] 05-03: Platform setup guides (Linux guide: gVisor APT install + mitmproxy on host; macOS guide: OrbStack + volume bootstrap + mitmproxy on macOS host; PLAT-01, PLAT-02)
- [ ] 05-04: Architecture and reference documentation (DOCS-01 architecture overview, DOCS-02 whitelist config reference, DOCS-03 prompt semantics, DOCS-04 troubleshooting guide)

**Parallelization note:** 05-01 (launch scripts), 05-02 (default whitelist), and 05-03/05-04 (docs) are all independent and can be developed in parallel.

## Progress

**Execution Order:**
Phases execute in numeric order: 1 -> 2 -> 3 -> 4 -> 5

| Phase | Plans Complete | Status | Completed |
|-------|----------------|--------|-----------|
| 1. Sandbox Foundation | 0/3 | Complete    | 2026-03-27 |
| 2. Proxy Interception Core | 0/3 | Not started | - |
| 3. URL Filtering + Operator Prompt | 0/3 | Not started | - |
| 4. Process Identification | 0/2 | Not started | - |
| 5. Agent Entry Points + Documentation | 0/4 | Not started | - |
