# Agent Sandbox

## What This Is

A Docker + gVisor setup for running LLM-based agents (coding agents, task agents, or any LLM workflow) in a hardened, network-filtered sandbox. All outbound HTTP/HTTPS traffic is intercepted by a transparent proxy; whitelisted URLs pass through automatically, and non-whitelisted URLs trigger an interactive CLI prompt where the operator can allow once, allow permanently, or deny the request. Designed for teams deploying agents like Claude Code, OpenCode, or custom SDK-based agents.

## Core Value

An agent that can't exfiltrate data or hit arbitrary endpoints is safe to run on production codebases — the URL review prompt is the critical control point that makes this trustworthy.

## Requirements

### Validated

### Validated

- ✓ Docker container with gVisor (runsc) runtime for kernel-level isolation — Validated in Phase 1: Sandbox Foundation
- ✓ Working setup instructions for Linux (native gVisor) and macOS (via OrbStack) — Validated in Phase 1: Sandbox Foundation

### Active

- [ ] mitmproxy transparent proxy intercepts all HTTP/HTTPS traffic inside the container
- [ ] YAML/JSON whitelist of allowed URLs/domains — whitelisted requests pass through silently
- [ ] Interactive CLI prompt for non-whitelisted requests: shows URL + calling process name, offers Allow Once / Allow Always / Deny
- [ ] "Allow Once" grants a one-time pass — NOT added to the whitelist permanently
- [ ] "Allow Always" adds the URL/domain to the whitelist for future requests
- [ ] Working setup instructions for Linux (native gVisor) and macOS (via OrbStack or Lima VM)
- [ ] Pre-configured launch scripts for Claude Code, OpenCode, and generic agent entry points
- [ ] HTTPS interception with automatic certificate injection into the container trust store
- [ ] Documentation covering architecture, setup, whitelist configuration, and agent usage patterns

### Out of Scope

- Web UI dashboard for request review — interactive CLI prompt covers the team's use case
- Per-agent RBAC / separate whitelists per agent identity — adds complexity, not needed in v1
- Windows support — not a target platform for the team
- Rate limiting or bandwidth controls — network isolation is the goal, not QoS

## Context

- gVisor (runsc) provides a user-space kernel that intercepts syscalls, limiting container escape risk — it's the right tool for sandboxing untrusted agent workloads
- mitmproxy is recommended over iptables rules because it supports HTTPS inspection and has a scriptable Python addon API, making the interactive prompt straightforward to implement
- Process-to-request mapping inside the container: use `ss -tp` at interception time to map the source port of the connection back to a PID, then read `/proc/[pid]/comm` for the process name — works on Linux, requires the container to run with cap_net_admin or appropriate privileges
- macOS: gVisor requires a Linux kernel, so macOS users need OrbStack or Lima as a lightweight VM layer; OrbStack is preferred for developer experience
- Target agents: Claude Code, OpenCode, custom Anthropic/OpenAI SDK agents, and any HTTP-making LLM workflow
- Primary use: teams who want to run agents against real codebases without exposing the host network or risking uncontrolled data egress

## Constraints

- **Runtime**: Must use gVisor (runsc) — this is the sandboxing requirement, not negotiable
- **Proxy**: mitmproxy with Python addon — chosen over iptables for HTTPS inspection capability
- **Platform**: Linux primary, macOS secondary (via VM) — no Windows path
- **Prompt blocking**: Non-whitelisted requests MUST block until operator responds — fire-and-forget logging is not acceptable
- **Allow Once semantics**: One-time pass must not persist to whitelist — this is a deliberate team requirement

## Key Decisions

| Decision | Rationale | Outcome |
|----------|-----------|---------|
| mitmproxy over iptables/nftables | Need HTTPS inspection + scriptable interactive prompt; iptables can't inspect TLS content | — Pending |
| gVisor runtime for container isolation | Syscall interception provides defense-in-depth beyond Docker's default namespace isolation | — Pending |
| Interactive CLI prompt (not web UI) | Simpler to run in terminal-based agent workflows; avoids requiring a browser during agent sessions | — Pending |
| Allow Once ≠ whitelist entry | Team explicitly requires temporary access without polluting the permanent whitelist | — Pending |
| OrbStack recommended for macOS | Better developer experience than Lima, lower overhead than Docker Desktop with VMs | — Pending |

## Evolution

This document evolves at phase transitions and milestone boundaries.

**After each phase transition** (via `/gsd:transition`):
1. Requirements invalidated? → Move to Out of Scope with reason
2. Requirements validated? → Move to Validated with phase reference
3. New requirements emerged? → Add to Active
4. Decisions to log? → Add to Key Decisions
5. "What This Is" still accurate? → Update if drifted

**After each milestone** (via `/gsd:complete-milestone`):
1. Full review of all sections
2. Core Value check — still the right priority?
3. Audit Out of Scope — reasons still valid?
4. Update Context with current state

---
*Last updated: 2026-03-27 after Phase 1 completion*
