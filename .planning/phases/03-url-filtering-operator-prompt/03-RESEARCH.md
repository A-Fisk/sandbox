# Phase 3 Research: URL Filtering + Operator Prompt

**Research Question**: What do I need to know to PLAN this phase well?

**Phase Goal**: The mitmproxy addon enforces a YAML/JSON whitelist — whitelisted requests pass silently, non-whitelisted requests block and present an interactive terminal prompt offering Allow Once, Allow Always, and Deny, each with correct semantics.

**Requirements Addressed**: FILT-01, FILT-02, FILT-03, FILT-04, FILT-05, FILT-06, FILT-07, FILT-08

## Technical Research Areas

### 1. mitmproxy Addon Architecture & Flow Interception

**Core Concepts:**
- **Flow Objects**: mitmproxy represents each HTTP request/response as a `Flow` object
- **Addon Hooks**: Event-driven system where addons register handlers for specific events
- **Flow Interception**: `flow.intercept()` pauses flow processing until `flow.resume()` is called
- **Async Support**: mitmproxy 8.0+ has full async/await support in addons

**Key Hooks for Phase 3:**
- `request(self, flow)`: Fires when request headers are received, before body
- `requestheaders(self, flow)`: Fires when only headers are available (faster)
- `response(self, flow)`: Fires when response is received
- `error(self, flow)`: Fires on connection/protocol errors

**Flow Interception Pattern:**
```python
async def request(self, flow):
    if not self.is_whitelisted(flow.request.pretty_host):
        flow.intercept()  # Pauses the flow
        # Store flow for later processing
        await self.prompt_operator(flow)
        # Based on operator decision:
        # - Allow: flow.resume()
        # - Deny: flow.kill() or flow.response = http.Response.make(403)
```

**Critical Implementation Details:**
- Intercepted flows block the entire request pipeline
- Multiple simultaneous interceptions require queue management
- Flow state must be carefully managed (intercepted → resumed/killed)
- Error handling crucial - killed flows need clean HTTP responses

### 2. Whitelist Implementation

**File Format Design:**
```yaml
# whitelist.yaml
version: "1.0"
domains:
  - api.anthropic.com          # Exact domain match
  - "*.github.com"             # Wildcard subdomain
  - registry.npmjs.org         # Package managers

urls:
  - pattern: "https://api.openai.com/v1/*"  # URL pattern matching
    method: ["GET", "POST"]                 # Optional method restriction

# Runtime modifications (Allow Always)
runtime_additions:
  - added_at: "2026-03-28T10:30:00Z"
    domain: "example.com"
    added_by: "operator"
```

**Matching Logic Requirements:**
- **Domain matching**: Exact match, wildcard subdomains (`*.example.com`)
- **URL pattern matching**: Support for path wildcards (`/api/*`)
- **Method filtering**: Optional restriction by HTTP method
- **Runtime additions**: In-memory whitelist updates for "Allow Always"
- **Hot reload**: Watch file for changes, reload without restart

**Performance Considerations:**
- Pre-compile patterns into regex for fast matching
- Use trie structure for domain matching efficiency
- Cache match results for repeated requests to same domain

### 3. Interactive Terminal Prompt System

**Technical Challenges:**
- mitmproxy runs as daemon/background process
- Need to prompt operator without blocking other flows
- Terminal I/O must be thread/async-safe
- Support both mitmdump (CLI) and mitmweb contexts

**Implementation Approaches:**

**Option A: Async Queue + Background Prompt Task**
```python
import asyncio
from queue import Queue

class InteractiveFilter:
    def __init__(self):
        self.pending_flows = asyncio.Queue()
        self.prompt_task = None

    async def start_prompt_task(self):
        """Background task that handles operator prompts"""
        while True:
            flow, decision_future = await self.pending_flows.get()
            decision = await self.prompt_operator_terminal(flow)
            decision_future.set_result(decision)

    async def request(self, flow):
        if not self.is_whitelisted(flow.request.pretty_host):
            flow.intercept()
            decision_future = asyncio.Future()
            await self.pending_flows.put((flow, decision_future))
            decision = await decision_future
            self.handle_decision(flow, decision)
```

**Option B: Synchronous Prompt with Threading**
```python
import threading
import queue

class SyncPromptHandler:
    def __init__(self):
        self.prompt_queue = queue.Queue()
        self.response_queue = queue.Queue()
        self.prompt_thread = threading.Thread(target=self.prompt_worker)
        self.prompt_thread.start()

    def prompt_worker(self):
        """Dedicated thread for terminal I/O"""
        while True:
            flow_id, url, process = self.prompt_queue.get()
            decision = self.show_prompt(url, process)
            self.response_queue.put((flow_id, decision))
```

**Prompt UI Design:**
```
┌─ mitmproxy URL Filter ─────────────────────────────────────┐
│                                                           │
│ 🚫 BLOCKED REQUEST                                        │
│                                                           │
│ URL: https://api.example.com/data                         │
│ Process: python3.11 (PID: 1234) [or "unknown"]          │
│ Method: GET                                               │
│ Headers: Content-Type: application/json                   │
│                                                           │
│ Choose action:                                            │
│   [1] Allow Once    - Let this request through           │
│   [2] Allow Always  - Add domain to whitelist           │
│   [3] Deny         - Block request (HTTP 403)           │
│                                                           │
│ Your choice [1-3]: █                                     │
└───────────────────────────────────────────────────────────┘
```

### 4. Decision Semantics & State Management

**Allow Once (FILT-06):**
- Flow resumes immediately: `flow.resume()`
- No persistent state change
- Subsequent identical requests trigger prompt again
- Implementation: Just resume flow, no whitelist update

**Allow Always (FILT-07):**
- Add domain/pattern to in-memory whitelist
- Persist addition to runtime config file
- Current flow resumes: `flow.resume()`
- Future requests to same domain pass silently
- Implementation: Update whitelist + resume flow

**Deny (FILT-08):**
- Return clean HTTP 403 Forbidden response
- Don't let agent hang or timeout
- Log denial for audit purposes
- Implementation:
```python
flow.response = http.Response.make(
    403,
    b"Access denied by URL filter",
    {"Content-Type": "text/plain"}
)
```

### 5. Error Handling & Edge Cases

**Critical Scenarios:**
- **Operator not present**: Default to deny or queue with timeout
- **Invalid whitelist file**: Fail safe - deny all until fixed
- **Concurrent requests**: Queue management to handle multiple prompts
- **Flow cleanup**: Ensure intercepted flows are always resolved
- **Process crashes**: Graceful cleanup of intercepted flows
- **File I/O errors**: Whitelist loading/saving failures

**Graceful Degradation:**
```python
class SafeFilter:
    async def request(self, flow):
        try:
            if not await self.load_whitelist_safe():
                # Whitelist load failed - fail safe
                self.deny_with_error(flow, "Configuration error")
                return

            if self.is_whitelisted(flow.request.pretty_host):
                return  # Pass through

            # Interactive prompt with timeout
            decision = await asyncio.wait_for(
                self.prompt_operator(flow),
                timeout=300.0  # 5 minute timeout
            )
            self.handle_decision(flow, decision)

        except asyncio.TimeoutError:
            self.deny_with_error(flow, "Operator timeout")
        except Exception as e:
            ctx.log.error(f"Filter error: {e}")
            self.deny_with_error(flow, "Internal error")
```

### 6. Integration with Phase 2 Foundation

**Dependencies from Phase 2:**
- mitmproxy running in explicit proxy mode (`--mode regular`)
- HTTPS interception working (CA cert trusted)
- Streaming support configured (`flow.response.stream = True`)
- Agent container routing traffic through proxy

**addon Loading:**
```bash
# Phase 2 established this command pattern:
mitmdump \
  --mode regular \
  --listen-port 8080 \
  --set confdir=~/.mitmproxy \
  --set stream_large_bodies=1 \
  --scripts ./addons/url_filter.py

# Phase 3 adds:
  --set addon_whitelist_file=./config/whitelist.yaml
```

**Configuration Integration:**
- Whitelist file location configurable via mitmproxy options
- Logging integration with mitmproxy's logging system
- Error reporting through mitmproxy's event system

### 7. Development & Testing Strategy

**Testing Approach:**
- **Unit tests**: Whitelist matching, decision logic, file I/O
- **Integration tests**: Full mitmproxy + addon + test agent
- **Interactive tests**: Manual verification of prompt UI
- **Error injection**: Network failures, file corruption, process kills

**Development Environment:**
- Local mitmproxy instance for rapid iteration
- Mock HTTP clients for testing different request patterns
- Test whitelist files with various patterns
- Automated test agents that make predictable requests

**Debugging Tools:**
- mitmproxy's built-in request/response logging
- Addon-specific debug logging levels
- Flow state inspection utilities
- Performance profiling for request handling speed

## Implementation Risks & Mitigations

### High Risk: Flow State Corruption
**Risk**: Intercepted flows not properly resumed/killed, causing hangs
**Mitigation**:
- Comprehensive error handling with try/finally blocks
- Flow state tracking and cleanup on addon shutdown
- Timeout mechanisms for interactive prompts
- Unit tests for all flow state transitions

### Medium Risk: Terminal I/O Conflicts
**Risk**: Multiple concurrent prompts corrupting terminal output
**Mitigation**:
- Single-threaded prompt handling with queue
- Clear terminal state management
- Fallback to log-based prompts if terminal unavailable
- Consider alternative: web-based prompt UI for complex deployments

### Medium Risk: Whitelist File Corruption
**Risk**: YAML parsing errors breaking the filter
**Mitigation**:
- JSON Schema validation for whitelist file structure
- Atomic file updates (write to temp, rename)
- Backup/restore mechanism for whitelist
- Runtime validation of whitelist entries

### Low Risk: Performance Impact
**Risk**: Interactive prompts slowing down allowed requests
**Mitigation**:
- Fast whitelist lookup (pre-compiled patterns)
- Async design to avoid blocking allowed flows
- Benchmarking against baseline proxy performance
- Caching of recent whitelist decisions

## Success Metrics

**Functional Verification:**
1. ✅ Whitelisted request completes in <100ms additional latency
2. ✅ Non-whitelisted request blocks until operator responds
3. ✅ Prompt shows full URL and process name
4. ✅ "Allow Once" permits single request, blocks subsequent identical requests
5. ✅ "Allow Always" permanently allows domain for session
6. ✅ "Deny" returns HTTP 403 immediately

**Performance Requirements:**
- Whitelist lookup: <1ms for 1000+ entries
- Prompt display: <500ms from request block to prompt shown
- Allow decision: <100ms from operator input to flow resume
- Memory usage: <50MB additional overhead for addon

## Next Steps for Planning

**Plan 03-01: Whitelist Loader** - Can start immediately
- YAML/JSON parser with validation
- Domain/URL pattern matching engine
- Hot-reload file watching
- Runtime whitelist modification API

**Plan 03-02: Flow Intercept Logic** - Depends on 03-01 for whitelist API
- Flow interception and queuing
- Decision handling (allow/deny/resume)
- Error handling and cleanup
- Integration with whitelist system

**Plan 03-03: Operator Terminal Prompt** - Can develop UI skeleton in parallel
- Interactive prompt design and implementation
- Terminal I/O management
- Decision collection and validation
- Integration with flow intercept logic

**Integration Phase** - After all plans complete
- End-to-end testing with real agent workloads
- Performance optimization and tuning
- Error scenario testing and hardening
- Documentation of operator workflow

---
*Research completed: 2026-03-28*
*Sources: mitmproxy documentation, Python asyncio patterns, project requirements analysis*