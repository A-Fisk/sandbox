---
phase: 2
slug: proxy-interception-core
status: draft
nyquist_compliant: false
wave_0_complete: false
created: 2026-03-27
---

# Phase 2 — Validation Strategy

> Per-phase validation contract for feedback sampling during execution.

---

## Test Infrastructure

| Property | Value |
|----------|-------|
| **Framework** | bash test suite + make targets + Python test scripts |
| **Config file** | Makefile + tests/test-proxy.py |
| **Quick run command** | `make test-proxy-quick` |
| **Full suite command** | `make test-phase2` |
| **Estimated runtime** | ~30 seconds |

---

## Sampling Rate

- **After every task commit:** Run `make test-proxy-quick`
- **After every plan wave:** Run `make test-phase2`
- **Before `/gsd:verify-work`:** Full suite must be green
- **Max feedback latency:** 30 seconds

---

## Per-Task Verification Map

| Task ID | Plan | Wave | Requirement | Test Type | Automated Command | File Exists | Status |
|---------|------|------|-------------|-----------|-------------------|-------------|--------|
| 02-01-01 | 01 | 1 | PROX-01 | integration | `make test-mitmproxy-startup` | ❌ W0 | ⬜ pending |
| 02-01-02 | 01 | 1 | PROX-01 | unit | `make test-host-health-check` | ❌ W0 | ⬜ pending |
| 02-02-01 | 02 | 1 | PROX-03, PROX-04 | integration | `make test-ca-injection` | ❌ W0 | ⬜ pending |
| 02-02-02 | 02 | 1 | PROX-04 | unit | `make test-cert-trust-libs` | ❌ W0 | ⬜ pending |
| 02-03-01 | 03 | 2 | PROX-02, PROX-05 | integration | `make test-proxy-wiring` | ❌ W0 | ⬜ pending |
| 02-03-02 | 03 | 2 | PROX-05, PROX-06 | integration | `make test-streaming` | ❌ W0 | ⬜ pending |

*Status: ⬜ pending · ✅ green · ❌ red · ⚠️ flaky*

---

## Wave 0 Requirements

- [ ] `tests/test-mitmproxy-startup.sh` — verify mitmproxy starts on both Linux and macOS, health checks work
- [ ] `tests/test-host-health-check.sh` — verify host readiness checks before container startup
- [ ] `tests/test-ca-injection.sh` — verify CA cert injection into container trust stores
- [ ] `tests/test-cert-trust-libs.py` — verify Python requests, httpx, aiohttp trust injected cert
- [ ] `tests/test-cert-trust-libs.js` — verify Node.js https module trusts injected cert
- [ ] `tests/test-proxy-wiring.sh` — verify HTTP_PROXY/HTTPS_PROXY env vars work in container
- [ ] `tests/test-streaming.py` — verify SSE/chunked responses stream in real-time
- [ ] `Makefile` — proxy test orchestration targets

---

## Manual-Only Verifications

| Behavior | Requirement | Why Manual | Test Instructions |
|----------|-------------|------------|-------------------|
| Anthropic API streaming | PROX-05 | Requires live API key and real network | 1. Set ANTHROPIC_API_KEY 2. Run container with proxy 3. Call streaming completion 4. Verify tokens arrive in real-time |
| SSH bypass verification | PROX-06 | Interactive connection testing | 1. Run `docker run --runtime=runsc -it sandbox-base ssh user@example.com` 2. Verify SSH connects without proxy interference |

---

## Validation Sign-Off

- [ ] All tasks have `<automated>` verify or Wave 0 dependencies
- [ ] Sampling continuity: no 3 consecutive tasks without automated verify
- [ ] Wave 0 covers all MISSING references
- [ ] No watch-mode flags
- [ ] Feedback latency < 30s
- [ ] `nyquist_compliant: true` set in frontmatter

**Approval:** pending