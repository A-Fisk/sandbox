# Project State

## Project Reference

See: .planning/PROJECT.md (updated 2026-03-26)

**Core value:** An agent that can't exfiltrate data or hit arbitrary endpoints is safe to run on production codebases — the URL review prompt is the critical control point that makes this trustworthy.
**Current focus:** Phase 1 - Sandbox Foundation

## Current Position

Phase: 1 of 5 (Sandbox Foundation)
Plan: 0 of 3 in current phase
Status: Ready to plan
Last activity: 2026-03-26 — Roadmap created

Progress: [░░░░░░░░░░] 0%

## Performance Metrics

**Velocity:**
- Total plans completed: 0
- Average duration: -
- Total execution time: 0 hours

**By Phase:**

| Phase | Plans | Total | Avg/Plan |
|-------|-------|-------|----------|
| - | - | - | - |

**Recent Trend:**
- Last 5 plans: -
- Trend: -

*Updated after each plan completion*

## Accumulated Context

### Decisions

Decisions are logged in PROJECT.md Key Decisions table.
Recent decisions affecting current work:

- Architecture: mitmproxy runs on HOST in explicit proxy mode (--mode regular); no iptables inside gVisor
- macOS: OrbStack + runsc via Docker volume bootstrap; daemon.json at ~/.orbstack/config/docker.json
- gVisor platform: systrap only — KVM unavailable in all VM environments (OrbStack, Lima, Docker Desktop)

### Pending Todos

None yet.

### Blockers/Concerns

- Phase 2: Smoke-test `host.docker.internal` DNS resolution from inside a --runtime=runsc container on OrbStack before relying on it
- Phase 4: Run gVisor inode self-test (from research/03-process-tracking.md) in Phase 1 environment — result determines whether Phase 4 implements full /proc lookup or PID 1 fallback only
- Phase 5: Test each specific agent binary (Claude Code, OpenCode) for proxy adherence — bundled runtimes may not honor HTTP_PROXY for all connections

## Session Continuity

Last session: 2026-03-26
Stopped at: Roadmap created, STATE.md initialized — ready to begin Phase 1 planning
Resume file: None
