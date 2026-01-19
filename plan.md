friend mentioned the dd-trace binding for profiling is written to target V8, can you help me investigate where they are and what are those? the goal for me is to make dd-trace compatible and able to target Bun's runtime because it's WebKit based

my understanding is that:

on production server user will need to install datadog agent

within the code it needs to initialise dd-trace but that's all user need to do, is that correct?

---

Based on my investigation, here's a comprehensive overview of the V8-specific profiling bindings in dd-trace-js and what you'd need to consider for Bun compatibility:

## V8-Specific Native Bindings

There are two main native packages that are V8-specific:

### 1. @datadog/pprof (Main profiler)

**Repository:** <https://github.com/DataDog/pprof-nodejs>

This is the core profiling library with prebuilt `.node` native binaries for V8. It provides:

- **Wall/CPU profiler** (`time-profiler`) - Uses V8's CPU profiler APIs
- **Heap/Space profiler** (`heap-profiler`) - Uses V8's sampling heap profiler

The bindings load via `node-gyp-build`:

```javascript
const findBinding = require("node-gyp-build");
const profiler = findBinding(path.join(__dirname, "..", ".."));
```

**Key V8-specific APIs used:**

- `v8::CpuProfiler` - for CPU/wall-clock profiling
- `v8::AllocationProfile` - for heap sampling
- `v8::Isolate::AddNearHeapLimitCallback` - for OOM monitoring

### 2. @datadog/native-metrics

**Repository:** <https://github.com/DataDog/dd-native-metrics-js>

Described as "Native metrics collector for libuv and v8", this collects:

- CPU time (user/system)
- Event loop delay
- GC pause times
- Heap space statistics

Used in `runtime_metrics.js` for `nativeMetrics.stats()` calls.

### 3. Node.js v8 module usage

The codebase also directly uses Node's `v8` module:

**`heap_snapshots.js`:**

```javascript
const { writeHeapSnapshot } = require("v8");
```

**`runtime_metrics.js`:**

```javascript
const v8 = require("v8");
```

**APIs used:**

- `v8.getHeapStatistics()`
- `v8.getHeapSpaceStatistics()`
- `v8.writeHeapSnapshot()`

---

## Initialization (Your Question)

Yes, your understanding is correct! Here's the flow:

1. **Production server:** Install Datadog Agent (runs on the host, typically port 8126)

2. **In your application code:** Simply initialize dd-trace early:

   ```javascript
   require("dd-trace").init();
   // or in ESM:
   import "dd-trace/init";
   ```

3. **What happens under the hood:**
   - Traces are batched and sent to the local Datadog Agent via HTTP (`/v0.4/traces`)
   - Profiles are sent to `/profiling/v1/input`
   - The Agent then forwards everything to Datadog's backend

---

## Bun Compatibility Challenges

To make dd-trace work with Bun (JavaScriptCore/WebKit), you'd need to address:

| Component                 | V8 Dependency                     | Bun Alternative                                                   |
| ------------------------- | --------------------------------- | ----------------------------------------------------------------- |
| `@datadog/pprof`          | V8 CpuProfiler, AllocationProfile | Would need JSC-specific profiling APIs or Bun's built-in profiler |
| `@datadog/native-metrics` | V8 GC hooks, heap stats           | Bun's GC is different (JSC uses different collection strategies)  |
| `v8` module               | Node built-in                     | Would need Bun equivalents or stubs                               |

**Key areas to investigate:**

- Bun has its own built-in profiler - check if it exposes similar data
- JSC has different profiling APIs than V8
- The native `.node` binaries use N-API but still call V8 internals directly

> The tracing part (span creation, propagation, exporting to agent) should work since that's mostly pure JavaScript/HTTP. The **profiling and runtime metrics** are the main blockers due to native V8 dependencies.

---

## Additional Native Modules (V8/Node-specific)

Beyond `@datadog/pprof` and `@datadog/native-metrics`:

| Package                               | Purpose                                   | Location                                                                    |
| ------------------------------------- | ----------------------------------------- | --------------------------------------------------------------------------- |
| `@datadog/native-appsec`              | WAF (Web Application Firewall) for AppSec | `packages/dd-trace/src/appsec/waf/waf_manager.js:25`                        |
| `@datadog/native-iast-taint-tracking` | Taint tracking for security analysis      | `packages/dd-trace/src/appsec/iast/taint-tracking/taint-tracking-impl.js:4` |

---

## Module Hooking Mechanisms

This is a critical incompatibility - dd-trace relies heavily on intercepting module loads:

### CommonJS Hooking

**Location:** `packages/dd-trace/src/ritm.js`

- Patches `Module.prototype.require`
- Uses private Node.js APIs: `Module._resolveFilename`, `Module._findPath`, `Module._resolveLookupPaths`
- Bun has its own module resolution that doesn't expose these internals

### ESM Hooking

**Location:** `loader-hook.mjs`, `packages/dd-trace/src/iitm.js`

- Uses `import-in-the-middle` package
- Relies on `Module.register()` (Node.js 20.6+)
- Bun's ESM loader is completely different (based on JSC, not V8)

---

## Node.js Inspector Protocol

**Location:** `packages/dd-trace/src/debugger/devtools_client/`

The debugger feature uses:

- `node:inspector` / `inspector/promises` module
- Sets breakpoints, pauses threads, evaluates expressions
- Bun doesn't support the Chrome DevTools Protocol in the same way

---

## async_hooks / AsyncLocalStorage

**Location:** `packages/datadog-core/src/storage.js`

Extends `AsyncLocalStorage` for context propagation. While Bun supports `AsyncLocalStorage`, there may be subtle behavioral differences that could break trace context propagation.

---

## Worker Threads

Used extensively in:

- CI visibility test exporters (`packages/dd-trace/src/ci-visibility/`)
- Dynamic instrumentation (`packages/dd-trace/src/ci-visibility/dynamic-instrumentation/`)
- IAST ESM rewriter communication (`packages/dd-trace/src/appsec/iast/taint-tracking/rewriter.js`)
- Debugger

---

## perf_hooks

**Location:** `packages/dd-trace/src/runtime_metrics/runtime_metrics.js`

- `monitorEventLoopDelay()` - may not exist in Bun
- `PerformanceObserver` - Bun's implementation may differ

---

## WASM Rewriter

`@datadog/wasm-js-rewriter` - Used for IAST source code rewriting. The WASM itself may work, but it integrates with Node.js module compilation (`Module.prototype._compile`).

---

## Summary: What Would Actually Work

The tracing core (span creation, propagation, HTTP export to agent) is mostly pure JavaScript and should work. What breaks:

| Feature              | Status | Reason                       |
| -------------------- | ------ | ---------------------------- |
| Profiling            | ❌     | V8-specific native bindings  |
| Runtime metrics      | ❌     | V8 + native-metrics          |
| AppSec WAF           | ❌     | native-appsec                |
| IAST taint tracking  | ❌     | native-iast-taint-tracking   |
| Auto-instrumentation | ❌     | Module hooking not portable  |
| Debugger             | ❌     | Inspector protocol           |
| Context propagation  | ⚠️     | AsyncLocalStorage - may work |
| Manual tracing       | ✅     | Pure JS                      |

---

## @datadog/pprof: Consumers and Providers Analysis

### Consumers in dd-trace-js

**Primary consumers** (files that import/use `@datadog/pprof`):

1. **`packages/dd-trace/src/profiling/profilers/wall.js`** (CPU/Wall profiler)
   - Uses: `pprof.time.start()`, `pprof.time.getState()`, `pprof.time.getMetrics()`, `pprof.time.setContext()`, `pprof.time.constants.kSampleCount`
   - Purpose: Wall-clock and CPU time profiling with span context integration

2. **`packages/dd-trace/src/profiling/profilers/space.js`** (Heap profiler)
   - Uses: `pprof.heap.start()`, `pprof.heap.profile()`, `pprof.heap.stop()`, `pprof.heap.monitorOutOfMemory()`, `pprof.heap.CallbackMode`, `pprof.encodeSync()`
   - Purpose: Heap allocation profiling and OOM monitoring

3. **`packages/dd-trace/src/profiling/profilers/shared.js`**
   - Uses: `pprof.getNativeThreadId()`
   - Purpose: Thread identification for profile labels

4. **`packages/dd-trace/src/profiling/profiler.js`**
   - Uses: `pprof.SourceMapper`, `pprof.setLogger()`
   - Purpose: Source map resolution and logging configuration

5. **`packages/dd-trace/src/profiling/exporter_cli.js`**
   - Uses: `pprof.SourceMapper`, `pprof.heap`, `pprof.encode()`
   - Purpose: CLI export functionality

### pprof API Interface (What it Provides)

Based on the [pprof-nodejs repository](https://github.com/DataDog/pprof-nodejs), the package exports:

**Time Profiler (`pprof.time`):**
- `start(options)` - Start CPU/wall profiling
- `stop()` - Stop profiling
- `profile()` - Collect current profile
- `getState()` - Get profiler internal state
- `getMetrics()` - Get async context metrics
- `setContext(context)` - Set profiling context
- `getContext()` - Get current context
- `constants.kSampleCount` - Sample count constant
- `v8ProfilerStuckEventLoopDetected` - Event loop detection

**Heap Profiler (`pprof.heap`):**
- `start(intervalBytes, stackDepth)` - Start heap sampling
- `stop()` - Stop heap profiling
- `profile(mapper, getLabels)` - Collect heap profile
- `monitorOutOfMemory(...)` - OOM monitoring
- `CallbackMode` - Callback mode enum (Async, Interrupt, Both)
- `v8Profile()` - Get V8 allocation profile format

**Utilities:**
- `encode(profile)` / `encodeSync(profile)` - Encode profile to pprof format
- `SourceMapper` - Source map resolution
- `setLogger(logger)` - Configure logging
- `getNativeThreadId()` - Get OS thread ID

### Architecture: Separate Repo vs This Repo

**Recommendation: Keep in separate repo (`@datadog/pprof`)**

**Reasons:**

1. **Native bindings complexity**: The pprof-nodejs repo contains:
   - C++ bindings (`bindings/` directory) that directly interface with V8 internals
   - Platform-specific build configurations (Linux, macOS, Windows, Alpine)
   - Prebuilt binaries for multiple Node.js ABIs
   - Complex build system using `node-gyp` and `node-gyp-build`

2. **Separation of concerns**:
   - `@datadog/pprof` = Low-level profiling primitives (V8/JSC bindings)
   - `dd-trace-js` = High-level integration (profiler orchestration, export, config)

3. **Reusability**: Other Datadog tools may use `@datadog/pprof` independently

4. **Maintenance**: Native code requires different expertise and testing infrastructure

**Implementation Strategy for Bun Support:**

1. **Fork/extend `@datadog/pprof`** to add Bun/JSC support:
   - Create new C++ bindings for JavaScriptCore profiling APIs
   - Add Bun-specific build targets
   - Implement JSC equivalents of V8 profiling functions

2. **Runtime detection in `@datadog/pprof`**:
   - Detect runtime (Node.js vs Bun) at module load
   - Export appropriate profiler implementation

3. **dd-trace-js changes**:
   - Minimal changes needed - just ensure runtime detection works
   - The profiler interface should remain the same

**Alternative: Shim approach (faster, but limited)**

If full native profiling isn't immediately feasible, create a shim in `@datadog/pprof`:
- Detect Bun runtime
- Return no-op implementations that match the API
- Allow dd-trace to work (without profiling) until full implementation is ready

---

## Detailed Code Locations

### Profiler Architecture

The profiling system follows this hierarchy:

```
packages/dd-trace/src/proxy.js           # tracer.init() starts profiler
    └── packages/dd-trace/src/profiler.js    # profiler entry point
        └── packages/dd-trace/src/profiling/profiler.js  # main Profiler class
            ├── packages/dd-trace/src/profiling/profilers/wall.js   # CPU/wall-clock profiler
            ├── packages/dd-trace/src/profiling/profilers/space.js  # heap profiler
            └── packages/dd-trace/src/profiling/profilers/events.js # timeline events
```

### @datadog/pprof Binding Files

Location: `node_modules/@datadog/pprof/out/src/`

| File                        | Purpose                                          |
| --------------------------- | ------------------------------------------------ |
| `time-profiler-bindings.js` | loads native `TimeProfiler` via node-gyp-build   |
| `heap-profiler-bindings.js` | loads native heap profiler functions             |
| `v8-types.d.ts`             | TypeScript definitions for V8 profile structures |

Prebuilt binaries in `node_modules/@datadog/pprof/prebuilds/`:

- `darwin-arm64/`, `darwin-x64/`
- `linuxglibc-arm64/`, `linuxglibc-x64/`
- `linuxmusl-arm64/`, `linuxmusl-x64/`
- `win32-x64/`

Each contains `node-{ABI}.node` files (e.g., `node-108.node` for Node 18, `node-115.node` for Node 20).

### How Profilers are Used

**Wall/CPU Profiler** (`packages/dd-trace/src/profiling/profilers/wall.js`):

```javascript
this.#pprof = require("@datadog/pprof");
this.#pprof.time.start({
  collectCpuTime: this.#cpuProfilingEnabled,
  durationMillis: this.#flushIntervalMillis,
  intervalMicros: this.#samplingIntervalMicros,
  // ...
});
```

**Space/Heap Profiler** (`packages/dd-trace/src/profiling/profilers/space.js`):

```javascript
this.#pprof = require("@datadog/pprof");
this.#pprof.heap.start(this.#samplingInterval, STACK_DEPTH);
// OOM monitoring
this.#pprof.heap.monitorOutOfMemory(
  heapLimitExtensionSize,
  maxHeapExtensionCount
  // ...
);
```

### @datadog/native-metrics Usage

Location: `packages/dd-trace/src/runtime_metrics/runtime_metrics.js`

```javascript
nativeMetrics = require("@datadog/native-metrics");
nativeMetrics.start(...watchers);
// later:
const stats = nativeMetrics.stats();
// returns: { cpu: { user, system }, eventLoop, gc, heap: { spaces } }
```

### Exporter Architecture (Works with Bun)

Traces and profiles are sent via HTTP to the Datadog Agent:

```
packages/dd-trace/src/exporters/agent/index.js   # trace exporter
packages/dd-trace/src/exporters/agent/writer.js  # batches & sends traces
packages/dd-trace/src/profiling/exporters/agent.js  # profile exporter
```

**Trace endpoint:** `PUT /v0.4/traces` (msgpack format)
**Profile endpoint:** `POST /profiling/v1/input` (multipart form)

### Initialization Flow

```
require('dd-trace').init()
    │
    ├── packages/dd-trace/src/proxy.js → Tracer.init()
    │       ├── creates config
    │       ├── starts profiler (if enabled)
    │       ├── starts runtime metrics (if enabled)
    │       └── enables tracing/instrumentation
    │
    └── exports spans to Datadog Agent (localhost:8126)
            └── Agent forwards to Datadog backend
```

---

## Bun Compatibility Strategy

### Tier 1: What Works Today

- **Manual span creation** - pure JS
- **Trace propagation headers** - pure JS
- **HTTP export to agent** - uses `http` module (Bun compatible)
- **Logging integration** - pure JS

### Tier 2: Needs Stubs/Polyfills

| Component                          | Issue                  | Potential Fix                                         |
| ---------------------------------- | ---------------------- | ----------------------------------------------------- |
| `v8.getHeapStatistics()`           | Node-only              | stub with empty object or Bun equivalent if available |
| `perf_hooks.monitorEventLoopDelay` | Node-only              | stub or use `performance.now()` polling               |
| `worker_threads`                   | used for CI visibility | Bun has Web Workers, may need adapter                 |

### Tier 3: Requires Native Rewrite

| Component      | V8 API                                  | Bun/JSC Alternative                        |
| -------------- | --------------------------------------- | ------------------------------------------ |
| Wall profiler  | `v8::CpuProfiler`                       | Bun's `--inspect` or JSC sampling profiler |
| Heap profiler  | `v8::AllocationProfile`                 | JSC heap snapshot APIs                     |
| GC metrics     | V8 GC callbacks                         | JSC doesn't expose GC hooks the same way   |
| OOM monitoring | `v8::Isolate::AddNearHeapLimitCallback` | would need JSC equivalent                  |

### Tier 4: Architectural Blockers

| Component                  | Issue                   | Notes                             |
| -------------------------- | ----------------------- | --------------------------------- |
| Auto-instrumentation (CJS) | `Module._load` patching | Bun doesn't expose this           |
| Auto-instrumentation (ESM) | `Module.register()`     | Bun has different loader          |
| Debugger                   | `node:inspector`        | Bun uses different debug protocol |

---

## Next Steps

1. **Create a Bun-compatible shim** that:

   - Stubs out `@datadog/pprof` and `@datadog/native-metrics`
   - Returns no-op profilers
   - Still allows manual tracing

2. **Test basic tracing** with Bun:

   ```javascript
   const tracer = require("dd-trace").init({
     profiling: { enabled: false },
     runtimeMetrics: false,
   });
   ```

3. **Investigate Bun's profiling APIs**:

   - `bun:jsc` module for JSC internals
   - Built-in `--inspect` profiler output
   - `Bun.gc()` for GC info

4. **Consider a fork** with:
   - Runtime detection (`process.isBun` or feature detection)
   - Conditional imports for Bun-specific implementations
   - Graceful degradation for unsupported features

---
