---
phase: 1
slug: sandbox-foundation
status: draft
nyquist_compliant: false
wave_0_complete: false
created: 2026-03-26
---

# Phase 1 — Validation Strategy

> Per-phase validation contract for feedback sampling during execution.

---

## Test Infrastructure

| Property | Value |
|----------|-------|
| **Framework** | bash test suite + make targets |
| **Config file** | Makefile |
| **Quick run command** | `make test-quick` |
| **Full suite command** | `make test-phase1` |
| **Estimated runtime** | ~15 seconds |

---

## Sampling Rate

- **After every task commit:** Run `make test-quick`
- **After every plan wave:** Run `make test-phase1`
- **Before `/gsd:verify-work`:** Full suite must be green
- **Max feedback latency:** 15 seconds

---

## Per-Task Verification Map

| Task ID | Plan | Wave | Requirement | Test Type | Automated Command | File Exists | Status |
|---------|------|------|-------------|-----------|-------------------|-------------|--------|
| 01-01-01 | 01 | 1 | SAND-01, SAND-02 | integration | `make test-linux-install` | ❌ W0 | ⬜ pending |
| 01-02-01 | 02 | 1 | SAND-01, SAND-03 | integration | `make test-orbstack-install` | ❌ W0 | ⬜ pending |
| 01-03-01 | 03 | 2 | SAND-04, SAND-05 | unit | `make test-dockerfile` | ❌ W0 | ⬜ pending |
| 01-03-02 | 03 | 2 | SAND-01 | integration | `make test-runtime-verify` | ❌ W0 | ⬜ pending |

*Status: ⬜ pending · ✅ green · ❌ red · ⚠️ flaky*

---

## Wave 0 Requirements

- [ ] `tests/test-linux-install.sh` — verify APT install script idempotency and daemon.json merge
- [ ] `tests/test-orbstack-install.sh` — verify volume bootstrap and OrbStack daemon.json update
- [ ] `tests/test-dockerfile.sh` — verify non-root user and DNS flag in base image
- [ ] `tests/test-runtime-verify.sh` — verify `make verify-runtime` detects missing runsc
- [ ] `Makefile` — test orchestration targets

---

## Manual-Only Verifications

| Behavior | Requirement | Why Manual | Test Instructions |
|----------|-------------|------------|-------------------|
| gVisor kernel confirmation | SAND-01 | Requires `dmesg` or runsc boot log | 1. Run `docker run --runtime=runsc ubuntu cat /proc/version` 2. Verify output contains "gVisor" |
| DNS resolution in gVisor | SAND-05 | Network connectivity dependent | 1. Run `docker run --runtime=runsc --dns 1.1.1.1 ubuntu nslookup google.com` 2. Verify successful resolution |

---

## Validation Sign-Off

- [ ] All tasks have `<automated>` verify or Wave 0 dependencies
- [ ] Sampling continuity: no 3 consecutive tasks without automated verify
- [ ] Wave 0 covers all MISSING references
- [ ] No watch-mode flags
- [ ] Feedback latency < 15s
- [ ] `nyquist_compliant: true` set in frontmatter

**Approval:** pending