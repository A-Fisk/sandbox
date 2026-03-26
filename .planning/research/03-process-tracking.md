# Process Tracking: Identifying the Process Behind an HTTP Request in a Linux Container

**Research date:** 2026-03-26
**Confidence:** MEDIUM — core Linux mechanics are well-documented (HIGH); gVisor-specific behaviour has limited public test data (LOW/MEDIUM)

---

## Overview

When mitmproxy intercepts an outbound HTTP/HTTPS request, the only information it has about the originator is the TCP connection's source IP and source port. Everything else — process name, PID, command line — must be looked up from the OS side using that source port as the key. This document covers how to do that lookup, what permissions it needs, and where it breaks down inside a gVisor container.

---

## 1. How mitmproxy Exposes the Client Source Port

### The `flow.client_conn.peername` attribute

Every intercepted flow carries a `client_conn` object of type `mitmproxy.connection.Client`. It has two address tuples:

| Attribute | Type | Meaning |
|-----------|------|---------|
| `flow.client_conn.peername` | `(str, int)` | Client's IP and **source port** — the remote end as seen by the proxy |
| `flow.client_conn.sockname` | `(str, int)` | Local IP and port where mitmproxy received the connection |

`peername` is always set when the addon's `request()` hook fires. It is the standard POSIX `getpeername()` result on the accepted socket.

```python
from mitmproxy import http

class ProcessTracker:
    def request(self, flow: http.HTTPFlow) -> None:
        client_ip, client_port = flow.client_conn.peername
        # client_port is the ephemeral TCP source port of the process
        # that originated this connection.
        print(f"Source {client_ip}:{client_port}  →  {flow.request.pretty_url}")
```

`peername` will be `None` only in the unlikely case the addon hook fires before the TCP handshake completes, which does not happen for `request()`. If you are writing a `tcp_start` or `udp_start` hook the attribute may briefly be unset.

**Source:** [mitmproxy connection API docs](https://docs.mitmproxy.org/stable/api/mitmproxy/connection.html)

### Local capture mode (alternative — not /proc based)

mitmproxy 10+ ships a `--mode local` (eBPF-based) capture mode on Linux that hooks sockets at creation time and can expose `pid` and `process_name` directly via `mitmproxy_rs`'s stream `get_extra_info()`. This is the cleanest approach when available, but it requires:

- Linux kernel 6.8+ (Ubuntu 24.04 or equivalent)
- A privileged subprocess to load the BPF program
- The eBPF redirector to be running (not just iptables transparent proxy)

Inside a gVisor container neither condition is reliably met (see Section 6). For a traditional transparent-proxy or explicit-proxy setup the `peername` + `/proc` approach is the only option.

---

## 2. Mapping Source Port → PID via `/proc/net/tcp`

### How the lookup works

The kernel exposes all open TCP sockets in `/proc/net/tcp` (IPv4) and `/proc/net/tcp6` (IPv6). Each row contains the local address:port in hex and an **inode** number. Separately, every open file descriptor of every process is a symlink in `/proc/<pid>/fd/<fd>` that reads `socket:[<inode>]`. Matching the inode from the network file to a symlink in a process's fd directory gives you the PID.

```
/proc/net/tcp  →  inode = 123456
/proc/1234/fd/7  →  symlink target "socket:[123456]"  →  PID 1234
```

### `/proc/net/tcp` format

Each line (after the header) has space-separated fields. The relevant ones:

```
sl  local_address          rem_address    st  ...  inode
0:  0100007F:1F40          00000000:0000  0A  ...  123456
```

Field positions (0-indexed after stripping leading whitespace):

| Index | Name | Notes |
|-------|------|-------|
| 1 | `local_address` | `XXXXXXXX:XXXX` — hex IP (little-endian bytes) and hex port |
| 2 | `rem_address` | same format |
| 3 | `st` | state: `01` = ESTABLISHED, `0A` = LISTEN |
| 9 | `inode` | decimal inode of the socket |

### Decoding the address

IPv4 addresses are stored as a 32-bit little-endian hex word. Port is a 16-bit big-endian hex word. Example: `0100007F:1F40` → IP `127.0.0.1`, port `8000`.

IPv6 addresses in `/proc/net/tcp6` are stored as four 32-bit little-endian words (128 bits total). Each 32-bit chunk must be byte-swapped before assembly.

---

## 3. Complete Python Implementation

### Core lookup function (drop into any mitmproxy addon)

```python
import os
import re
import socket
import struct
import subprocess
from typing import Optional

# ---------------------------------------------------------------------------
# /proc/net/tcp parser
# ---------------------------------------------------------------------------

def _hex_to_ipv4(hex_addr: str) -> str:
    """Convert little-endian 8-char hex string to dotted-decimal IPv4."""
    packed = bytes.fromhex(hex_addr)   # 4 bytes, little-endian
    return socket.inet_ntop(socket.AF_INET, packed[::-1])


def _hex_to_ipv6(hex_addr: str) -> str:
    """Convert little-endian 32-char hex string to IPv6 address."""
    # Four 32-bit LE words; each word must be byte-swapped
    words = [hex_addr[i:i+8] for i in range(0, 32, 8)]
    swapped = b"".join(bytes.fromhex(w)[::-1] for w in words)
    return socket.inet_ntop(socket.AF_INET6, swapped)


def _parse_proc_net_tcp(path: str) -> dict[int, int]:
    """
    Parse /proc/net/tcp or /proc/net/tcp6.
    Returns {source_port: inode} for ESTABLISHED connections (state 01).
    """
    port_to_inode: dict[int, int] = {}
    try:
        with open(path, "r") as f:
            for line in f.readlines()[1:]:   # skip header row
                parts = line.split()
                if len(parts) < 10:
                    continue
                state = parts[3]
                if state != "01":            # only ESTABLISHED
                    continue
                local_addr = parts[1]
                _, hex_port = local_addr.split(":")
                port = int(hex_port, 16)
                inode = int(parts[9])
                port_to_inode[port] = inode
    except (FileNotFoundError, PermissionError):
        pass
    return port_to_inode


def _build_inode_to_pid() -> dict[int, int]:
    """
    Walk /proc/<pid>/fd/* and build {inode: pid}.
    Skips entries we cannot read (other users, race conditions).
    """
    inode_to_pid: dict[int, int] = {}
    proc = "/proc"
    try:
        for entry in os.scandir(proc):
            if not entry.name.isdigit():
                continue
            pid = int(entry.name)
            fd_dir = f"/proc/{pid}/fd"
            try:
                for fd_entry in os.scandir(fd_dir):
                    try:
                        target = os.readlink(fd_entry.path)
                        # symlink looks like "socket:[123456]"
                        if target.startswith("socket:["):
                            inode = int(target[8:-1])
                            inode_to_pid[inode] = pid
                    except (OSError, ValueError):
                        pass
            except (PermissionError, FileNotFoundError):
                pass
    except FileNotFoundError:
        pass
    return inode_to_pid


def get_pid_for_port(port: int) -> Optional[int]:
    """
    Given a TCP source port, return the PID that owns the socket,
    or None if it cannot be determined.
    """
    # Build inode map first (expensive; cache externally if called frequently)
    inode_to_pid = _build_inode_to_pid()

    # Check IPv4 then IPv6
    for path in ("/proc/net/tcp", "/proc/net/tcp6"):
        port_to_inode = _parse_proc_net_tcp(path)
        inode = port_to_inode.get(port)
        if inode and inode in inode_to_pid:
            return inode_to_pid[inode]

    return None


# ---------------------------------------------------------------------------
# Process name helpers
# ---------------------------------------------------------------------------

def get_comm(pid: int) -> str:
    """
    Read /proc/<pid>/comm — the short name (≤15 chars, no args).
    Fast and always available for processes we own.
    """
    try:
        with open(f"/proc/{pid}/comm", "r") as f:
            return f.read().strip()
    except (FileNotFoundError, PermissionError):
        return ""


def get_cmdline(pid: int) -> str:
    """
    Read /proc/<pid>/cmdline — full argv joined by spaces.
    Returns empty string if unreadable.
    """
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            raw = f.read()
        # Arguments are NUL-separated; trailing NUL is common
        return raw.replace(b"\x00", b" ").decode("utf-8", errors="replace").strip()
    except (FileNotFoundError, PermissionError):
        return ""


# ---------------------------------------------------------------------------
# mitmproxy addon
# ---------------------------------------------------------------------------

from mitmproxy import http


class ProcessTrackerAddon:
    """
    Mitmproxy addon that logs the originating process for every HTTP/S request.
    Works in explicit-proxy and transparent-proxy modes.
    Does NOT require mitmproxy local-capture mode.
    """

    def request(self, flow: http.HTTPFlow) -> None:
        if flow.client_conn.peername is None:
            return

        _, src_port = flow.client_conn.peername
        pid = get_pid_for_port(src_port)

        if pid is not None:
            comm = get_comm(pid)
            cmdline = get_cmdline(pid)
            flow.metadata["origin_pid"] = pid
            flow.metadata["origin_comm"] = comm
            flow.metadata["origin_cmdline"] = cmdline
            print(f"[process-tracker] {comm} (pid={pid})  →  {flow.request.pretty_url}")
        else:
            print(f"[process-tracker] unknown process (port={src_port})  →  {flow.request.pretty_url}")


addons = [ProcessTrackerAddon()]
```

### Performance note

`_build_inode_to_pid()` walks every `/proc/<pid>/fd/` entry on each call. On a container with tens of processes this is fast (< 1 ms), but on a full system with thousands of processes you should cache the result or rebuild it only when a lookup misses.

---

## 4. Shell Commands for Manual Verification

### Using `ss -tnp`

```bash
# Show all established TCP connections with process info
ss -tnp

# Filter to a specific source port (e.g. 54321)
ss -tnp 'sport = :54321'

# Extended output — adds uid and inode
ss -tnpe 'sport = :54321'
```

Example output of `ss -tnp`:

```
State  Recv-Q Send-Q  Local Address:Port   Peer Address:Port   Process
ESTAB  0      0       127.0.0.1:54321      93.184.216.34:443   users:(("curl",pid=4321,fd=5))
```

The `users:(("curl",pid=4321,fd=5))` column is the process info. `pid` is what we need.

**Note:** `ss -p` only shows process info for sockets owned by the running user unless the caller is root or has `CAP_SYS_PTRACE`. If process info is blank (`users:()`) you need elevated permissions.

### Using `/proc/net/tcp` directly (no tools needed)

```bash
# Decode a specific line: find the entry with source port 54321 (= 0xD431)
grep 'D431' /proc/net/tcp

# Output example:
# 1:  00000000:D431  5DD8B85D:01BB  01  00000000:00000000  ...  0  0  123456  ...
#                                                                           ^inode

# Now find which PID has a socket fd pointing to inode 123456:
grep -rl 'socket:\[123456\]' /proc/*/fd 2>/dev/null
# Output: /proc/4321/fd/5
```

---

## 5. Linux Capabilities Required

### Reading `/proc/net/tcp` and `/proc/net/tcp6`

These files are **world-readable** on standard Linux. No capabilities needed. Any user can read them.

```
$ ls -la /proc/net/tcp
-r--r--r-- 1 root root 0 ...  /proc/net/tcp
```

### Reading `/proc/<pid>/fd/*` for your own processes

No capabilities needed. Processes can always inspect their own `/proc/self/fd/`.

### Reading `/proc/<other-pid>/fd/*` for processes owned by other users

This is where privilege is required. The `/proc/<pid>/fd/` directory has mode `0500` and is owned by the UID of the process:

```
dr-x------ 2 www-data www-data 0  /proc/1234/fd/
```

A process running as a different UID cannot `readlink` the symlinks inside. Options:

| Approach | What it grants | Notes |
|----------|---------------|-------|
| Run as `root` | Full access to all `/proc/<pid>/fd/` | Simplest; acceptable inside a container |
| `CAP_SYS_PTRACE` | Read `/proc/<pid>/fd/` and `/proc/<pid>/exe`, etc. for other processes | Narrower than full root; add to the container's capability set |
| Same UID as the monitored process | Can read that process's fd dir | Fine if mitmproxy and the app run as the same user |
| `CAP_DAC_READ_SEARCH` | Bypass file permission checks | Overly broad; not recommended |

**Inside a container running as root (uid 0):** All lookups work without any extra capabilities. This is the most common deployment scenario for a mitmproxy sidecar.

**Inside a container running as a non-root UID different from the monitored app's UID:** You must add `CAP_SYS_PTRACE` to the container's capability set:

```yaml
# docker-compose or Kubernetes securityContext
securityContext:
  capabilities:
    add: ["SYS_PTRACE"]
```

`CAP_NET_ADMIN` is not needed for this lookup. It is needed for raw socket operations and network configuration, not for reading `/proc`.

---

## 6. WARNING: gVisor (runsc) Compatibility

> **gVisor breaks the standard /proc-based process-tracking approach in important ways. Read this section before deploying.**

### What gVisor is

gVisor intercepts all syscalls and reimplements the Linux kernel interface in a Go user-space process called the **Sentry**. From inside the sandbox `/proc` is served by the Sentry's own VFS implementation, not the host kernel. The Sentry maintains its own PID namespace and its own socket/inode tables.

### What works

| Feature | Status | Notes |
|---------|--------|-------|
| `/proc/net/tcp` readable | Works | Sentry implements it; reflects the sandbox's network view |
| `/proc/net/tcp6` readable | Works | Implemented via PR #865 / PR #955 |
| `/proc/<pid>/comm` | Works | Sentry serves these via its internal process table |
| `/proc/<pid>/cmdline` | Works | Same |
| `/proc/<pid>/fd/<n>` symlinks | Uncertain — see below | |
| `ss -tnp` process column | Likely empty or broken | See below |

### The inode-to-PID problem in gVisor

The standard `/proc/<pid>/fd/<n>` → `socket:[inode]` symlink approach relies on the kernel maintaining a shared inode namespace between the network socket table and the VFS fd symlinks. gVisor reimplements both, but the public test suite (`gvisor/test/syscalls/linux/proc_net.cc`) tests `/proc/net/tcp` format but does not explicitly test the inode cross-reference against `/proc/<pid>/fd`. Several conditions can cause the inode values to be zero or inconsistent:

- **Hostinet mode** (`--network=host`): gVisor passes sockets through to the host kernel. In this mode the Sentry may assign its own internal inodes that do not match what is written to `/proc/net/tcp`.
- **Netstack mode** (default): The Sentry's netstack generates inodes internally. These *should* be consistent with the fd symlinks it serves, but this has not been confirmed in production use cases with third-party tooling.
- **Known past bug:** gVisor issue #639 documented a crash in hostinet mode when accessing `/proc/net/tcp` due to mismatched return types from `GetSockName`/`GetPeerName`. Fixed, but illustrates that this subsystem has had correctness gaps.

**Empirical test to run before relying on this approach in gVisor:**

```bash
# Inside your gVisor container
python3 - <<'EOF'
import os, socket

# Create a test connection and record its source port
s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
s.connect(("8.8.8.8", 80))
src_port = s.getsockname()[1]
print(f"Source port: {src_port}")

# Read /proc/net/tcp and find the inode for this port
hex_port = format(src_port, "04X")
with open("/proc/net/tcp") as f:
    for line in f:
        if f":{hex_port}" in line.split()[1]:
            inode = line.split()[9]
            print(f"Inode from /proc/net/tcp: {inode}")
            break

# Check /proc/self/fd for a matching socket symlink
for fd in os.listdir("/proc/self/fd"):
    try:
        target = os.readlink(f"/proc/self/fd/{fd}")
        if f"socket:[{inode}]" in target:
            print(f"MATCH: fd={fd} → {target}")
            break
    except OSError:
        pass
else:
    print("FAIL: no matching socket symlink found in /proc/self/fd")

s.close()
EOF
```

If the test prints "FAIL", the inode-based lookup does not work in your gVisor environment and you need the alternative approach below.

### `ss -tnp` in gVisor

`ss` uses `netlink` (`NETLINK_SOCK_DIAG`) under the hood, which gVisor has partial support for. Even where `ss` can list connections, the `-p` (process) flag relies on the same `/proc/<pid>/fd` inode cross-reference. Expect the process column to be **empty** inside a gVisor container, i.e., output like:

```
State  Recv-Q Send-Q  Local Address:Port   Peer Address:Port   Process
ESTAB  0      0       127.0.0.1:54321      93.184.216.34:443
```

No `users:(...)` column. This is not a definitive data point — test in your specific gVisor version.

---

## 7. Alternative Approaches When `/proc`-Based Lookup Fails

### 7a. Sole process in the container (most common case)

If the container runs exactly one application process, every intercepted connection *is* from that process. No lookup is needed; derive the process name from the container's environment:

```python
import os

class ProcessTrackerAddon:
    def __init__(self):
        # Read at startup; stable for the lifetime of the container
        self._comm = open("/proc/1/comm").read().strip()  # PID 1 = container's init process
        self._cmdline = open("/proc/1/cmdline", "rb").read().replace(b"\x00", b" ").decode().strip()

    def request(self, flow: http.HTTPFlow) -> None:
        flow.metadata["origin_comm"] = self._comm
        flow.metadata["origin_cmdline"] = self._cmdline
```

### 7b. Use `SO_PEERCRED` or `UNIX_CRED` on the proxy socket (not applicable for TCP)

Only works for Unix-domain sockets. Not usable here since the connection from application to mitmproxy is a TCP loopback socket.

### 7c. Use container-level metadata from the environment

Inject the application's name as an environment variable at container start:

```bash
docker run -e APP_NAME=myapp ...
```

Then in the addon:

```python
import os
APP_NAME = os.environ.get("APP_NAME", "unknown")
```

### 7d. Parse `/proc/<pid>/net/tcp` (per-process network namespace view)

When PIDs are known (e.g. only two processes: mitmproxy and the app), use the app's PID's own network namespace view:

```bash
# Replace 42 with the app's PID
cat /proc/42/net/tcp
```

This is functionally identical to `/proc/net/tcp` unless network namespaces differ. In a normal single-container setup there is only one network namespace.

### 7e. eBPF-based tracing (if privileged)

If the container has `CAP_BPF` and `CAP_NET_ADMIN` and runs on a kernel that supports it, a BPF program attached to `BPF_PROG_TYPE_CGROUP_SOCK_ADDR` or `BPF_PROG_TYPE_SOCK_OPS` can record `(pid, source_port)` tuples into a BPF map readable from user-space. This is essentially what mitmproxy's own `--mode local` does. However, gVisor intercepts all BPF syscalls and its support is limited.

---

## 8. Putting It All Together: Recommended Addon

The following addon handles both the happy path (working `/proc` lookup) and the gVisor fallback (single-process container):

```python
"""
process_tracker.py — mitmproxy addon

Usage:
    mitmproxy -s process_tracker.py
    mitmproxy -s process_tracker.py --mode transparent

Environment variables:
    FALLBACK_PROCESS_NAME   Used when /proc lookup is unavailable (gVisor)
"""

import os
import socket
import logging
from typing import Optional
from mitmproxy import http

log = logging.getLogger(__name__)


# ── /proc helpers ─────────────────────────────────────────────────────────────

def _build_inode_to_pid() -> dict[int, int]:
    result: dict[int, int] = {}
    try:
        for entry in os.scandir("/proc"):
            if not entry.name.isdigit():
                continue
            pid = int(entry.name)
            try:
                for fd_entry in os.scandir(f"/proc/{pid}/fd"):
                    try:
                        target = os.readlink(fd_entry.path)
                        if target.startswith("socket:["):
                            inode = int(target[8:-1])
                            result[inode] = pid
                    except (OSError, ValueError):
                        pass
            except (PermissionError, FileNotFoundError):
                pass
    except FileNotFoundError:
        pass
    return result


def _port_to_inode(port: int) -> Optional[int]:
    hex_port = format(port, "04X")
    for path in ("/proc/net/tcp", "/proc/net/tcp6"):
        try:
            with open(path, "r") as f:
                for line in f.readlines()[1:]:
                    parts = line.split()
                    if len(parts) < 10:
                        continue
                    if parts[3] != "01":   # ESTABLISHED only
                        continue
                    local_part = parts[1]
                    if local_part.split(":")[1].upper() == hex_port:
                        return int(parts[9])
        except (FileNotFoundError, PermissionError):
            pass
    return None


def get_pid_for_source_port(port: int) -> Optional[int]:
    inode = _port_to_inode(port)
    if inode is None:
        return None
    inode_to_pid = _build_inode_to_pid()
    return inode_to_pid.get(inode)


def read_comm(pid: int) -> str:
    try:
        with open(f"/proc/{pid}/comm") as f:
            return f.read().strip()
    except OSError:
        return ""


def read_cmdline(pid: int) -> str:
    try:
        with open(f"/proc/{pid}/cmdline", "rb") as f:
            return f.read().replace(b"\x00", b" ").decode("utf-8", errors="replace").strip()
    except OSError:
        return ""


# ── Fallback: single-process container ────────────────────────────────────────

def _detect_single_process_name() -> str:
    """
    If the container runs only one real process, read its name from PID 1.
    Returns empty string if multiple processes exist.
    """
    env_override = os.environ.get("FALLBACK_PROCESS_NAME", "")
    if env_override:
        return env_override

    try:
        pids = [e.name for e in os.scandir("/proc") if e.name.isdigit()]
        # Typical container: [1, mitmproxy_pid, maybe a few kernel threads]
        # Heuristic: if <= 3 user processes, assume single-app container
        user_pids = []
        for p in pids:
            try:
                with open(f"/proc/{p}/status") as f:
                    for line in f:
                        if line.startswith("PPid:"):
                            user_pids.append(p)
                            break
            except OSError:
                pass
        if len(user_pids) <= 3:
            return read_comm(1)
    except Exception:
        pass

    return ""


# ── Addon ──────────────────────────────────────────────────────────────────────

class ProcessTrackerAddon:
    def __init__(self) -> None:
        self._fallback_name = _detect_single_process_name()
        if self._fallback_name:
            log.info(f"process-tracker: fallback mode, assuming all traffic from '{self._fallback_name}'")

    def request(self, flow: http.HTTPFlow) -> None:
        if flow.client_conn.peername is None:
            return

        _, src_port = flow.client_conn.peername

        pid = get_pid_for_source_port(src_port)

        if pid is not None:
            comm = read_comm(pid)
            cmdline = read_cmdline(pid)
        elif self._fallback_name:
            pid = None
            comm = self._fallback_name
            cmdline = ""
        else:
            pid = None
            comm = "unknown"
            cmdline = ""

        flow.metadata["origin_pid"] = pid
        flow.metadata["origin_comm"] = comm
        flow.metadata["origin_cmdline"] = cmdline

        log.info(
            f"[process-tracker] {comm}"
            + (f" (pid={pid})" if pid else "")
            + f"  port={src_port}  url={flow.request.pretty_url}"
        )


addons = [ProcessTrackerAddon()]
```

---

## 9. Quick Reference: Shell Diagnostic Commands

```bash
# --- Verify /proc/net/tcp is readable ---
cat /proc/net/tcp | head -5

# --- Find entry for a source port (decimal → hex first) ---
python3 -c "print(hex(54321).upper().lstrip('0X'))"
# Output: D431
grep ':D431' /proc/net/tcp

# --- Find which PID owns an inode (replace 123456) ---
grep -rl 'socket:\[123456\]' /proc/*/fd 2>/dev/null

# --- ss: show established TCP with process info ---
ss -tnp

# --- ss: filter to specific source port ---
ss -tnp 'sport = :54321'

# --- Read process name for a PID ---
cat /proc/4321/comm
cat /proc/4321/cmdline | tr '\0' ' '

# --- Check capabilities of the current process ---
cat /proc/self/status | grep Cap
# Decode: capsh --decode=0000000000003000
```

---

## 10. Decision Matrix

```
Are you running inside gVisor (runsc)?
├── NO (standard runc/containerd)
│   ├── Is mitmproxy running as root or same UID as monitored process?
│   │   ├── YES → Use /proc/net/tcp + /proc/<pid>/fd inode lookup (Section 3)
│   │   └── NO  → Add CAP_SYS_PTRACE or run as root (Section 5)
│   └── Does your kernel support eBPF and mitmproxy local-capture mode?
│       └── YES + kernel 6.8+ → Consider --mode local for native PID in flow
│
└── YES (gVisor)
    ├── Run the gVisor self-test (Section 6) first
    ├── If inode lookup works → Use /proc approach (same as above)
    └── If inode lookup fails
        ├── Single process in container? → Fallback: read PID 1 name (Section 7a)
        └── Multiple processes?
            └── Set FALLBACK_PROCESS_NAME env var or use container metadata (Section 7c)
```

---

## 11. Confidence Assessment

| Area | Confidence | Basis |
|------|-----------|-------|
| `flow.client_conn.peername` API | HIGH | Official mitmproxy docs, stable API |
| `/proc/net/tcp` format | HIGH | Kernel docs, multiple verified implementations |
| `/proc/<pid>/fd` inode → PID mapping | HIGH | Well-documented Linux mechanism; used by `ss`, `netstat`, `lsof` |
| Permissions (world-readable `/proc/net/tcp`) | HIGH | Kernel docs, observed behaviour |
| `CAP_SYS_PTRACE` requirement for cross-UID fd access | HIGH | Linux capabilities manual page |
| gVisor `/proc/net/tcp` availability | MEDIUM | gVisor issue tracker (implemented); no independent confirmation of inode correctness |
| gVisor `/proc/<pid>/fd` inode cross-reference | LOW | No public test evidence either way; requires empirical testing in your environment |
| mitmproxy `--mode local` on Linux (eBPF) | MEDIUM | mitmproxy blog post (Dec 2023); requires kernel 6.8+ |

---

## Sources

- [mitmproxy connection API — peername/sockname](https://docs.mitmproxy.org/stable/api/mitmproxy/connection.html)
- [mitmproxy flow API](https://docs.mitmproxy.org/stable/api/mitmproxy/flow.html)
- [mitmproxy event hooks](https://docs.mitmproxy.org/stable/api/events.html)
- [mitmproxy local capture on Linux (eBPF)](https://www.mitmproxy.org/posts/local-capture/linux/)
- [kernel.org — /proc/net/tcp format](https://www.kernel.org/doc/Documentation/networking/proc_net_tcp.txt)
- [gVisor /proc/net/tcp6 support issue #829](https://github.com/google/gvisor/issues/829)
- [gVisor architecture — the Sentry](https://gvisor.dev/docs/architecture_guide/intro/)
- [gVisor networking modes](https://gvisor.dev/docs/user_guide/networking/)
- [Linux capabilities manual page](https://man7.org/linux/man-pages/man7/capabilities.7.html)
- [proc_pid_fd manual page](https://man7.org/linux/man-pages/man5/proc_pid_fd.5.html)
- [ss(8) manual page](https://man7.org/linux/man-pages/man8/ss.8.html)
- [Replacing netstat with Python — matt.sh/netmatt](https://matt.sh/netmatt)
- [netstat without netstat — staaldraad.github.io](https://staaldraad.github.io/2017/12/20/netstat-without-netstat/)
