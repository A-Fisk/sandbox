# Phase 1 Execution Summary: Sandbox Foundation

**Created:** 2026-03-27
**Requirements:** SAND-01, SAND-02, SAND-03, SAND-04, SAND-05
**Plans:** 3 execution plans across 2 waves

## Wave Structure

**Wave 1 (Parallel):**
- `01-01`: Linux gVisor install script (APT-based, idempotent)
- `01-02`: macOS OrbStack bootstrap (Alpine volume installer)

**Wave 2 (Depends on Wave 1):**
- `01-03`: Base sandbox Dockerfile and validation (depends on both 01-01 and 01-02)

## Execution Plans

### 01-01: Linux gVisor Install Script
- **Files:** `scripts/install/linux-gvisor-install.sh`, `Makefile`
- **Key Features:** Idempotent APT installation, daemon.json merge, Docker reload
- **Verification:** `make verify-runtime`, `make install-linux`

### 01-02: macOS OrbStack Bootstrap
- **Files:** `scripts/install/orbstack-runsc.yml`, `scripts/install/validate-orbstack.sh`, `Makefile`
- **Key Features:** Alpine-based volume installer, OrbStack daemon.json merge, restart automation
- **Verification:** `make install-macos`, OrbStack-specific validation

### 01-03: Base Sandbox Dockerfile and Validation
- **Files:** `Dockerfile`, `scripts/smoke-test.sh`, `scripts/README-container.md`, `Makefile`
- **Key Features:** Non-root user (UID 10000), gVisor-compatible DNS, comprehensive testing
- **Verification:** `make smoke-test`, `make test-all`

## Requirements Coverage

| Requirement | Plans | Implementation |
|-------------|-------|----------------|
| SAND-01 | 01-03 | Smoke test validates `docker run --runtime=runsc` with gVisor kernel check |
| SAND-02 | 01-01 | Idempotent Linux APT installer with daemon.json merge |
| SAND-03 | 01-02 | OrbStack volume bootstrap with Docker Compose installer |
| SAND-04 | 01-03 | Non-root user (UID 10000/GID 10001) in base Dockerfile |
| SAND-05 | 01-03 | DNS resolution testing with `--dns 1.1.1.1` flag |

## Critical Implementation Details

### Deep Work Requirements Met
- **read_first**: Every task specifies exact files to read including research and dependencies
- **acceptance_criteria**: All criteria use grep-verifiable patterns, file checks, or command outputs
- **action**: Concrete values provided (UID 10000, specific paths, exact commands) not vague references

### Key Technical Decisions
- **Linux**: APT installation with `systemctl reload docker` (preserves containers)
- **macOS**: Volume-based binary install at `/var/lib/docker/volumes/runsc-runtime-binaries/_data/runsc`
- **JSON Merge**: Python stdlib (always available) for daemon.json updates
- **Platform**: `--platform=systrap` explicitly set (KVM unavailable in VM environments)
- **DNS**: `--dns 1.1.1.1` flag required for gVisor (bypasses 127.0.0.11 limitation)

### Validation Strategy
- **Runtime Check**: `docker info --format` with regex validation
- **Smoke Test**: gVisor kernel detection, non-root user, DNS resolution, tool availability
- **Idempotency**: Safe re-run of all installation scripts
- **Platform Coverage**: Both Linux (APT) and macOS (OrbStack) install paths

## Success Criteria

**Phase Complete When:**
1. `make verify-runtime` passes on both Linux and macOS after installation
2. `make smoke-test` validates gVisor isolation and DNS functionality
3. `docker run --runtime=runsc --dns 1.1.1.1 sandbox-base:latest id` shows UID 10000
4. All installation scripts are idempotent and properly documented

**Handoff to Phase 2:**
- Working gVisor runtime on both platforms
- Base container image with security hardening
- Validation pipeline for regression testing
- Foundation for mitmproxy integration (Phase 2 focus)