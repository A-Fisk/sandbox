# mitmproxy HTTPS Interception Research

**Researched:** 2026-03-26
**Confidence:** MEDIUM-HIGH (official docs verified, Docker gotchas confirmed via issue tracker)

---

## 1. Proxy Modes: Choosing the Right One for a Container

mitmproxy offers four modes. The naming is confusing — "transparent" does not mean transparent to the container runtime.

| Mode | How traffic gets routed | Root needed | Docker notes |
|------|------------------------|-------------|--------------|
| `regular` | Client must set `HTTP_PROXY` / `HTTPS_PROXY` env vars | No | Easiest in container — no iptables |
| `transparent` | iptables/nftables NAT redirect | Yes (NET_ADMIN) | Works but needs `--cap-add NET_ADMIN` and iptables available |
| `local` | eBPF intercept same-host process | Yes (sudo for BPF load) | Requires kernel >= 6.8; fails in bridged containers |
| `wireguard` | WireGuard VPN tunnel to mitmproxy | No | Easiest headless option, but requires WireGuard client config on intercepted side |

### Recommendation for "agent process + mitmproxy in same container"

**Use `regular` (explicit proxy) mode first.** Set `HTTP_PROXY=http://127.0.0.1:8080` and `HTTPS_PROXY=http://127.0.0.1:8080` on the agent process. This avoids every iptables/routing complication, requires no extra Linux capabilities, and the CA cert trust story is clean.

If you cannot set env vars on the agent (e.g., it ignores them), fall back to `transparent` mode with the iptables rules in section 5.

### Transparent mode in Docker — the bridge network gotcha

GOTCHA: mitmproxy `--mode transparent` in a Docker bridge-networked container hits "[Errno 99] Cannot assign requested address" when trying to open outbound connections. The kernel refuses because the source IP it needs to bind does not exist in that network namespace. The workarounds are:
- Use `--network host` (removes network isolation)
- Use `regular` (explicit proxy) mode instead
- Use a two-container setup where the mitmproxy container routes traffic from the agent container at the Docker network level

Reference: [GitHub issue #7889](https://github.com/mitmproxy/mitmproxy/issues/7889)

---

## 2. Certificate Management and Trust Chain

### How mitmproxy generates certs

On first launch mitmproxy creates four files in its config directory (default `~/.mitmproxy`, overridable with `--set confdir=/path`):

```
mitmproxy-ca.pem        # CA cert + private key (keep secret)
mitmproxy-ca-cert.pem   # CA cert only (copy to trust stores)
mitmproxy-ca-cert.p12   # PKCS12 format (Windows/Java)
mitmproxy-ca-cert.cer   # DER format (Android)
```

For each intercepted TLS connection mitmproxy dynamically generates a leaf cert signed by this CA, using the SNI hostname. The leaf cert is generated on demand and cached.

To use a pre-provisioned CA (so the cert is stable across container restarts and baked into images at build time):

```bash
# Generate once on the host
mitmproxy --set confdir=/certs   # generates /certs/mitmproxy-ca.pem on first run
# Then mount /certs into the container as a volume
```

### Injecting the CA into the container trust store

#### System trust store (Debian/Ubuntu)
```dockerfile
COPY mitmproxy-ca-cert.pem /usr/local/share/ca-certificates/mitmproxy.crt
RUN apt-get install -y ca-certificates && update-ca-certificates
```

#### System trust store (Alpine)
```dockerfile
COPY mitmproxy-ca-cert.pem /usr/local/share/ca-certificates/mitmproxy.crt
RUN apk add --no-cache ca-certificates && update-ca-certificates
```

This updates `/etc/ssl/certs/ca-certificates.crt` (the bundle used by curl, wget, and OpenSSL-linked binaries by default).

#### Python `requests` / `httpx` (via certifi)

The `requests` library uses its own bundled `certifi` CA store, NOT the system store. Two ways to fix this:

**Option A — Environment variable (preferred, no code change):**
```bash
export REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt
export SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
```

**Option B — Append to certifi bundle at build time:**
```bash
python -c "import certifi; print(certifi.where())"
# e.g. /usr/lib/python3/dist-packages/certifi/cacert.pem
cat mitmproxy-ca-cert.pem >> $(python -c "import certifi; print(certifi.where())")
```

**Option C — At runtime in the agent process:**
```python
import certifi, os
os.environ["REQUESTS_CA_BUNDLE"] = certifi.where()
# then append the mitmproxy cert to the certifi bundle
with open(certifi.where(), "ab") as f:
    with open("/certs/mitmproxy-ca-cert.pem", "rb") as src:
        f.write(src.read())
```

#### curl
```bash
curl --cacert /certs/mitmproxy-ca-cert.pem https://api.openai.com/
# or system-wide via update-ca-certificates (then curl uses /etc/ssl/certs automatically)
```

#### Node.js
```bash
export NODE_EXTRA_CA_CERTS=/certs/mitmproxy-ca-cert.pem
```

GOTCHA: Each library has its own trust anchor. Setting `REQUESTS_CA_BUNDLE` does not affect `aiohttp`, `httpx` (unless it checks the same env var), or any library that calls OpenSSL directly. Test every HTTP client the agent uses.

---

## 3. Writing a Whitelist Addon (Block Until Operator Responds)

### Key flow lifecycle methods

From [`mitmproxy.flow`](https://docs.mitmproxy.org/stable/api/mitmproxy/flow.html):

| Method | Effect |
|--------|--------|
| `flow.intercept()` | Pauses the flow. Processing halts until `resume()` is called. Sets `flow.intercepted = True`. |
| `flow.resume()` | Unpauses. The request proceeds to the server. |
| `flow.kill()` | Terminates the flow immediately. The request is never forwarded. |
| `await flow.wait_for_resume()` | Async — suspends the coroutine until the flow is resumed or killed. Use inside async hooks. |

`flow.kill()` vs returning a 403 response: `kill()` drops the TCP connection (the client sees a connection reset). Setting `flow.response = http.Response.make(403, ...)` returns a proper HTTP error to the client — better UX for an agent.

### Whitelist addon with operator approval queue

```python
# whitelist_addon.py
import asyncio
import re
from mitmproxy import http
from mitmproxy.http import HTTPFlow


# Pre-approved URL patterns (compiled once at load time)
WHITELIST = [
    re.compile(r"https://api\.openai\.com/"),
    re.compile(r"https://api\.anthropic\.com/"),
    re.compile(r"https://.*\.githubusercontent\.com/"),
]

# Pending approval queue: maps flow id -> asyncio.Event
_pending: dict[str, asyncio.Event] = {}
# Operator decisions: flow id -> bool (True=allow, False=deny)
_decisions: dict[str, bool] = {}


def _is_whitelisted(url: str) -> bool:
    return any(p.search(url) for p in WHITELIST)


class WhitelistAddon:
    async def request(self, flow: HTTPFlow) -> None:
        url = flow.request.pretty_url

        if _is_whitelisted(url):
            # Fast path: immediately allow
            return

        # Pause the flow and wait for operator decision
        flow.intercept()
        event = asyncio.Event()
        _pending[flow.id] = event

        # Notify operator (write to file, HTTP webhook, stdin — your choice)
        _notify_operator(flow.id, url)

        # Wait (non-blocking — other flows continue)
        await flow.wait_for_resume()

        # Check what the operator decided
        decision = _decisions.pop(flow.id, None)
        _pending.pop(flow.id, None)

        if decision is False:
            # Operator denied — return a 403 instead of killing the connection
            flow.response = http.Response.make(
                403,
                f"Request to {url} was denied by operator.",
                {"Content-Type": "text/plain"},
            )


def _notify_operator(flow_id: str, url: str) -> None:
    """Write a pending-approval record to a file the operator watches."""
    with open("/tmp/mitmproxy_pending.jsonl", "a") as f:
        import json
        f.write(json.dumps({"id": flow_id, "url": url}) + "\n")


# Operator calls this to approve a flow (from external script or API)
def approve_flow(flow_id: str) -> None:
    """Resume a held flow with operator approval."""
    event = _pending.get(flow_id)
    if event:
        _decisions[flow_id] = True
        # Find the flow object and resume it
        # This is called from an external thread; use call_soon_threadsafe
        # if called from outside the mitmproxy event loop.


addons = [WhitelistAddon()]
```

### Operator control via mitmproxy commands

mitmproxy exposes a command API. From an external process you can drive it via `mitmweb`'s REST API (port 8081 by default):

```bash
# Resume a flow by ID (mitmweb REST API)
curl -X POST http://127.0.0.1:8081/flows/<flow_id>/resume

# Or kill it
curl -X POST http://127.0.0.1:8081/flows/<flow_id>/kill
```

### Simpler pattern: synchronous addon with immediate decision

If operator latency is acceptable and you want the simplest code:

```python
import re
from mitmproxy import http

WHITELIST = [re.compile(p) for p in [
    r"https://api\.openai\.com/",
    r"https://api\.anthropic\.com/",
]]

def request(flow: http.HTTPFlow) -> None:
    url = flow.request.pretty_url
    if not any(p.search(url) for p in WHITELIST):
        flow.response = http.Response.make(
            403,
            b"Blocked: URL not in whitelist.",
            {"Content-Type": "text/plain"},
        )
```

This pattern blocks synchronously and never holds the connection open. Use it when the policy is static and you don't need human-in-the-loop approval.

### Launch with addon

```bash
mitmdump --mode regular --listen-port 8080 -s /app/whitelist_addon.py
# or with mitmweb for the REST API
mitmweb --mode regular --listen-port 8080 --web-port 8081 -s /app/whitelist_addon.py
```

---

## 4. mitmproxy Addon API Reference

### Event hooks for HTTP flows

| Hook | Trigger | `flow` state at call |
|------|---------|----------------------|
| `requestheaders(flow)` | Headers received, body not yet read | `flow.request.headers` populated, body empty |
| `request(flow)` | Full request read | `flow.request` fully populated |
| `responseheaders(flow)` | Response headers received | `flow.response.headers` populated |
| `response(flow)` | Full response read | `flow.response` fully populated |
| `error(flow)` | Connection error or invalid response | `flow.error` populated; mutually exclusive with `response` |

All hooks receive an `HTTPFlow`. Hooks may be `async def` — mitmproxy will `await` them. Non-async hooks run synchronously and block the event loop for their duration.

### Module-level vs class-based addon

```python
# Module-level (simple scripts)
def request(flow: http.HTTPFlow) -> None:
    ...

# Class-based (stateful addons)
class MyAddon:
    def __init__(self):
        self.count = 0

    def request(self, flow: http.HTTPFlow) -> None:
        self.count += 1

addons = [MyAddon()]
```

### Blocking and modifying flows

```python
# Block with HTTP response (clean)
flow.response = http.Response.make(403, b"Denied", {"Content-Type": "text/plain"})

# Block by dropping connection (abrupt)
flow.kill()

# Modify request before forwarding
flow.request.headers["X-Custom"] = "injected"
flow.request.url = "https://other.example.com/path"

# Modify response
flow.response.content = b"replaced body"
flow.response.headers["Cache-Control"] = "no-store"
```

### Running mitmdump from Python (embedded)

```python
from mitmproxy.tools import dump
from mitmproxy.options import Options

opts = Options(listen_host="0.0.0.0", listen_port=8080, mode=["regular"])
with dump.DumpMaster(opts) as m:
    m.addons.add(WhitelistAddon())
    m.run()
```

---

## 5. iptables / nftables Rules for Transparent Mode

These rules are only needed if you use `--mode transparent`. Skip this section if using explicit proxy mode.

### Prerequisites

```bash
# Enable IP forwarding (requires sysctl write access — needs privileged container)
sysctl -w net.ipv4.ip_forward=1
sysctl -w net.ipv4.conf.all.send_redirects=0

# Create a dedicated user to run mitmproxy (prevents routing loop)
useradd --create-home --shell /bin/bash mitmproxyuser
```

### iptables rules (REDIRECT method)

REDIRECT rewrites the destination IP via NAT. Preserves the connection but the original destination IP is recoverable only via `SO_ORIGINAL_DST` (which mitmproxy uses in transparent mode).

```bash
# Redirect HTTP and HTTPS from all users except mitmproxyuser
iptables -t nat -A OUTPUT -p tcp --dport 80  -m owner ! --uid-owner mitmproxyuser -j REDIRECT --to-ports 8080
iptables -t nat -A OUTPUT -p tcp --dport 443 -m owner ! --uid-owner mitmproxyuser -j REDIRECT --to-ports 8080

# If intercepting traffic arriving from another network interface (router mode):
iptables -t nat -A PREROUTING -i eth0 -p tcp --dport 80  -j REDIRECT --to-ports 8080
iptables -t nat -A PREROUTING -i eth0 -p tcp --dport 443 -j REDIRECT --to-ports 8080
```

Launch mitmproxy as the dedicated user:
```bash
su -c "mitmdump --mode transparent --listen-port 8080 -s /app/addon.py" mitmproxyuser
```

### nftables equivalent (TPROXY method)

TPROXY does not rewrite the destination IP — the original destination is preserved in the socket. Requires kernel modules `nft_tproxy`, `nf_tproxy_ipv4`.

```nftables
table inet proxy {
    chain prerouting {
        type filter hook prerouting priority mangle; policy accept;
        ip protocol tcp th dport { 80, 443 } tproxy ip to 127.0.0.1:8080 meta mark set 1
    }

    chain output {
        type route hook output priority mangle; policy accept;
        # Exclude mitmproxy's own traffic by UID to prevent infinite loop
        meta skuid "mitmproxyuser" accept
        ip protocol tcp th dport { 80, 443 } meta mark set 1
    }
}
```

Plus policy routing to deliver marked packets locally:
```bash
ip rule add fwmark 1 lookup 100
ip route add local default dev lo table 100
```

Launch mitmproxy in TPROXY mode:
```bash
mitmdump --mode transparent --set socket_mark=1 --listen-port 8080
```

### Docker container capability requirements

```yaml
# docker-compose.yml
services:
  agent:
    cap_add:
      - NET_ADMIN    # required for iptables
    sysctls:
      - net.ipv4.ip_forward=1
      - net.ipv4.conf.all.send_redirects=0
```

Or `docker run --cap-add NET_ADMIN --sysctl net.ipv4.ip_forward=1 ...`

GOTCHA: Many container orchestration platforms (Kubernetes, ECS Fargate) restrict `NET_ADMIN` and sysctl modifications. This is a deployment constraint that may require `privileged: true` which is a security red flag in production.

---

## 6. Non-HTTP Traffic Behavior

### What happens to SSH, raw TCP, etc.

mitmproxy detects the protocol from the first bytes of the connection:
- Starts with `\x16\x03` → TLS handshake → mitmproxy performs MITM
- Starts with `GET `, `POST `, etc. → plaintext HTTP → mitmproxy parses
- Anything else → mitmproxy attempts to parse as HTTP; if it fails, the connection is reset (in transparent mode, not silently passed through)

GOTCHA: SSH connections to port 22 that get redirected to mitmproxy via `--dport 22` iptables rules will be killed, not passed through. mitmproxy cannot handle SSH.

### How to pass through non-HTTP protocols

**Option A — Don't redirect non-HTTP ports.** Only redirect ports 80 and 443 in iptables (as shown above). SSH on port 22 is unaffected.

**Option B — `ignore_hosts` option.** Matches against `host:port` string. Matching connections are passed through as opaque TCP without any inspection.

```bash
mitmdump --mode transparent \
  --ignore-hosts ".*:22" \       # pass through all SSH
  --ignore-hosts "smtp\..*:587"  # pass through SMTP
```

**Option C — `tcp_hosts` option.** Similar to `ignore_hosts` but logs the raw TCP bytes to the event log. Useful for debugging non-HTTP protocols without blocking them.

```bash
mitmdump --mode transparent --tcp-hosts ".*:22"
```

**Summary:** For the LLM agent use case, redirect only ports 80 and 443. Leave all other ports unrewritten. This naturally passes through SSH, database connections, gRPC on custom ports, etc.

---

## 7. Running mitmproxy as a Background Service

### Option A — mitmdump as the process

`mitmdump` is the headless (no UI) variant. Use it as a long-running daemon:

```bash
mitmdump --mode regular --listen-port 8080 -s /app/addon.py &
MITM_PID=$!
# ... start agent process ...
wait $MITM_PID
```

### Option B — supervisord (recommended for production)

```ini
# /etc/supervisor/conf.d/mitmproxy.conf
[program:mitmproxy]
command=mitmdump --mode regular --listen-port 8080 -s /app/whitelist_addon.py
autostart=true
autorestart=true
stdout_logfile=/var/log/mitmproxy.log
stderr_logfile=/var/log/mitmproxy.err
user=mitmproxyuser
```

```dockerfile
FROM python:3.12-slim
RUN pip install mitmproxy supervisor
COPY supervisord.conf /etc/supervisor/conf.d/
COPY whitelist_addon.py /app/
CMD ["supervisord", "-c", "/etc/supervisor/supervisord.conf"]
```

### Option C — Docker entrypoint script

```bash
#!/bin/bash
# docker-entrypoint.sh

# Start mitmproxy in background
mitmdump \
  --mode regular \
  --listen-port 8080 \
  --set confdir=/certs \
  -s /app/whitelist_addon.py \
  --quiet &
MITM_PID=$!

# Wait for mitmproxy to be ready
for i in $(seq 1 10); do
  if curl -s http://127.0.0.1:8080 > /dev/null 2>&1; then
    break
  fi
  sleep 0.5
done

# Start agent with proxy env vars set
export HTTP_PROXY=http://127.0.0.1:8080
export HTTPS_PROXY=http://127.0.0.1:8080
export REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt

exec python /app/agent.py "$@"
```

### Option D — mitmweb for REST API access

`mitmweb` starts mitmproxy with a web UI (port 8081) plus a REST API. Use this when the operator approval addon needs an external HTTP endpoint to receive decisions:

```bash
mitmweb \
  --mode regular \
  --listen-port 8080 \
  --web-host 0.0.0.0 \
  --web-port 8081 \
  -s /app/whitelist_addon.py \
  --no-web-open-browser
```

REST API endpoints for operator use:
```bash
GET  http://localhost:8081/flows                    # list all flows
POST http://localhost:8081/flows/<id>/resume        # approve a held flow
DELETE http://localhost:8081/flows/<id>             # kill a flow
```

---

## 8. Performance Characteristics

### Latency overhead

For small requests (typical LLM API calls — JSON payloads < 1KB), mitmproxy adds roughly 1-5ms of overhead per request in explicit proxy mode. This is negligible against the 200-2000ms round-trip latency of LLM API endpoints.

### Large response body problem

GOTCHA: mitmproxy buffers the entire response body before firing the `response` hook. For LLM streaming responses (SSE / chunked transfer), this means:
- The agent sees no tokens until the full completion is buffered
- For a 4K-token response at ~4 bytes/token ≈ 16KB — still fast
- For large context windows with 32K-token responses ≈ 128KB — adds noticeable latency

The performance regression is non-linear at large sizes (see [GitHub issue #6944](https://github.com/mitmproxy/mitmproxy/issues/6944)):
- 1MB file: ~3-4x slower through mitmproxy
- 101MB file: ~27x slower sequential, ~49x slower concurrent

**Mitigation for streaming:** Use response streaming in the addon:
```python
class StreamingAddon:
    def responseheaders(self, flow: http.HTTPFlow) -> None:
        # Enable streaming — response hook fires per chunk, not after full body
        flow.response.stream = True
```

With streaming enabled, the `response` hook receives chunks as they arrive and mitmproxy does not buffer the full body. The whitelist check (in the `request` hook, before the response starts) is unaffected.

### Concurrency

mitmproxy uses asyncio internally. Each connection runs as a coroutine on a single event loop. The GIL is a concern for CPU-heavy addon logic. For I/O-bound addons (whitelist check → write to queue → await decision), asyncio is fine. For CPU-intensive processing, use `asyncio.get_event_loop().run_in_executor()` to offload to a thread pool.

### Throughput estimates (community data, LOW confidence)

For typical LLM agent workloads (10-50 concurrent requests, each 1-50KB):
- mitmproxy in regular mode: can handle ~100 RPS with <10ms overhead
- mitmproxy with a blocking async addon (awaiting operator): limited by operator response time, not by mitmproxy itself

### Throughput-killing patterns to avoid

1. Logging full request/response bodies to disk on every flow at high RPS
2. Calling synchronous I/O (file reads, blocking HTTP calls) inside non-async hooks
3. Using `--save-stream-file` (flow dump) at high RPS — this serializes to disk on every flow
4. Using mitmweb instead of mitmdump (web UI adds overhead)

---

## 9. Minimal Working Dockerfile

This ties everything together: mitmproxy in explicit proxy mode, CA cert baked in, supervisord managing both processes.

```dockerfile
FROM python:3.12-slim

# System deps
RUN apt-get update && apt-get install -y \
    ca-certificates \
    supervisor \
    curl \
  && rm -rf /var/lib/apt/lists/*

# Install mitmproxy
RUN pip install --no-cache-dir mitmproxy

# Generate the mitmproxy CA cert on build
# (In production, mount a pre-generated cert as a volume instead)
RUN mkdir -p /certs && \
    mitmdump --set confdir=/certs --no-server & sleep 3 && kill %1 || true

# Trust the CA system-wide
RUN cp /certs/mitmproxy-ca-cert.pem /usr/local/share/ca-certificates/mitmproxy.crt && \
    update-ca-certificates

# Trust for Python requests/httpx via environment variable
# (set at runtime in entrypoint or via docker-compose environment)
ENV REQUESTS_CA_BUNDLE=/etc/ssl/certs/ca-certificates.crt
ENV SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt
ENV NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt

# Proxy env vars for agent process
ENV HTTP_PROXY=http://127.0.0.1:8080
ENV HTTPS_PROXY=http://127.0.0.1:8080

# Copy addon and agent
COPY whitelist_addon.py /app/
COPY agent.py /app/
COPY supervisord.conf /etc/supervisor/conf.d/app.conf

CMD ["supervisord", "-n", "-c", "/etc/supervisor/conf.d/app.conf"]
```

```ini
# supervisord.conf
[supervisord]
nodaemon=true
logfile=/dev/null
logfile_maxbytes=0

[program:mitmproxy]
command=mitmdump --mode regular --listen-port 8080 --set confdir=/certs -s /app/whitelist_addon.py --quiet
autostart=true
autorestart=true
stdout_logfile=/proc/1/fd/1
stdout_logfile_maxbytes=0
stderr_logfile=/proc/1/fd/2
stderr_logfile_maxbytes=0

[program:agent]
command=python /app/agent.py
autostart=true
autorestart=false
startsecs=3
stdout_logfile=/proc/1/fd/1
stdout_logfile_maxbytes=0
stderr_logfile=/proc/1/fd/2
stderr_logfile_maxbytes=0
```

GOTCHA: The `mitmdump --no-server` trick for pre-generating certs in a Dockerfile may not work cleanly. A more reliable approach is to copy a pre-generated `mitmproxy-ca.pem` into the image and use `--set confdir=/certs` pointing to that directory.

---

## 10. Summary of Gotchas

| Issue | Impact | Mitigation |
|-------|--------|------------|
| Bridge network + transparent mode = EADDRNOTAVAIL | Transparent mode broken in default Docker networking | Use explicit proxy mode (`regular`) instead |
| certifi bundle ignores system trust store | Python requests silently fail or bypass proxy | Set `REQUESTS_CA_BUNDLE` env var pointing to system bundle |
| mitmproxy buffers full response body | Streaming LLM responses blocked until complete | Set `flow.response.stream = True` in `responseheaders` hook |
| Non-HTTP traffic killed in transparent mode | SSH, database, gRPC on custom ports broken | Only redirect ports 80/443 in iptables, or use `ignore_hosts` |
| mitmproxy user must own outbound sockets | Loop: mitmproxy traffic redirected back to itself | Run mitmproxy as dedicated OS user; exclude by UID in iptables OUTPUT chain |
| `local` mode requires kernel >= 6.8 + eBPF | Fails on Ubuntu 20.04 / most current base images | Use explicit proxy mode; or update base image to Ubuntu 24.04 |
| CA cert regenerated on fresh install | Agent built with baked cert breaks after mitmproxy restart | Mount cert dir as volume; never regenerate in prod |
| Each HTTP library has independent trust | One env var doesn't cover all libraries | Test every client: requests, httpx, aiohttp, urllib3, curl, node-fetch |

---

## Sources

- [mitmproxy Transparent Proxying docs](https://docs.mitmproxy.org/stable/howto/transparent/)
- [mitmproxy Proxy Modes docs](https://docs.mitmproxy.org/stable/concepts/modes/)
- [mitmproxy Certificates docs](https://docs.mitmproxy.org/stable/concepts/certificates/)
- [mitmproxy Flow API](https://docs.mitmproxy.org/stable/api/mitmproxy/flow.html)
- [mitmproxy Addon Overview](https://docs.mitmproxy.org/stable/addons/overview/)
- [mitmproxy Addon Examples](https://docs.mitmproxy.org/stable/addons/examples/)
- [mitmproxy Event Hooks API](https://docs.mitmproxy.org/stable/api/events.html)
- [mitmproxy Protocols docs](https://docs.mitmproxy.org/stable/concepts/protocols/)
- [mitmproxy Ignoring Domains](https://docs.mitmproxy.org/stable/howto/ignore-domains/)
- [GitHub issue #7889 — Bridge network transparent mode failure](https://github.com/mitmproxy/mitmproxy/issues/7889)
- [GitHub issue #6944 — Non-linear performance with packet size](https://github.com/mitmproxy/mitmproxy/issues/6944)
- [GitHub issue #4207 — Async event hooks](https://github.com/mitmproxy/mitmproxy/issues/4207)
- [Linux local capture mode docs](https://www.mitmproxy.org/posts/local-capture/linux/)
- [cylab.be transparent mode tutorial](https://cylab.be/blog/295/how-to-analyse-https-traffic-with-mitmproxy-transparent-mode)
- [earthly.dev mitmproxy Docker guide](https://earthly.dev/blog/mitmproxy/)
- [NFTables TPROXY gist](https://gist.github.com/NiceRath/900f115f216c942283584c41baeb209f)
- [mitmproxy intercept outgoing Docker traffic discussion](https://github.com/mitmproxy/mitmproxy/discussions/6832)
