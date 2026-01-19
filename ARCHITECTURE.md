# Architecture Guide: @datadog/pprof

This document provides a comprehensive overview of the `@datadog/pprof` package architecture, designed to help understand how to create a similar package for Bun runtime.

## Table of Contents

1. [Overview](#overview)
2. [Technology Stack](#technology-stack)
3. [Build System](#build-system)
4. [Core Architecture](#core-architecture)
5. [Native Bindings](#native-bindings)
6. [Profile Collection](#profile-collection)
7. [Profile Serialization](#profile-serialization)
8. [Distribution & Prebuilds](#distribution--prebuilds)
9. [Upstream Consumer Usage](#upstream-consumer-usage)
10. [Codebase Conventions](#codebase-conventions)
11. [Testing Strategy](#testing-strategy)
12. [Bun Adaptation Considerations](#bun-adaptation-considerations)
13. [Bun Runtime Implementation Analysis](#bun-runtime-implementation-analysis)

---

## Overview

`@datadog/pprof` is a native Node.js addon that provides CPU (wall-clock) and heap profiling capabilities by interfacing directly with V8's profiling APIs. It collects profiling data and serializes it into the [pprof format](https://github.com/google/pprof), which can be visualized using Google's `pprof` tool.

### Key Capabilities

- **Wall/CPU Time Profiling**: Samples JavaScript execution at configurable intervals
- **Heap Profiling**: Tracks memory allocations with stack traces
- **Out-of-Memory (OOM) Monitoring**: Automatically captures heap profiles when approaching memory limits
- **Context-Aware Profiling**: Associates profiles with application context (e.g., request IDs, user IDs)
- **Source Map Support**: Resolves minified code locations to original source

---

## Technology Stack

### Core Technologies

| Component | Technology | Purpose |
|-----------|-----------|---------|
| **Runtime** | Node.js (V8) | JavaScript execution engine |
| **Native Bindings** | C++17/20 | Direct V8 API access |
| **Build System** | node-gyp | Compiles C++ to `.node` binaries |
| **TypeScript** | TypeScript 5.9+ | Type-safe JavaScript layer |
| **Binding Loader** | node-gyp-build | Loads prebuilt or compiled binaries |
| **Profile Format** | Protocol Buffers | pprof.proto format |
| **Testing** | Mocha + NYC | Test framework + coverage |

### Key Dependencies

**Runtime Dependencies:**
- `node-gyp-build` (<4.0): Loads native bindings (prebuilt or compiled)
- `pprof-format` (^2.2.1): Protocol buffer definitions and encoding
- `source-map` (^0.7.4): Source map parsing for stack trace resolution
- `delay` (^5.0.0): Async delay utilities
- `p-limit` (^3.1.0): Concurrency control

**Build Dependencies:**
- `nan` (^2.22.2): Native Abstractions for Node.js (V8 API wrapper)
- `typescript` (^5.9.2): TypeScript compiler
- `gts` (^4.0.1): Google TypeScript style guide
- `clang-format`: C++ code formatting

---

## Build System

### Build Configuration (`binding.gyp`)

The build system uses `node-gyp` (via `binding.gyp`) to compile C++ code into platform-specific `.node` binaries.

**Key Build Targets:**

```python
target_name: "dd_pprof"
sources: [
  "bindings/profilers/heap.cc",      # Heap profiler implementation
  "bindings/profilers/wall.cc",      # CPU/wall profiler implementation
  "bindings/per-isolate-data.cc",    # Per-isolate state management
  "bindings/thread-cpu-clock.cc",    # CPU time measurement
  "bindings/translate-heap-profile.cc",  # Heap profile translation
  "bindings/translate-time-profile.cc",  # Time profile translation
  "bindings/binding.cc"              # Module initialization
]
```

**Platform-Specific Settings:**

- **Linux**: C++20 (`-std=gnu++2a`), AddressSanitizer/ThreadSanitizer support
- **macOS**: C++20, deployment target 11+, Xcode settings
- **Windows**: C++20 (`/std:c++20`), MSVC settings

**Build Scripts:**

```json
{
  "build": "node-gyp configure build --jobs=max",
  "rebuild": "node-gyp rebuild --jobs=max",
  "build:asan": "node-gyp configure build --jobs=max --address_sanitizer",
  "build:tsan": "node-gyp configure build --jobs=max --thread_sanitizer"
}
```

### Build Process Flow

1. **TypeScript Compilation**: `npm run compile` → `tsc -p .` → outputs to `out/`
2. **Native Build**: `npm run build` → `node-gyp configure build` → outputs to `build/Release/dd_pprof.node`
3. **Package Preparation**: `npm run prepare` → compiles TS + rebuilds native module

---

## Core Architecture

### Module Structure

```
pprof-nodejs/
├── bindings/              # C++ native code
│   ├── binding.cc         # Module entry point, exports profilers
│   ├── profilers/
│   │   ├── wall.cc        # CPU/wall profiler (V8 CpuProfiler)
│   │   ├── wall.hh        # Wall profiler class definition
│   │   ├── heap.cc        # Heap profiler (V8 SamplingHeapProfiler)
│   │   └── heap.hh        # Heap profiler class definition
│   ├── translate-time-profile.cc  # Converts V8 CpuProfile → pprof format
│   ├── translate-heap-profile.cc  # Converts V8 AllocationProfile → pprof format
│   ├── per-isolate-data.cc        # Per-V8-isolate state management
│   └── thread-cpu-clock.cc       # OS-level CPU time measurement
├── ts/src/                # TypeScript source
│   ├── index.ts           # Public API exports
│   ├── time-profiler.ts   # Time profiler JS wrapper
│   ├── heap-profiler.ts   # Heap profiler JS wrapper
│   ├── time-profiler-bindings.ts  # Loads native TimeProfiler
│   ├── heap-profiler-bindings.ts  # Loads native heap profiler
│   ├── profile-serializer.ts      # Converts V8 profiles → pprof Profile
│   ├── profile-encoder.ts         # Encodes Profile → protobuf + gzip
│   └── sourcemapper/      # Source map resolution
└── out/src/               # Compiled JavaScript (from TypeScript)
```

### Data Flow

```
┌─────────────────┐
│  User Code      │
│  pprof.time.    │
│  profile()      │
└────────┬────────┘
         │
         ▼
┌─────────────────┐
│  TypeScript     │
│  Wrapper        │
│  (time-profiler)│
└────────┬────────┘
         │
         ▼
┌─────────────────┐
│  Native Binding │
│  (C++ via NAN)  │
│  TimeProfiler   │
└────────┬────────┘
         │
         ▼
┌─────────────────┐
│  V8 API         │
│  CpuProfiler    │
│  Start/Stop     │
└────────┬────────┘
         │
         ▼
┌─────────────────┐
│  V8 CpuProfile  │
│  (tree structure)│
└────────┬────────┘
         │
         ▼
┌─────────────────┐
│  Translation     │
│  (C++ → JS)     │
│  TimeProfileNode│
└────────┬────────┘
         │
         ▼
┌─────────────────┐
│  Serialization  │
│  (JS)           │
│  Profile proto  │
└────────┬────────┘
         │
         ▼
┌─────────────────┐
│  Encoding       │
│  protobuf + gzip│
│  Buffer         │
└─────────────────┘
```

---

## Native Bindings

### Module Initialization (`bindings/binding.cc`)

The native module exports two main profilers:

```cpp
NODE_MODULE_INIT(/* exports, module, context */) {
  dd::HeapProfiler::Init(exports);      // Exports heap profiler methods
  dd::WallProfiler::Init(exports);      // Exports CPU profiler methods
  Nan::SetMethod(exports, "getNativeThreadId", GetNativeThreadId);
}
```

### Wall Profiler (CPU/Time Profiling)

**Location**: `bindings/profilers/wall.cc`, `bindings/profilers/wall.hh`

**V8 APIs Used:**
- `v8::CpuProfiler::StartProfiling()` - Starts CPU profiling
- `v8::CpuProfiler::StopProfiling()` - Stops and returns `v8::CpuProfile`
- `v8::CpuProfile::GetTopDownRoot()` - Gets profile tree root
- `v8::CpuProfileNode` - Iterates profile tree

**Key Features:**
- **Signal-based sampling** (Linux/macOS): Uses `SIGPROF` to sample at intervals
- **Context tracking**: Associates samples with application context via CPED (ContinuationPreservedEmbedderData) or manual context storage
- **CPU time measurement**: Tracks actual CPU time vs wall-clock time
- **GC detection**: Marks garbage collection samples separately
- **Event loop detection**: Detects when V8 profiler thread is stuck

**Class Structure:**

```cpp
class WallProfiler : public Nan::ObjectWrap {
  v8::CpuProfiler* cpuProfiler_;
  std::chrono::microseconds samplingPeriod_;
  bool useCPED_;  // Use ContinuationPreservedEmbedderData for context
  ContextPtr curContext_;  // Current profiling context
  // ... state management
};
```

**JavaScript API:**

```typescript
// Start profiling
time.start({
  durationMillis: 60000,
  intervalMicros: 1000,
  withContexts: true,
  collectCpuTime: true,
  useCPED: true  // Use V8's CPED (Node 22.7+)
});

// Stop and get profile
const profile = time.stop();

// Set context (for labeling samples)
time.setContext({ requestId: 'abc123' });
```

### Heap Profiler (Memory Allocation Profiling)

**Location**: `bindings/profilers/heap.cc`, `bindings/profilers/heap.hh`

**V8 APIs Used:**
- `v8::HeapProfiler::StartSamplingHeapProfiler(intervalBytes, stackDepth)` - Starts heap sampling
- `v8::HeapProfiler::StopSamplingHeapProfiler()` - Stops heap sampling
- `v8::HeapProfiler::GetAllocationProfile()` - Returns `v8::AllocationProfile`
- `v8::Isolate::AddNearHeapLimitCallback()` - OOM monitoring

**Key Features:**
- **Sampling-based**: Samples allocations at configurable intervals (e.g., every 512KB)
- **Stack depth control**: Limits stack trace depth for performance
- **OOM monitoring**: Automatically captures heap profile when approaching memory limit
- **External memory tracking**: Includes Node.js external memory (buffers, etc.)

**JavaScript API:**

```typescript
// Start heap profiling
heap.start(512 * 1024, 64);  // intervalBytes, stackDepth

// Get profile
const profile = await heap.profile();

// Monitor OOM
heap.monitorOutOfMemory(
  64 * 1024 * 1024,  // heapLimitExtensionSize
  3,                 // maxHeapLimitExtensionCount
  true,              // dumpHeapProfileOnStderr
  ['pprof', '-http=:8080'],  // exportCommand
  (profile) => {     // callback
    console.log('OOM detected!');
  }
);
```

### Per-Isolate Data Management

**Location**: `bindings/per-isolate-data.cc`, `bindings/per-isolate-data.hh`

Node.js supports multiple V8 isolates (e.g., worker threads). This module tracks profiler state per isolate:

```cpp
static std::unordered_map<v8::Isolate*, PerIsolateData> per_isolate_data_;
```

**Purpose:**
- Tracks which isolates have active profilers
- Manages cleanup hooks to stop profilers before isolate destruction
- Prevents crashes during V8 teardown

---

## Profile Collection

### Time Profile Collection Flow

1. **Start Profiling** (`time.start()`):
   ```typescript
   // ts/src/time-profiler.ts
   gProfiler = new TimeProfiler({...options, isMainThread});
   gProfiler.start();  // Calls native Start()
   ```

2. **Native Start** (`bindings/profilers/wall.cc`):
   ```cpp
   Result WallProfiler::StartImpl() {
     cpuProfiler_ = CreateV8CpuProfiler();
     profileId_ = cpuProfiler_->StartProfiling(
       Nan::New("pprof").ToLocalChecked(),
       includeLines_,
       withContexts_
     );
     // Install signal handler (SIGPROF) for sampling
     // Start CPU time tracking
   }
   ```

3. **Sampling** (Signal-based on Linux/macOS):
   - `SIGPROF` signal fires at `samplingPeriod_` intervals
   - Signal handler captures current stack trace
   - V8's profiler thread processes samples

4. **Stop Profiling** (`time.stop()`):
   ```cpp
   v8::CpuProfile* profile = cpuProfiler_->StopProfiling(profileId_);
   // Translate V8 profile to JS object
   // Return TimeProfileNode tree
   ```

### Heap Profile Collection Flow

1. **Start Sampling** (`heap.start()`):
   ```cpp
   isolate->GetHeapProfiler()->StartSamplingHeapProfiler(
     intervalBytes,  // e.g., 512KB
     stackDepth      // e.g., 64
   );
   ```

2. **V8 Samples Allocations**:
   - V8 internally samples allocations at the specified interval
   - Stores stack traces for sampled allocations

3. **Collect Profile** (`heap.profile()`):
   ```cpp
   v8::AllocationProfile* allocationProfile = 
     isolate->GetHeapProfiler()->GetAllocationProfile();
   // Translate to AllocationProfileNode tree
   ```

### Context Tracking

**Two Modes:**

1. **Manual Context** (`withContexts: true, useCPED: false`):
   - Stores context in a global `ContextPtr`
   - Set via `time.setContext({...})`
   - Samples include context at time of collection

2. **CPED (ContinuationPreservedEmbedderData)** (`useCPED: true`, Node 22.7+):
   - Uses V8's CPED API to store context in async context frames
   - Automatically tracks context across async boundaries
   - More accurate for async/await code

---

## Profile Serialization

### Translation: V8 Format → pprof Format

**Time Profile Translation** (`bindings/translate-time-profile.cc`):

```cpp
// Converts v8::CpuProfile → TimeProfileNode (JS object)
TimeProfile TranslateTimeProfile(
  v8::CpuProfile* profile,
  int64_t startTime,
  int64_t endTime
) {
  // Walk v8::CpuProfileNode tree
  // Extract: name, scriptName, lineNumber, hitCount, children
  // Build TimeProfileNode tree
}
```

**Heap Profile Translation** (`bindings/translate-heap-profile.cc`):

```cpp
// Converts v8::AllocationProfile → AllocationProfileNode (JS object)
AllocationProfileNode TranslateAllocationProfile(
  v8::AllocationProfile* profile
) {
  // Walk v8::AllocationProfile::Node tree
  // Extract: name, scriptName, allocations (sizeBytes, count)
  // Build AllocationProfileNode tree
}
```

### Serialization: JS Object → pprof.proto

**Location**: `ts/src/profile-serializer.ts`

Converts the V8 profile tree structure into the pprof Protocol Buffer format:

```typescript
function serializeTimeProfile(
  profile: TimeProfile,
  intervalMicros: number,
  sourceMapper?: SourceMapper,
  generateLabels?: GenerateTimeLabelsFunction
): Profile {
  // 1. Build string table (function names, file names)
  // 2. Create Function objects (name, filename, startLine)
  // 3. Create Location objects (functionId, line)
  // 4. Create Sample objects (locationId[], value[], label[])
  // 5. Build Profile proto with:
  //    - sampleType: [{type: "cpu", unit: "nanoseconds"}, ...]
  //    - sample: Sample[]
  //    - location: Location[]
  //    - function: Function[]
  //    - stringTable: string[]
}
```

**Key Data Structures:**

- **Profile** (pprof-format): Root proto message
- **Sample**: Stack trace + values (e.g., CPU time, count)
- **Location**: Function + line number
- **Function**: Function name + source file
- **StringTable**: Deduplicated strings

### Encoding: Profile → Buffer

**Location**: `ts/src/profile-encoder.ts`

```typescript
export function encode(profile: Profile): Promise<Buffer> {
  return profile.encodeAsync().then(gzipPromise);  // protobuf → gzip
}

export function encodeSync(profile: Profile): Buffer {
  return gzipSync(profile.encode());  // synchronous version
}
```

**Output Format:**
- Protocol Buffer binary format (via `pprof-format` package)
- Gzip compressed
- Can be viewed with `pprof -http=:8080 profile.pb.gz`

---

## Distribution & Prebuilds

### Prebuilt Binaries

The package uses `node-gyp-build` to load prebuilt binaries when available, falling back to compilation if needed.

**Prebuild Structure:**

```
prebuilds/
├── darwin-arm64/
│   └── node-v108.node  # Node 18 ABI
│   └── node-v115.node  # Node 20 ABI
├── darwin-x64/
├── linuxglibc-arm64/
├── linuxglibc-x64/
├── linuxmusl-arm64/    # Alpine Linux
├── linuxmusl-x64/
└── win32-x64/
```

**ABI Versions:**
- Node 18: ABI 108
- Node 20: ABI 115
- Node 22: ABI 127
- Node 24: ABI 135
- Node 25: ABI 138

### Build & Distribution Pipeline

**GitHub Actions** (`.github/workflows/build.yml`):

1. **Build Job**: Uses `Datadog/action-prebuildify` to build for multiple platforms/ABIs
2. **Publish Job**: Uploads prebuilds to npm package
3. **Release Job**: Tags releases on version branches

**Build Process:**

```bash
# For each Node version (18, 20, 22, 24, 25):
node-gyp configure rebuild --target=$VERSION --target_arch=$ARCH
# Outputs: build/stage/{platform}-{arch}/node-v{ABI}.node
# Package into: prebuilds/{platform}-{arch}/node-v{ABI}.node
```

**Loading Mechanism** (`ts/src/time-profiler-bindings.ts`):

```typescript
const findBinding = require('node-gyp-build');
const profiler = findBinding(join(__dirname, '..', '..'));
// Tries: prebuilds/{platform}-{arch}/node-v{ABI}.node
// Falls back to: build/Release/dd_pprof.node (if exists)
// Falls back to: node-gyp rebuild (if needed)
```

---

## Upstream Consumer Usage

### Primary Consumer: dd-trace-js

**Usage Pattern:**

```javascript
// packages/dd-trace/src/profiling/profilers/wall.js
const pprof = require('@datadog/pprof');

// Start wall profiler
pprof.time.start({
  durationMillis: flushIntervalMillis,
  intervalMicros: samplingIntervalMicros,
  collectCpuTime: cpuProfilingEnabled,
  withContexts: true,
  useCPED: true
});

// Set context (from span)
pprof.time.setContext({
  'service': tracer._service,
  'version': tracer._version,
  'env': tracer._env
});

// Collect profile periodically
const profile = pprof.time.stop(true);  // restart=true
const buffer = await pprof.encode(profile);

// Send to Datadog Agent
fetch('http://localhost:8126/profiling/v1/input', {
  method: 'POST',
  body: buffer
});
```

**Heap Profiler Usage:**

```javascript
// packages/dd-trace/src/profiling/profilers/space.js
pprof.heap.start(512 * 1024, 64);  // intervalBytes, stackDepth

// Collect heap profile
const profile = pprof.heap.profile();
const buffer = await pprof.encode(profile);
```

### Standalone Usage

**Command-line Profiling:**

```bash
node --require @datadog/pprof app.js
# Automatically profiles and saves: pprof-profile-${PID}.pb.gz
```

**Programmatic Usage:**

```javascript
const pprof = require('@datadog/pprof');

// Time profile
const profile = await pprof.time.profile({
  durationMillis: 10000,
  intervalMicros: 1000
});
const buf = await pprof.encode(profile);
fs.writeFileSync('wall.pb.gz', buf);

// Heap profile
pprof.heap.start(512 * 1024, 64);
const heapProfile = pprof.heap.profile();
const heapBuf = await pprof.encode(heapProfile);
fs.writeFileSync('heap.pb.gz', heapBuf);
```

---

## Codebase Conventions

### TypeScript Conventions

- **File naming**: kebab-case (e.g., `time-profiler.ts`)
- **Export style**: Named exports preferred
- **Type definitions**: Separate `.d.ts` files for native bindings
- **Style**: Google TypeScript Style (via `gts`)

### C++ Conventions

- **File naming**: kebab-case (e.g., `wall.cc`, `wall.hh`)
- **Namespace**: `dd::` for all C++ code
- **Headers**: `.hh` extension
- **Implementation**: `.cc` extension
- **Style**: Google C++ Style (via `clang-format`)

### Code Organization

- **Separation of concerns**: Native code (C++) vs JS wrapper (TypeScript)
- **Translation layer**: C++ translates V8 types → JS objects
- **Serialization layer**: JS converts JS objects → pprof proto
- **No business logic in native code**: Native code only interfaces with V8

### Error Handling

- **Native errors**: Thrown as JavaScript exceptions via `Nan::ThrowError()`
- **JS errors**: Standard `throw new Error(...)`
- **Validation**: Validate inputs in JS layer before calling native code

### Memory Management

- **V8 handles**: Use `Nan::Persistent<>` or `v8::Global<>` for long-lived handles
- **Cleanup hooks**: Register cleanup hooks for profilers to prevent crashes
- **Weak callbacks**: Use weak callbacks for GC-managed objects

---

## Testing Strategy

### Test Structure

**Location**: `ts/test/`

```
test/
├── test-time-profiler.ts      # Time profiler tests
├── test-heap-profiler.ts       # Heap profiler tests
├── test-profile-encoder.ts      # Encoding tests
├── test-profile-serializer.ts   # Serialization tests
├── test-worker-threads.ts       # Multi-isolate tests
├── check_profile.ts            # Profile validation
└── profiles-for-tests.ts       # Test data fixtures
```

### Test Types

1. **Unit Tests** (`test:js`):
   - Test individual functions
   - Mock native bindings where needed
   - Validate profile structure

2. **Integration Tests** (`test:js`):
   - Test full profiling flow
   - Verify profile contains expected functions
   - Test context tracking

3. **Native Tests** (`test:cpp`):
   - C++ unit tests (if needed)
   - Test translation functions

4. **System Tests** (`system-test/`):
   - Run actual benchmark
   - Collect profiles
   - Verify profiles contain benchmark functions
   - Test across Node.js versions (10, 12, 14, 15, 16, 18, 20, 22, 24, 25)

5. **Sanitizer Tests**:
   - **AddressSanitizer** (`test:js-asan`): Detects memory errors
   - **ThreadSanitizer** (`test:js-tsan`): Detects race conditions
   - **Valgrind** (`test:js-valgrind`): Detects memory leaks

### Test Execution

```bash
# JavaScript tests
npm test                    # Run all JS tests
npm run test:js             # Same as above
npm run test:js-asan        # With AddressSanitizer
npm run test:js-tsan        # With ThreadSanitizer
npm run test:js-valgrind    # With Valgrind

# System tests (requires Docker)
sh system-test/system_test.sh
```

### Test Coverage

- **Coverage tool**: NYC (Istanbul)
- **Coverage target**: Aim for high coverage on JS code
- **Native code**: Not covered by JS coverage tools (use sanitizers)

---

## Bun Adaptation Considerations

### Key Differences: V8 vs JavaScriptCore (Bun)

| Aspect | V8 (Node.js) | JavaScriptCore (Bun) |
|--------|-------------|---------------------|
| **Engine** | V8 (Chrome) | JavaScriptCore (Safari/WebKit) |
| **Profiling APIs** | `v8::CpuProfiler`, `v8::AllocationProfile` | JSC profiling APIs (different) |
| **Native Addons** | N-API, NAN | Bun FFI (different ABI) |
| **Build System** | node-gyp | Bun's build system (or cmake-js) |
| **Isolate Model** | Multiple isolates (workers) | Single isolate (different threading) |
| **Context APIs** | CPED (Node 22.7+) | Bun's async context (different) |

### Required Changes for Bun

#### 1. Native Bindings

**Current (V8):**
```cpp
#include <v8-profiler.h>
v8::CpuProfiler* profiler = isolate->GetCpuProfiler();
profiler->StartProfiling(...);
```

**Bun (JSC):**
- Need to use JavaScriptCore's profiling APIs
- JSC has different profiling mechanisms (may need to use `--inspect` protocol or JSC internals)
- Bun may expose profiling via FFI or built-in APIs

#### 2. Build System

**Current:**
- `node-gyp` + `binding.gyp`
- Prebuilds for Node.js ABIs

**Bun:**
- May need `cmake-js` or Bun's native build system
- Prebuilds for Bun's ABI (if stable)
- Or use Bun FFI for dynamic loading

#### 3. Module Loading

**Current:**
```typescript
const findBinding = require('node-gyp-build');
const profiler = findBinding(join(__dirname, '..', '..'));
```

**Bun:**
- May need Bun FFI or native module loader
- Or use Bun's built-in profiling if available

#### 4. Profile Format Translation

**Current:**
- V8 `CpuProfile` → `TimeProfileNode` → pprof `Profile`
- V8 `AllocationProfile` → `AllocationProfileNode` → pprof `Profile`

**Bun:**
- JSC profile format → `TimeProfileNode` → pprof `Profile`
- JSC heap snapshot → `AllocationProfileNode` → pprof `Profile`
- Translation layer needs to adapt to JSC's profile structure

#### 5. Context Tracking

**Current:**
- CPED (Node 22.7+) or manual context storage
- Uses V8's async context frames

**Bun:**
- Bun's async context API (may differ)
- May need different context storage mechanism

### Implementation Strategy

1. **Runtime Detection**:
   ```typescript
   const isBun = typeof Bun !== 'undefined';
   if (isBun) {
     // Load Bun-specific implementation
   } else {
     // Load V8/Node.js implementation
   }
   ```

2. **Conditional Compilation**:
   - Use build-time flags to compile for Bun vs Node.js
   - Or create separate packages: `@datadog/pprof-node` and `@datadog/pprof-bun`

3. **API Compatibility**:
   - Keep the same JavaScript API (`pprof.time.profile()`, etc.)
   - Hide runtime differences behind the API

4. **Gradual Migration**:
   - Start with shims (no-op implementations)
   - Add real profiling as Bun APIs become available
   - Test with Bun's built-in profiler if available

### Bun-Specific APIs to Investigate

- **Bun Profiler**: Check if Bun exposes profiling APIs
- **Bun FFI**: For loading native code
- **Bun JSC Bindings**: Direct JSC API access (if available)
- **Bun Inspector**: Chrome DevTools Protocol support (may provide profiling data)

---

## Complete API Reference

### Public API Surface

The package exports a single main object with two profiler sub-objects:

```typescript
import pprof from '@datadog/pprof';

// Time profiler
pprof.time.*
// Heap profiler
pprof.heap.*
// Utilities
pprof.encode()
pprof.encodeSync()
pprof.SourceMapper
pprof.setLogger()
pprof.getNativeThreadId()
```

### Time Profiler API

#### `pprof.time.start(options: TimeProfilerOptions): void`

Starts CPU/wall-clock profiling.

**Parameters:**
```typescript
interface TimeProfilerOptions {
  durationMillis?: number;      // Default: 60000 (60s)
  intervalMicros?: number;     // Default: 1000 (1ms)
  sourceMapper?: SourceMapper; // Optional source map resolver
  lineNumbers?: boolean;        // Default: false
  withContexts?: boolean;       // Default: false
  workaroundV8Bug?: boolean;    // Default: true
  collectCpuTime?: boolean;     // Default: false
  collectAsyncId?: boolean;     // Default: false
  useCPED?: boolean;            // Default: false (Node 22.7+)
}
```

**Throws:** `Error` if profiler is already started

**Example:**
```typescript
pprof.time.start({
  durationMillis: 30000,
  intervalMicros: 500,
  withContexts: true,
  collectCpuTime: true
});
```

#### `pprof.time.stop(restart?: boolean, generateLabels?: Function, lowCardinalityLabels?: string[]): TimeProfile`

Stops profiling and returns the collected profile.

**Parameters:**
- `restart` (boolean, default: false): If true, restarts profiling after stopping
- `generateLabels` (Function, optional): Callback to generate labels per sample
- `lowCardinalityLabels` (string[], optional): List of label keys to treat as low-cardinality

**Returns:** `TimeProfile` object with `startTime`, `endTime`, `topDownRoot` (TimeProfileNode tree)

**Throws:** `Error` if profiler is not started

**Example:**
```typescript
const profile = pprof.time.stop(false, ({node, context}) => {
  return { service: 'my-service', version: '1.0.0' };
});
```

#### `pprof.time.profile(options?: TimeProfilerOptions): Promise<TimeProfile>`

Convenience method: starts profiling, waits for duration, then stops and returns profile.

**Example:**
```typescript
const profile = await pprof.time.profile({
  durationMillis: 10000,
  intervalMicros: 1000
});
```

#### `pprof.time.setContext(context?: object): void`

Sets the current profiling context (for labeling samples).

**Example:**
```typescript
pprof.time.setContext({
  requestId: 'abc123',
  userId: 'user456'
});
```

#### `pprof.time.getContext(): object | undefined`

Gets the current profiling context.

#### `pprof.time.getState(): Uint32Array`

Returns internal profiler state (sample count, etc.). Used for monitoring.

**Returns:** `Uint32Array` with `[sampleCount, ...]`

#### `pprof.time.getMetrics(): TimeProfilerMetrics`

Returns async context metrics.

**Returns:**
```typescript
{
  usedAsyncContextCount: number;
  totalAsyncContextCount: number;
}
```

#### `pprof.time.isStarted(): boolean`

Returns whether the profiler is currently running.

#### `pprof.time.v8ProfilerStuckEventLoopDetected(): number`

Returns detection status for V8 profiler stuck event loop bug.
- `0`: No issue detected
- `1`: Possible issue
- `2`: Issue detected for certain

#### `pprof.time.constants`

Constants object:
- `kSampleCount`: Index of sample count in state array
- `GARBAGE_COLLECTION_FUNCTION_NAME`: Name for GC samples
- `NON_JS_THREADS_FUNCTION_NAME`: Name for non-JS thread samples

### Heap Profiler API

#### `pprof.heap.start(intervalBytes: number, stackDepth: number): void`

Starts heap allocation profiling.

**Parameters:**
- `intervalBytes`: Average bytes between samples (e.g., `512 * 1024` for 512KB)
- `stackDepth`: Maximum stack depth for samples (e.g., `64`)

**Throws:** `Error` if already started or parameters differ from previous start

**Example:**
```typescript
pprof.heap.start(512 * 1024, 64);
```

#### `pprof.heap.stop(): void`

Stops heap profiling.

#### `pprof.heap.profile(ignoreSamplePath?: string, sourceMapper?: SourceMapper, generateLabels?: Function): Profile`

Collects and returns a heap profile in pprof format.

**Parameters:**
- `ignoreSamplePath`: Optional path prefix to ignore in samples
- `sourceMapper`: Optional source map resolver
- `generateLabels`: Optional callback to generate labels

**Returns:** `Profile` (pprof-format Profile object)

**Throws:** `Error` if profiler is not started

**Example:**
```typescript
const profile = pprof.heap.profile(
  undefined,
  sourceMapper,
  ({node}) => ({ service: 'my-service' })
);
```

#### `pprof.heap.v8Profile(): AllocationProfileNode`

Returns heap profile in V8's native format (not pprof).

**Returns:** `AllocationProfileNode` tree structure

#### `pprof.heap.convertProfile(rootNode: AllocationProfileNode, ...): Profile`

Converts V8 allocation profile format to pprof Profile format.

#### `pprof.heap.monitorOutOfMemory(...): void`

Monitors for out-of-memory conditions and triggers callbacks.

**Parameters:**
```typescript
monitorOutOfMemory(
  heapLimitExtensionSize: number,        // Bytes to extend heap
  maxHeapLimitExtensionCount: number,    // Max extensions
  dumpHeapProfileOnStderr: boolean,      // Dump on stderr
  exportCommand?: string[],              // Command to run on OOM
  callback?: NearHeapLimitCallback,      // Callback function
  callbackMode?: number                   // CallbackMode.Async | .Interrupt | .Both
)
```

**Example:**
```typescript
pprof.heap.monitorOutOfMemory(
  64 * 1024 * 1024,  // 64MB extension
  3,                 // Max 3 extensions
  true,              // Dump on stderr
  ['pprof', '-http=:8080'],
  (profile) => {
    console.error('OOM detected!');
  },
  pprof.heap.CallbackMode.Async
);
```

#### `pprof.heap.CallbackMode`

Enum for OOM callback modes:
- `CallbackMode.Async = 1`: Callback invoked asynchronously
- `CallbackMode.Interrupt = 2`: Callback invoked via RequestInterrupt
- `CallbackMode.Both = 3`: Both modes

### Utility APIs

#### `pprof.encode(profile: Profile): Promise<Buffer>`

Encodes a Profile to pprof protobuf format (gzipped).

**Returns:** `Promise<Buffer>` - Gzipped protobuf binary

#### `pprof.encodeSync(profile: Profile): Buffer`

Synchronous version of `encode()`.

#### `pprof.SourceMapper`

Class for resolving source maps. Used to map minified code locations to original source.

**Example:**
```typescript
const mapper = new pprof.SourceMapper('/path/to/sourcemaps');
const profile = pprof.time.profile({ sourceMapper: mapper });
```

#### `pprof.setLogger(logger: Logger): void`

Sets a custom logger for the package.

**Logger Interface:**
```typescript
interface Logger {
  error(...args: any[]): void;
  warn(...args: any[]): void;
  info(...args: any[]): void;
  debug(...args: any[]): void;
}
```

#### `pprof.getNativeThreadId(): number`

Returns the OS-level thread ID of the current thread.

### Type Definitions

**TimeProfile:**
```typescript
interface TimeProfile {
  startTime: number;        // nanoseconds
  endTime: number;          // nanoseconds
  topDownRoot: TimeProfileNode;
  hasCpuTime?: boolean;
  nonJSThreadsCpuTime?: number;
}
```

**TimeProfileNode:**
```typescript
interface TimeProfileNode extends ProfileNode {
  hitCount: number;
  contexts?: TimeProfileNodeContext[];
}

interface ProfileNode {
  name?: string;
  scriptName: string;
  scriptId?: number;
  lineNumber?: number;
  columnNumber?: number;
  children: ProfileNode[];
}

interface TimeProfileNodeContext {
  context?: object;
  timestamp: bigint;  // microseconds since epoch
  cpuTime?: number;   // nanoseconds
  asyncId?: number;
}
```

**AllocationProfileNode:**
```typescript
interface AllocationProfileNode extends ProfileNode {
  allocations: Allocation[];
}

interface Allocation {
  sizeBytes: number;
  count: number;
}
```

---

## dd-trace-js Integration Details (Actual Usage Analysis)

This section documents the **actual usage patterns** discovered by analyzing the dd-trace-js codebase (v5.x+). Understanding these patterns is critical for implementing Bun support.

### Architecture Overview

dd-trace-js uses a modular profiler architecture:

```
┌─────────────────────────────────────────────────────────────┐
│                    profiler.js (Main)                        │
│  - Orchestrates profilers, handles collection/export         │
│  - Sets up SourceMapper and logger                           │
│  - Manages collection intervals and compression              │
└─────────────────────────────────────────────────────────────┘
              │                    │                    │
              ▼                    ▼                    ▼
┌─────────────────┐  ┌─────────────────┐  ┌─────────────────┐
│   wall.js       │  │   space.js      │  │   events.js     │
│   (Wall/CPU)    │  │   (Heap)        │  │   (Timeline)    │
└─────────────────┘  └─────────────────┘  └─────────────────┘
              │                    │
              ▼                    ▼
┌───────────────────────────────────────────────────────────┐
│                    shared.js                               │
│  - Thread labels, encoding utilities, constants            │
└───────────────────────────────────────────────────────────┘
              │
              ▼
┌───────────────────────────────────────────────────────────┐
│                    @datadog/pprof                          │
│  - Native profiling bindings                               │
└───────────────────────────────────────────────────────────┘
```

### Integration Points (Actual Code Analysis)

#### 1. Wall Profiler (`packages/dd-trace/src/profiling/profilers/wall.js`)

The `NativeWallProfiler` class is the most complex consumer of pprof APIs.

**Initialization and Start:**
```javascript
// lazy-loaded at start time
this.#pprof = require('@datadog/pprof')
kSampleCount = this.#pprof.time.constants.kSampleCount

// start profiling with all options
this.#pprof.time.start({
  collectCpuTime: this.#cpuProfilingEnabled,
  durationMillis: this.#flushIntervalMillis,
  intervalMicros: this.#samplingIntervalMicros,
  lineNumbers: false,
  sourceMapper: this.#mapper,
  useCPED: this.#asyncContextFrameEnabled,
  withContexts: this.#withContexts,
  workaroundV8Bug: this.#v8ProfilerBugWorkaroundEnabled
})
```

**Context Tracking (Critical for APM integration):**
```javascript
// with async context frame (CPED) - simpler path
this.#pprof.time.setContext(sampleContext)

// without async context frame - optimized path with holder object
const sampleCount = this._profilerState[kSampleCount]
if (sampleCount !== this._lastSampleCount) {
  this._lastSampleCount = sampleCount
  const context = this._currentContext.ref
  this.#setNewContext()
  updateContext(context)
}
this._currentContext.ref = sampleContext
```

**State Monitoring (for sample count tracking):**
```javascript
this._profilerState = this.#pprof.time.getState()
// profilerState[kSampleCount] is checked to detect new samples
```

**Metrics Collection (for telemetry):**
```javascript
const { totalAsyncContextCount, usedAsyncContextCount } = this.#pprof.time.getMetrics()
```

**Stop and Collect:**
```javascript
// lowCardinalityLabels for deduplication optimization
const lowCardinalityLabels = Object.keys(getThreadLabels())
lowCardinalityLabels.push(TRACE_ENDPOINT_LABEL)

// stop with restart flag and label generator callback
const profile = this.#pprof.time.stop(restart, this.#boundGenerateLabels, lowCardinalityLabels)

// V8 bug detection
const v8BugDetected = this.#pprof.time.v8ProfilerStuckEventLoopDetected()
if (v8BugDetected !== 0) {
  this.#reportV8bug(v8BugDetected === 1)  // 1 = maybe, 2 = certain
}
```

**Label Generation (critical callback signature):**
```javascript
_generateLabels ({ node, context }) {
  // special handling for non-JS threads
  if (node.name === this.#pprof.time.constants.NON_JS_THREADS_FUNCTION_NAME) {
    return getNonJSThreadsLabels()
  }

  if (context == null) {
    return getThreadLabels()
  }

  const labels = { ...getThreadLabels() }

  // timeline timestamp (context.timestamp is microseconds, emit nanos)
  if (this.#timelineEnabled) {
    labels[END_TIMESTAMP_LABEL] = context.timestamp * 1000n  // bigint!
  }

  // async ID tracking
  const asyncId = context.asyncId
  if (asyncId !== undefined && asyncId !== -1) {
    labels['async id'] = asyncId
  }

  // context extraction differs with/without CPED
  const ref = this.#asyncContextFrameEnabled ? context.context : context.context?.ref
  
  // span correlation labels
  const { spanId, rootSpanId, webTags, endpoint } = ref
  if (spanId !== undefined) labels[SPAN_ID_LABEL] = toBigInt(spanId)
  if (rootSpanId !== undefined) labels[LOCAL_ROOT_SPAN_ID_LABEL] = toBigInt(rootSpanId)
  // ... endpoint handling
  
  return labels
}
```

#### 2. Space Profiler (`packages/dd-trace/src/profiling/profilers/space.js`)

The `NativeSpaceProfiler` class is simpler but has critical OOM monitoring.

**Start with OOM Monitoring:**
```javascript
const STACK_DEPTH = 64

this.#pprof = require('@datadog/pprof')
this.#pprof.heap.start(this.#samplingInterval, STACK_DEPTH)

if (this.#oomMonitoring.enabled) {
  const strategies = this.#oomMonitoring.exportStrategies
  this.#pprof.heap.monitorOutOfMemory(
    this.#oomMonitoring.heapLimitExtensionSize,
    this.#oomMonitoring.maxHeapExtensionCount,
    strategies.includes(oomExportStrategies.LOGS),
    strategies.includes(oomExportStrategies.PROCESS) ? this.#oomMonitoring.exportCommand : [],
    // OOM callback - receives already-serialized profile
    (profile) => nearOOMCallback(this.type, this.#pprof.encodeSync(profile), this.getInfo()),
    strategiesToCallbackMode(strategies, this.#pprof.heap.CallbackMode)
  )
}
```

**Profile Collection:**
```javascript
const profile = this.#pprof.heap.profile(undefined, this.#mapper, getThreadLabels)
// profile is already in pprof format, ready for encoding
```

**Stop:**
```javascript
this.#pprof.heap.stop()
```

#### 3. Shared Utilities (`packages/dd-trace/src/profiling/profilers/shared.js`)

**Thread ID for Labels:**
```javascript
function getThreadLabels () {
  const pprof = require('@datadog/pprof')
  const nativeThreadId = pprof.getNativeThreadId()
  return {
    [THREAD_NAME_LABEL]: eventLoopThreadName,
    [THREAD_ID_LABEL]: `${threadId}`,
    [OS_THREAD_ID_LABEL]: `${nativeThreadId}`
  }
}
```

**Profile Encoding:**
```javascript
function encodeProfileAsync (profile) {
  // profile.encodeAsync() comes from pprof-format, not @datadog/pprof
  return profile.encodeAsync().then(Buffer.from)
}
```

#### 4. Main Profiler (`packages/dd-trace/src/profiling/profiler.js`)

**Logger and SourceMapper Setup:**
```javascript
const { setLogger, SourceMapper } = require('@datadog/pprof')
setLogger(config.logger)

mapper = await maybeSourceMap(config.sourceMap, SourceMapper, config.debugSourceMaps)
```

**SourceMapper Creation:**
```javascript
function maybeSourceMap (sourceMap, SourceMapper, debug) {
  if (!sourceMap) return
  return SourceMapper.create([
    process.cwd()
  ], debug)
}
```

#### 5. CLI Exporter (`packages/dd-trace/src/profiling/exporter_cli.js`)

Used for OOM profile export via subprocess:

```javascript
const { SourceMapper, heap, encode } = require('@datadog/pprof')

async function exportProfile (urls, tags, profileType, profile) {
  let mapper
  try {
    mapper = await SourceMapper.create([process.cwd()])
  } catch (err) {
    logger.error(err)
  }

  // heap.convertProfile for CLI export path
  const encodedProfile = await encode(heap.convertProfile(profile, undefined, mapper))
  // ... export logic
}
```

### Required API Contract (Verified from Actual Usage)

Based on the actual code analysis, here are the **exact** API requirements:

#### Time Profiler APIs

| API | Signature | Usage | Critical |
|-----|-----------|-------|----------|
| `time.start(options)` | `{ collectCpuTime, durationMillis, intervalMicros, lineNumbers, sourceMapper, useCPED, withContexts, workaroundV8Bug }` | Start profiling | ✅ |
| `time.stop(restart, generateLabels, lowCardinalityLabels)` | `(boolean, Function, string[]) → TimeProfile` | Stop and optionally restart | ✅ |
| `time.setContext(context)` | `(object \| undefined) → void` | Set sample context | ✅ |
| `time.getState()` | `() → Uint32Array` | Access profiler state | ✅ |
| `time.getMetrics()` | `() → { totalAsyncContextCount, usedAsyncContextCount }` | Telemetry metrics | ⚠️ |
| `time.v8ProfilerStuckEventLoopDetected()` | `() → 0 \| 1 \| 2` | Bug detection | ⚠️ |
| `time.constants.kSampleCount` | `number` | State array index | ✅ |
| `time.constants.NON_JS_THREADS_FUNCTION_NAME` | `string` | Special node detection | ⚠️ |

#### Heap Profiler APIs

| API | Signature | Usage | Critical |
|-----|-----------|-------|----------|
| `heap.start(intervalBytes, stackDepth)` | `(number, number) → void` | Start heap sampling | ✅ |
| `heap.stop()` | `() → void` | Stop heap sampling | ✅ |
| `heap.profile(ignorePath, sourceMapper, generateLabels)` | `(string?, SourceMapper?, Function?) → Profile` | Get profile | ✅ |
| `heap.monitorOutOfMemory(...)` | `(size, count, logs, cmd, callback, mode) → void` | OOM monitoring | ✅ |
| `heap.convertProfile(profile, ignorePath, sourceMapper)` | `(object, string?, SourceMapper?) → Profile` | Convert V8 format | ⚠️ |
| `heap.CallbackMode` | `{ Async, Interrupt, Both }` | Enum | ✅ |

#### Utility APIs

| API | Signature | Usage | Critical |
|-----|-----------|-------|----------|
| `getNativeThreadId()` | `() → number` | OS thread ID | ✅ |
| `setLogger(logger)` | `(Logger) → void` | Set package logger | ✅ |
| `SourceMapper` | Class | Source map resolution | ✅ |
| `SourceMapper.create(paths, debug)` | Static factory | Create mapper | ✅ |
| `encode(profile)` | `(Profile) → Promise<Buffer>` | Async encoding | ✅ |
| `encodeSync(profile)` | `(Profile) → Buffer` | Sync encoding | ✅ |

### Label Generator Callback Contract

The `generateLabels` callback passed to `time.stop()` receives:

```typescript
interface GenerateLabelArgs {
  node: {
    name: string;          // function name
    scriptName: string;    // file path
    lineNumber?: number;
    columnNumber?: number;
  };
  context: {
    timestamp: bigint;     // microseconds since epoch
    cpuTime?: number;      // nanoseconds
    asyncId?: number;      // async context ID (-1 if unavailable)
    context?: object;      // user-set context (varies by CPED mode)
  } | null;
}

// return type
type Labels = Record<string, string | number | bigint>;
```

### Context Storage Modes

dd-trace uses two distinct context tracking modes:

**1. With Async Context Frame (CPED, Node 22.7+):**
- Context stored directly in V8's async context frame
- `context.context` contains the user-set context directly
- More accurate for async/await code

**2. Without Async Context Frame (Legacy):**
- Uses holder object pattern for optimization
- `context.context.ref` contains the actual context
- Requires detecting sample count changes to create new holders

### OOM Monitoring Strategies

The OOM monitoring supports multiple export strategies:

```javascript
const oomExportStrategies = {
  PROCESS: 'process',      // spawn subprocess for export
  ASYNC_CALLBACK: 'async', // async callback (may fail near OOM)
  LOGS: 'logs'             // dump to stderr
}
```

### Bun Runtime Detection

dd-trace already has Bun detection that **disables profiling**:

```javascript
// from config.js
const { isBun } = require('../utils/runtime')

if (isBun) {
  this.enabled = false
  this.logger.warn(
    'Profiling is not supported on Bun runtime. We are adding support for Bun soon.'
  )
  return
}
```

This is the code path we need to modify to enable Bun profiling.

### Configuration Options Affecting pprof

| Config Option | Env Variable | Affects |
|--------------|--------------|---------|
| `samplingInterval` | `DD_PROFILING_UPLOAD_PERIOD` | `time.start({ intervalMicros })` |
| `heapSamplingInterval` | `DD_PROFILING_HEAP_SAMPLING_INTERVAL` | `heap.start(interval)` |
| `cpuProfilingEnabled` | `DD_PROFILING_CPU_ENABLED` | `time.start({ collectCpuTime })` |
| `asyncContextFrameEnabled` | `DD_PROFILING_ASYNC_CONTEXT_FRAME_ENABLED` | `time.start({ useCPED })` |
| `v8ProfilerBugWorkaroundEnabled` | `DD_PROFILING_V8_PROFILER_BUG_WORKAROUND` | `time.start({ workaroundV8Bug })` |
| `codeHotspotsEnabled` | `DD_PROFILING_CODEHOTSPOTS_ENABLED` | Context tracking |
| `endpointCollectionEnabled` | `DD_PROFILING_ENDPOINT_COLLECTION_ENABLED` | Context tracking |
| `timelineEnabled` | `DD_PROFILING_TIMELINE_ENABLED` | `withContexts` flag |
| `oomMonitoring.*` | `DD_PROFILING_EXPERIMENTAL_OOM_*` | `heap.monitorOutOfMemory()` |

### Integration Testing Requirements

For Bun compatibility, test these specific scenarios:

**1. Continuous Profiling with Restart:**
```javascript
pprof.time.start({ durationMillis: 60000, intervalMicros: 1000 })
// wait
const p1 = pprof.time.stop(true, generateLabels)  // restart=true
// wait
const p2 = pprof.time.stop(true, generateLabels)  // restart=true
// profiles p1 and p2 should be valid
```

**2. Context Propagation:**
```javascript
pprof.time.start({ withContexts: true, useCPED: true })
pprof.time.setContext({ spanId: '123', rootSpanId: '456' })
await asyncOperation()
const profile = pprof.time.stop(false, ({ context }) => {
  // context should contain spanId and rootSpanId
  return context?.context ? { 'span id': context.context.spanId } : {}
})
```

**3. State Tracking:**
```javascript
const state = pprof.time.getState()
const kSampleCount = pprof.time.constants.kSampleCount
const initialCount = state[kSampleCount]
// trigger samples
expect(state[kSampleCount]).toBeGreaterThan(initialCount)
```

**4. OOM Callback:**
```javascript
let oomCalled = false
pprof.heap.start(512 * 1024, 64)
pprof.heap.monitorOutOfMemory(
  64 * 1024 * 1024,
  3,
  false,
  [],
  (profile) => { oomCalled = true },
  pprof.heap.CallbackMode.Async
)
// trigger near-OOM condition
expect(oomCalled).toBe(true)
```

**5. Profile Encoding:**
```javascript
const profile = pprof.heap.profile(undefined, mapper, () => ({ thread: 'main' }))
const syncBuffer = pprof.encodeSync(profile)
const asyncBuffer = await pprof.encode(profile)
expect(syncBuffer).toBeInstanceOf(Buffer)
expect(asyncBuffer).toBeInstanceOf(Buffer)
```

---

## File-by-File Reference

### Native Code (C++)

| File | Purpose | Key Functions | Dependencies |
|------|---------|---------------|--------------|
| `bindings/binding.cc` | Module entry point | `NODE_MODULE_INIT`, `GetNativeThreadId` | NAN, V8 |
| `bindings/profilers/wall.cc` | CPU profiler implementation | `StartImpl`, `StopImpl`, `SetContext`, `GetContext` | V8 CpuProfiler, SIGPROF |
| `bindings/profilers/wall.hh` | CPU profiler class definition | `WallProfiler` class | V8 profiler headers |
| `bindings/profilers/heap.cc` | Heap profiler implementation | `StartSamplingHeapProfiler`, `GetAllocationProfile`, `MonitorOutOfMemory` | V8 HeapProfiler |
| `bindings/profilers/heap.hh` | Heap profiler class definition | `HeapProfiler` static methods | V8 profiler headers |
| `bindings/translate-time-profile.cc` | V8 CpuProfile → JS object | `TranslateTimeProfile` | V8 CpuProfile API |
| `bindings/translate-heap-profile.cc` | V8 AllocationProfile → JS object | `TranslateAllocationProfile` | V8 AllocationProfile API |
| `bindings/per-isolate-data.cc` | Per-isolate state management | `PerIsolateData::For` | Node.js isolate hooks |
| `bindings/thread-cpu-clock.cc` | OS CPU time measurement | `ThreadCpuClock`, `ProcessCpuClock` | Platform-specific APIs |
| `bindings/contexts.hh` | Context tracking utilities | Context storage/retrieval | V8 handles |
| `bindings/defer.hh` | RAII helpers | Defer pattern | C++ standard library |

### TypeScript Code

| File | Purpose | Key Exports | Dependencies |
|------|---------|-------------|--------------|
| `ts/src/index.ts` | Public API entry point | `time`, `heap`, `encode`, `SourceMapper` | All other modules |
| `ts/src/time-profiler.ts` | Time profiler wrapper | `start`, `stop`, `profile`, `setContext` | time-profiler-bindings |
| `ts/src/heap-profiler.ts` | Heap profiler wrapper | `start`, `stop`, `profile`, `monitorOutOfMemory` | heap-profiler-bindings |
| `ts/src/time-profiler-bindings.ts` | Native binding loader | `TimeProfiler`, `constants`, `getNativeThreadId` | node-gyp-build |
| `ts/src/heap-profiler-bindings.ts` | Native binding loader | `startSamplingHeapProfiler`, etc. | node-gyp-build |
| `ts/src/profile-serializer.ts` | V8 format → pprof proto | `serializeTimeProfile`, `serializeHeapProfile` | pprof-format |
| `ts/src/profile-encoder.ts` | Profile encoding | `encode`, `encodeSync` | pprof-format, zlib |
| `ts/src/v8-types.ts` | Type definitions | `TimeProfile`, `TimeProfileNode`, `AllocationProfileNode` | None |
| `ts/src/sourcemapper/sourcemapper.ts` | Source map resolution | `SourceMapper` class | source-map |
| `ts/src/logger.ts` | Logging interface | `setLogger`, `Logger` interface | None |

---

## Performance Characteristics

### Overhead

**Time Profiler:**
- **Sampling overhead**: ~1-5% CPU when sampling at 1ms intervals
- **Memory overhead**: ~10-50MB for profile data (depends on duration)
- **Signal handling**: Minimal overhead on Linux/macOS (SIGPROF)
- **Context tracking**: ~2-5% additional overhead with CPED enabled

**Heap Profiler:**
- **Sampling overhead**: ~0.5-2% CPU when sampling every 512KB
- **Memory overhead**: ~5-20MB for allocation profile tree
- **Stack depth impact**: Deeper stacks = more memory, minimal CPU impact

### Limitations

1. **Platform Support:**
   - Signal-based sampling (SIGPROF) only works on Linux/macOS
   - Windows uses different mechanism (lower accuracy)
   - CPED only available on Node.js 22.7+

2. **Profile Size:**
   - Large profiles can be 100MB+ uncompressed
   - Compression (gzip) typically reduces by 10-20x
   - Very long profiles may cause memory issues

3. **Sampling Rate:**
   - Minimum interval: ~100 microseconds (practical limit)
   - Very high rates (>10kHz) can cause significant overhead
   - Recommended: 1-10ms for most use cases

4. **Thread Safety:**
   - Profiler is per-isolate (worker threads have separate profilers)
   - Context setting is not thread-safe (should be done from main thread)
   - Profile collection should be done from main thread

---

## Threading and Isolate Model

### Node.js Isolate Model

Node.js uses V8 isolates for worker threads:
- Each worker thread has its own V8 isolate
- Main thread has the primary isolate
- Profilers are per-isolate (managed via `PerIsolateData`)

### Profiler Behavior in Workers

**Time Profiler:**
- Each worker can have its own profiler instance
- Profiles are collected per-isolate
- Context is isolated per worker
- CPU time tracking is per-thread

**Heap Profiler:**
- Heap profiler is per-isolate
- OOM monitoring is per-isolate
- Allocation profiles are per-isolate

### Worker Thread Example

```typescript
// Main thread
pprof.time.start({...});

// Worker thread
const {Worker} = require('worker_threads');
const worker = new Worker('./worker.js');

// Worker.js
// Profiler state is separate - worker needs its own profiler
// if profiling is needed in worker
```

---

## Error Scenarios and Handling

### Common Errors

1. **"Wall profiler is already started"**
   - **Cause**: Calling `time.start()` twice without stopping
   - **Solution**: Call `time.stop()` first, or check `time.isStarted()`

2. **"Wall profiler is not started"**
   - **Cause**: Calling `time.stop()` or other methods before starting
   - **Solution**: Always call `time.start()` first

3. **"Heap profiler is not enabled"**
   - **Cause**: Calling `heap.profile()` before `heap.start()`
   - **Solution**: Call `heap.start()` first

4. **Native binding load failure**
   - **Cause**: Missing prebuild or build failure
   - **Solution**: Ensure prebuilds exist or run `npm rebuild`

5. **V8 profiler stuck event loop**
   - **Cause**: V8 bug where profiler thread gets stuck
   - **Detection**: `time.v8ProfilerStuckEventLoopDetected() > 0`
   - **Solution**: Profiler automatically restarts (if `workaroundV8Bug: true`)

### Error Handling Patterns

**Native Code:**
```cpp
// Errors thrown as JS exceptions
Nan::ThrowError("Error message");
return;  // Must return after throwing
```

**TypeScript Code:**
```typescript
// Validation before native call
if (!gProfiler) {
  throw new Error('Wall profiler is not started');
}
```

---

## Version Compatibility Matrix

### Node.js Version Support

| Node.js Version | ABI Version | Status | Notes |
|----------------|-------------|--------|-------|
| 16.x | 93 | ✅ Supported | Minimum version |
| 18.x | 108 | ✅ Supported | LTS |
| 20.x | 115 | ✅ Supported | LTS |
| 22.x | 127 | ✅ Supported | CPED available (22.7+) |
| 24.x | 135 | ✅ Supported | Latest |
| 25.x | 138 | ✅ Supported | Canary |

### Platform Support

| Platform | Architecture | Prebuilds | Notes |
|----------|--------------|-----------|-------|
| Linux (glibc) | x64, arm64 | ✅ | Full support |
| Linux (musl) | x64, arm64 | ✅ | Alpine Linux |
| macOS | x64, arm64 | ✅ | Full support |
| Windows | x64 | ✅ | Limited signal support |

### Feature Availability by Version

| Feature | Node 16 | Node 18 | Node 20 | Node 22.7+ | Node 24+ |
|---------|---------|---------|--------|------------|----------|
| Time Profiling | ✅ | ✅ | ✅ | ✅ | ✅ |
| Heap Profiling | ✅ | ✅ | ✅ | ✅ | ✅ |
| CPED Context | ❌ | ❌ | ❌ | ✅ | ✅ |
| Async ID Collection | ❌ | ❌ | ❌ | ❌ | ✅ |
| Line Numbers | ✅ | ✅ | ✅ | ✅ | ✅ |

---

## Build Artifacts

### Native Module

**Output Location:** `build/Release/dd_pprof.node`

**File Size:** ~500KB - 2MB (platform-dependent)

**Dependencies:**
- V8 symbols (linked at runtime)
- Node.js ABI (must match Node version)
- Platform libraries (libc, pthread, etc.)

### Prebuilds

**Structure:**
```
prebuilds/
└── {platform}-{arch}/
    └── node-v{ABI}.node
```

**Naming Convention:**
- Platform: `darwin`, `linuxglibc`, `linuxmusl`, `win32`
- Architecture: `x64`, `arm64`
- ABI: `v108`, `v115`, `v127`, `v135`, `v138`

**Example:**
```
prebuilds/darwin-arm64/node-v108.node  # Node 18 on macOS ARM
prebuilds/linuxglibc-x64/node-v115.node  # Node 20 on Linux x64
```

### TypeScript Output

**Output Location:** `out/src/`

**Files:**
- `*.js` - Compiled JavaScript
- `*.d.ts` - Type definitions
- `*.js.map` - Source maps

---

## Migration Checklist for Bun

### Phase 1: API Compatibility (Shim)

- [ ] Create runtime detection (`typeof Bun !== 'undefined'`)
- [ ] Implement no-op shims for all public APIs
- [ ] Ensure API signatures match exactly
- [ ] Test with dd-trace-js (should work but no profiling data)

### Phase 2: Build System

- [ ] Research Bun's native module system
- [ ] Set up build configuration (cmake-js or Bun's system)
- [ ] Create Bun-specific prebuild structure
- [ ] Test module loading in Bun

### Phase 3: Profiling Implementation

- [ ] Research JavaScriptCore profiling APIs
- [ ] Investigate Bun's built-in profiler (if available)
- [ ] Implement time profiler using JSC/Bun APIs
- [ ] Implement heap profiler using JSC/Bun APIs
- [ ] Test profile collection and format

### Phase 4: Translation Layer

- [ ] Understand JSC profile format
- [ ] Implement JSC → TimeProfileNode translation
- [ ] Implement JSC → AllocationProfileNode translation
- [ ] Test translation accuracy

### Phase 5: Context Tracking

- [ ] Research Bun's async context API
- [ ] Implement context storage mechanism
- [ ] Test context propagation across async boundaries
- [ ] Ensure compatibility with CPED-like behavior

### Phase 6: Integration Testing

- [ ] Test with dd-trace-js
- [ ] Verify all integration points work
- [ ] Test OOM monitoring
- [ ] Test worker threads (if Bun supports)
- [ ] Performance benchmarking

### Phase 7: Distribution

- [ ] Set up prebuild pipeline for Bun
- [ ] Create Bun-specific package structure
- [ ] Document Bun-specific requirements
- [ ] Publish to npm

### Critical APIs to Implement

Based on actual dd-trace-js usage analysis:

**Phase 1 - Minimum Viable (for dd-trace compatibility):**

| API | Priority | Bun Difficulty | Notes |
|-----|----------|----------------|-------|
| `time.start(options)` | P0 | High | Need JSC profiler equivalent |
| `time.stop(restart, generateLabels, lowCardinalityLabels)` | P0 | High | Full signature required |
| `time.setContext(context)` | P0 | Medium | Need Bun's async context mechanism |
| `time.getState()` | P0 | Medium | Returns Uint32Array with sample count |
| `time.constants.kSampleCount` | P0 | Low | Just an index constant |
| `heap.start(intervalBytes, stackDepth)` | P0 | High | Need JSC heap sampling |
| `heap.stop()` | P0 | Medium | |
| `heap.profile(ignorePath, sourceMapper, generateLabels)` | P0 | Medium | |
| `encode(profile)` | P0 | Low | Pure JS, reusable |
| `encodeSync(profile)` | P0 | Low | Pure JS, reusable |
| `getNativeThreadId()` | P0 | Low | OS API call |
| `setLogger(logger)` | P1 | Low | Pure JS |
| `SourceMapper` | P1 | Low | Pure JS, reusable |

**Phase 2 - Full Feature Parity:**

| API | Priority | Bun Difficulty | Notes |
|-----|----------|----------------|-------|
| `heap.monitorOutOfMemory(...)` | P1 | High | Need JSC near-heap-limit callback |
| `heap.CallbackMode` | P1 | Low | Enum |
| `time.getMetrics()` | P2 | Medium | Async context metrics |
| `time.v8ProfilerStuckEventLoopDetected()` | P2 | N/A | V8-specific, may not apply to JSC |
| `time.constants.NON_JS_THREADS_FUNCTION_NAME` | P2 | Low | String constant |
| `heap.convertProfile()` | P2 | Medium | V8 format conversion |

### Bun-Specific Implementation Strategy

Based on dd-trace integration requirements:

**1. Runtime Detection Modification:**

dd-trace already detects Bun and disables profiling:
```javascript
// packages/dd-trace/src/profiling/config.js
if (isBun) {
  this.enabled = false
  this.logger.warn('Profiling is not supported on Bun runtime...')
  return
}
```

The goal is to make this check conditional on pprof-bun availability:
```javascript
if (isBun) {
  try {
    require('@datadog/pprof-bun')  // or check for Bun-compatible pprof
    // profiling enabled for Bun
  } catch {
    this.enabled = false
    return
  }
}
```

**2. Package Structure Options:**

Option A: **Separate package** (`@datadog/pprof-bun`)
- Pros: Clean separation, no V8 code loaded in Bun
- Cons: dd-trace needs conditional require logic

Option B: **Runtime detection in existing package**
- Pros: Single package, simpler dd-trace integration
- Cons: Package carries both V8 and JSC code

Option C: **Adapter pattern in pprof**
```javascript
// @datadog/pprof/index.js
if (typeof Bun !== 'undefined') {
  module.exports = require('./bun-adapter')
} else {
  module.exports = require('./node-adapter')
}
```

**Recommended: Option C** - maintains API compatibility with minimal dd-trace changes.

**3. Label Generator Contract:**

The generateLabels callback is critical. Bun implementation must provide:
```javascript
generateLabels({ node, context }) {
  // node: { name, scriptName, lineNumber?, columnNumber? }
  // context: { timestamp, cpuTime?, asyncId?, context? } | null
  return { [labelKey]: labelValue }
}
```

**4. Context Storage for Bun:**

Need to investigate Bun's async context mechanism:
- Does Bun support AsyncLocalStorage?
- Does Bun have CPED equivalent?
- Fallback: holder object pattern (works without CPED)

**5. Feature Flags for Bun:**

Some features may not be available on Bun initially:
```javascript
const bunFeatures = {
  cpuProfilingEnabled: false,      // may not have CPU time tracking
  asyncContextFrameEnabled: false, // no CPED in Bun yet
  v8ProfilerBugWorkaround: false,  // N/A for JSC
}
```

---

## Debugging Guide

### Common Issues

**1. Native module fails to load**

**Symptoms:**
```
Error: Cannot find module '../build/Release/dd_pprof.node'
```

**Debugging:**
```bash
# Check if prebuild exists
ls -la prebuilds/$(node -e "console.log(process.platform)")-$(node -e "console.log(process.arch)")/

# Check ABI version
node -e "console.log(process.versions.modules)"

# Try rebuilding
npm rebuild
```

**2. Profiler produces empty profiles**

**Symptoms:**
- Profile has no samples
- `getState()[kSampleCount]` is 0

**Debugging:**
```typescript
// Check if profiler is actually sampling
const state = pprof.time.getState();
console.log('Sample count:', state[pprof.time.constants.kSampleCount]);

// Check for stuck event loop
const stuck = pprof.time.v8ProfilerStuckEventLoopDetected();
if (stuck > 0) {
  console.warn('Profiler stuck detected:', stuck);
}
```

**3. Context not propagating**

**Symptoms:**
- Samples don't have expected context labels
- Context is null/undefined in samples

**Debugging:**
```typescript
// Verify context is set
const context = pprof.time.getContext();
console.log('Current context:', context);

// Check CPED support
const useCPED = process.versions.node >= '22.7.0';
console.log('CPED available:', useCPED);
```

**4. OOM callback not firing**

**Symptoms:**
- Process crashes before callback
- Callback never invoked

**Debugging:**
```typescript
// Verify OOM monitoring is set up
pprof.heap.monitorOutOfMemory(
  64 * 1024 * 1024,  // Large enough extension
  3,
  true,  // Dump on stderr to verify
  undefined,
  (profile) => {
    console.error('OOM callback fired!');
  },
  pprof.heap.CallbackMode.Async
);
```

### Debug Builds

**AddressSanitizer:**
```bash
npm run build:asan
npm run test:js-asan
```

**ThreadSanitizer:**
```bash
npm run build:tsan
npm run test:js-tsan
```

**Valgrind:**
```bash
npm run test:js-valgrind
```

---

## Summary

This architecture guide covers:

1. **Technology Stack**: V8, C++, TypeScript, node-gyp, pprof format
2. **Build System**: node-gyp with platform-specific configurations
3. **Core Architecture**: Native bindings → JS wrappers → serialization → encoding
4. **Native Bindings**: Direct V8 API usage for CPU and heap profiling
5. **Profile Collection**: Signal-based sampling, V8 profiler integration
6. **Profile Serialization**: V8 format → JS objects → pprof proto → gzip
7. **Distribution**: Prebuilt binaries via node-gyp-build
8. **Consumer Usage**: dd-trace-js integration patterns
9. **Conventions**: Code style, organization, error handling
10. **Testing**: Unit, integration, system, and sanitizer tests
11. **Bun Adaptation**: Key differences and migration strategy
12. **Complete API Reference**: All public APIs with signatures
13. **dd-trace Integration**: Exact usage patterns and requirements
14. **File-by-File Reference**: Purpose of each file
15. **Performance Characteristics**: Overhead and limitations
16. **Threading Model**: Isolate and worker thread handling
17. **Error Scenarios**: Common errors and debugging
18. **Version Compatibility**: Node.js version and platform support
19. **Build Artifacts**: What gets produced and where
20. **Migration Checklist**: Step-by-step Bun porting guide
21. **Debugging Guide**: Troubleshooting common issues
22. **Bun Runtime Implementation Analysis**: Detailed analysis of Bun's profiling APIs, native module system, async context, and implementation strategy

### Key Findings from dd-trace-js Analysis

The analysis of dd-trace-js revealed several critical implementation requirements:

**1. Most Critical APIs (Block dd-trace functionality if missing):**
- `time.start()` with full options support
- `time.stop(restart, generateLabels, lowCardinalityLabels)` - the 3-argument version
- `time.setContext()` and `time.getState()` for context tracking
- `heap.start()`, `heap.stop()`, `heap.profile()` for heap profiling
- `encode()` / `encodeSync()` for profile serialization
- `getNativeThreadId()` for thread labeling

**2. Label Generator Callback is Critical:**
- dd-trace uses complex label generation with span IDs, timestamps, and endpoints
- The callback receives `{ node, context }` and must handle null context
- Labels include bigint values for timestamps and span IDs

**3. Two Context Tracking Modes:**
- With CPED (useCPED: true): `context.context` is the user context
- Without CPED: `context.context.ref` is the user context (holder pattern)
- Bun implementation should support at least the non-CPED mode initially

**4. OOM Monitoring is Production-Critical:**
- `heap.monitorOutOfMemory()` is used in production for crash diagnostics
- Must support callback mode for async notification
- CLI exporter uses `heap.convertProfile()` for subprocess export

**5. dd-trace Already Has Bun Detection:**
- Located in `packages/dd-trace/src/profiling/config.js`
- Currently disables profiling for Bun runtime
- Modification point for enabling Bun profiling

### For Bun Implementation:

**Immediate priorities:**
1. Create API-compatible shim that loads in Bun without crashing
2. Implement basic time profiling with `start()`, `stop()`, `setContext()`
3. Implement basic heap profiling with `start()`, `stop()`, `profile()`
4. Ensure encoding utilities work (these are mostly pure JS)

**Can be deferred:**
- OOM monitoring (complex, requires JSC heap limit callbacks)
- CPED support (Bun may not have equivalent)
- CPU time tracking (may not be available in JSC)
- v8ProfilerStuckEventLoopDetected (V8-specific, return 0 for JSC)

**Recommended approach:**
- Use adapter pattern in @datadog/pprof for runtime detection
- Maintain exact API signatures for dd-trace compatibility
- Start with no-op implementations, then add real profiling
- Test with dd-trace-js at each milestone

---

## Bun Runtime Implementation Analysis

This section provides a detailed analysis of Bun's current implementation, comparing it against the requirements for pprof-nodejs. This analysis is based on examining the Bun source code repository to understand available APIs, build systems, and runtime capabilities.

### Bun Architecture Overview

**Core Technologies:**
- **JavaScript Engine**: JavaScriptCore (JSC) - Apple's WebKit JavaScript engine
- **Implementation Language**: Zig (primary) + C++ (for JSC bindings)
- **Build System**: CMake + Zig build system (`build.zig`)
- **Native Module Support**: 
  - FFI (`bun:ffi`) for dynamic library loading
  - Node-API support (experimental)
  - `process.dlopen()` for Node.js-compatible native addons

**Key Differences from Node.js:**
- Single VM instance (no multi-isolate model like Node.js workers)
- Different threading model (Bun uses event loop + worker threads differently)
- No direct V8 API access (must use JavaScriptCore APIs)

---

### Profiling APIs Available in Bun

#### 1. Sampling Profiler (CPU/Time Profiling)

**Location**: `src/bun.js/modules/BunJSCModule.h`

**Available APIs:**

```cpp
// Start sampling profiler
JSC::SamplingProfiler& samplingProfiler = vm.ensureSamplingProfiler(WTF::Stopwatch::create());
samplingProfiler.setTimingInterval(Seconds::fromMicroseconds(sampleInterval));
samplingProfiler.noticeCurrentThreadAsJSCExecutionThread();
samplingProfiler.start();

// Get stack traces as JSON
WTF::String jsonString = vm.samplingProfiler()->stackTracesAsJSON()->toJSONString();
JSValue stackTraces = JSONParse(globalObject, jsonString);

// Report functions and bytecodes
samplingProfiler.reportTopFunctions(outputStream);
samplingProfiler.reportTopBytecodes(outputStream);

// Stop and cleanup
samplingProfiler.shutdown();
samplingProfiler.clearData();
```

**JavaScript API Exposure:**

Bun exposes these via `Bun.JSC` module:
- `Bun.JSC.startSamplingProfiler(directory?, sampleInterval?)` - Starts profiler, optionally writes to disk
- `Bun.JSC.samplingProfilerStackTraces()` - Returns stack traces as JSON object
- `Bun.JSC.profile(callback, sampleInterval?, ...args)` - Runs function with profiling enabled

**Comparison to V8 CpuProfiler:**

| Feature | V8 (pprof-nodejs) | JSC (Bun) | Compatibility |
|---------|-------------------|-----------|---------------|
| Start/Stop | `CpuProfiler::StartProfiling()` / `StopProfiling()` | `SamplingProfiler::start()` / `shutdown()` | ✅ Similar |
| Sampling Interval | Configurable via `setTimingInterval()` | Configurable via `setTimingInterval()` | ✅ Compatible |
| Stack Traces | `CpuProfile` tree structure | JSON format via `stackTracesAsJSON()` | ⚠️ Different format |
| Profile Tree | `CpuProfileNode` tree | JSON object | ⚠️ Needs translation |
| Signal-based Sampling | SIGPROF on Linux/macOS | Internal JSC mechanism | ✅ Works (different impl) |
| CPU Time Tracking | `collectCpuTime` option | Not directly available | ❌ Missing |
| Line Numbers | `includeLines` option | Available in stack traces | ✅ Available |

**Impact on Implementation:**
- ✅ Can implement `time.start()` using `SamplingProfiler`
- ✅ Can implement `time.stop()` by collecting stack traces
- ⚠️ Need to translate JSC JSON format → `TimeProfileNode` tree
- ❌ CPU time tracking (`collectCpuTime`) may not be available
- ⚠️ Profile format is JSON, not V8's tree structure - requires translation layer

#### 2. Heap Profiler (Memory Allocation Profiling)

**Location**: `src/bun.js/bindings/webcore/JSWorker.cpp`, `src/bun.js/modules/BunJSCModule.h`

**Available APIs:**

```cpp
// Get heap profiler
vm.ensureHeapProfiler();
auto& heapProfiler = *vm.heapProfiler();

// Clear snapshots
heapProfiler.clearSnapshots();

// Generate heap snapshot (V8 format)
JSC::BunV8HeapSnapshotBuilder builder(heapProfiler);
String snapshot = builder.json();  // Returns V8 heap snapshot JSON

// Generate debugging snapshot
HeapSnapshotBuilder snapshotBuilder(
    vm.ensureHeapProfiler(),
    HeapSnapshotBuilder::SnapshotType::GCDebuggingSnapshot);
```

**JavaScript API Exposure:**

- `worker.getHeapSnapshot()` - Returns V8-format heap snapshot (async)
- `Bun.JSC.generateHeapSnapshotForDebugging()` - Generates debugging heap snapshot

**Comparison to V8 SamplingHeapProfiler:**

| Feature | V8 (pprof-nodejs) | JSC (Bun) | Compatibility |
|---------|-------------------|-----------|---------------|
| Sampling Interval | `StartSamplingHeapProfiler(intervalBytes, stackDepth)` | Not directly exposed | ⚠️ May need FFI |
| Allocation Profile | `GetAllocationProfile()` returns tree | Heap snapshot (V8 format) | ⚠️ Different format |
| Stack Depth | Configurable | Not directly configurable | ⚠️ May be fixed |
| OOM Monitoring | `AddNearHeapLimitCallback()` | Not directly exposed | ❌ Missing |
| Profile Format | `AllocationProfile` tree | V8 heap snapshot JSON | ⚠️ Needs conversion |

**Impact on Implementation:**
- ✅ Can generate heap snapshots
- ⚠️ Heap snapshot format is V8-compatible JSON, but structure differs from `AllocationProfile`
- ⚠️ Sampling interval control may not be directly available (need to investigate JSC internals)
- ❌ OOM monitoring (`monitorOutOfMemory`) not directly available - may need JSC callback mechanism
- ⚠️ Need to convert heap snapshot → `AllocationProfileNode` format for pprof compatibility

#### 3. Control Flow Profiler (Code Coverage)

**Location**: `src/bun.js/bindings/bindings.cpp`

**Available APIs:**

```cpp
// Enable/disable control flow profiler
vm->enableControlFlowProfiler();
vm->disableControlFlowProfiler();

// Check if enabled
bool isEnabled = !!vm.controlFlowProfiler();
```

**Note**: This is for code coverage, not performance profiling. Not directly relevant to pprof, but shows JSC has profiling infrastructure.

#### 4. CLI CPU Profiling

**Location**: `src/cli/Arguments.zig`

Bun supports CPU profiling via CLI flags:
- `--cpu-prof` - Start CPU profiler and write profile to disk on exit
- `--cpu-prof-name <STR>` - Specify profile filename
- `--cpu-prof-dir <STR>` - Specify profile directory

**Impact**: Shows Bun has built-in CPU profiling support, but it's CLI-only. Programmatic API is via `Bun.JSC` module.

---

### Native Module System

#### FFI (Foreign Function Interface)

**Location**: `src/bun.js/api/ffi.zig`, `docs/runtime/ffi.mdx`

Bun provides `bun:ffi` for calling native libraries:

```typescript
import { dlopen, FFIType } from "bun:ffi";

const lib = dlopen("libnative.so", {
  nativeFunction: {
    args: [FFIType.i32, FFIType.ptr],
    returns: FFIType.i32,
  },
});
```

**Capabilities:**
- Dynamic library loading (`dlopen` equivalent)
- Type-safe function calls
- Callback support (`JSCallback`)
- Pointer manipulation
- Thread-safe callbacks (experimental)

**Impact on Implementation:**
- ✅ Can use FFI to call JSC C APIs directly if needed
- ✅ Can load native profiling libraries
- ⚠️ FFI is experimental - may have limitations
- ⚠️ Performance overhead compared to direct bindings

#### Node-API Support

**Location**: `src/napi/napi.zig`

Bun has experimental Node-API support:
- Can load Node.js native addons
- Some N-API functions implemented
- Not all N-API features supported

**Impact:**
- ⚠️ May be able to load existing pprof-nodejs native module, but likely incompatible due to V8 dependencies
- ❌ Cannot directly use V8 APIs in Bun
- ⚠️ Would need separate Bun-specific native module

#### process.dlopen()

Bun supports `process.dlopen()` for loading native modules:
- Similar to Node.js `process.dlopen()`
- Can load `.node` files
- Requires compatible ABI

**Impact:**
- ⚠️ Could potentially load prebuilt native modules if compiled for Bun
- ❌ Current pprof-nodejs native modules are V8-specific
- ✅ Would need Bun-specific build target

---

### Async Context Implementation

**Location**: `src/bun.js/bindings/AsyncContextFrame.h`, `src/bun.js/bindings/AsyncContextFrame.cpp`

Bun implements async context tracking via `AsyncContextFrame`:

```cpp
class AsyncContextFrame : public JSC::JSNonFinalObject {
    // Wraps a callback with async context
    static JSValue withAsyncContextIfNeeded(JSGlobalObject*, JSValue callback);
    
    // Calls function with async context
    static JSValue call(JSGlobalObject*, JSValue function, JSValue thisValue, const ArgList&);
    
    // Context storage
    mutable WriteBarrier<Unknown> callback;
    mutable WriteBarrier<Unknown> context;
};
```

**Usage Pattern:**
```cpp
// Wrap callback with context
JSValue wrapped = AsyncContextFrame::withAsyncContextIfNeeded(globalObject, callback);

// Call with context preserved
JSValue result = AsyncContextFrame::call(globalObject, function, thisValue, args);
```

**Comparison to Node.js CPED:**

| Feature | Node.js CPED | Bun AsyncContextFrame | Compatibility |
|---------|-------------|----------------------|---------------|
| Context Storage | V8 async context frame | `AsyncContextFrame` object | ⚠️ Different mechanism |
| Automatic Propagation | Yes (via V8) | Manual wrapping required | ⚠️ Less automatic |
| Access Pattern | `context.context` | `context.context` (similar) | ✅ Compatible API |
| Performance | Low overhead | Slight overhead | ✅ Acceptable |

**Impact on Implementation:**
- ✅ Can implement context tracking using `AsyncContextFrame`
- ⚠️ May need to manually wrap callbacks (less automatic than CPED)
- ✅ Context access pattern similar to CPED (`context.context`)
- ⚠️ May need different implementation for `useCPED: true` mode
- ✅ Can support non-CPED mode (`useCPED: false`) with manual context storage

---

### Build System

**Bun's Build System:**

1. **Primary**: CMake + Zig (`CMakeLists.txt`, `build.zig`)
2. **Native Modules**: 
   - Can use `cmake-js` for Node-API modules
   - FFI for dynamic libraries
   - Zig build system for Bun-specific code

**Comparison to node-gyp:**

| Aspect | node-gyp (pprof-nodejs) | Bun Build System | Impact |
|--------|------------------------|------------------|--------|
| Build Tool | `node-gyp` + `binding.gyp` | CMake + Zig | ⚠️ Different build config |
| Prebuilds | Node.js ABI versions | Bun version-specific | ⚠️ Need Bun prebuilds |
| Platform Support | Multi-platform | Multi-platform | ✅ Similar |
| ABI Stability | Node.js ABI versions | Bun version-specific | ⚠️ May need version detection |

**Impact on Implementation:**
- ⚠️ Cannot use existing `binding.gyp` - need CMake or Zig build config
- ⚠️ Prebuilds need to target Bun versions, not Node.js ABIs
- ✅ Can use FFI to avoid native compilation initially
- ⚠️ Long-term: may need native module for performance

---

### Threading and Isolate Model

**Bun's Model:**
- Single VM instance (unlike Node.js multi-isolate)
- Worker threads supported but different model
- No per-isolate profiler state needed

**Comparison:**

| Aspect | Node.js | Bun | Impact |
|--------|---------|-----|--------|
| Isolates | Multiple (workers) | Single VM | ✅ Simpler state management |
| Profiler State | Per-isolate | Single instance | ✅ No per-isolate tracking needed |
| Worker Threads | Separate isolates | Shared VM | ⚠️ Different profiling model |

**Impact:**
- ✅ Simpler implementation - no `PerIsolateData` needed
- ⚠️ Worker thread profiling may work differently
- ✅ Single profiler instance simplifies state management

---

### API Availability Summary

#### ✅ Available in Bun (Can Implement):

1. **Time Profiling:**
   - `SamplingProfiler::start()` / `shutdown()` ✅
   - Stack trace collection ✅
   - Sampling interval control ✅
   - Line number information ✅

2. **Heap Profiling:**
   - Heap snapshot generation ✅
   - V8-format heap snapshots ✅

3. **Context Tracking:**
   - `AsyncContextFrame` for context storage ✅
   - Context propagation ✅

4. **Native Module Loading:**
   - FFI for native calls ✅
   - `process.dlopen()` support ✅

5. **Utilities:**
   - OS thread ID (via FFI or system calls) ✅
   - Source map support (can reuse JS code) ✅

#### ⚠️ Partially Available (Needs Adaptation):

1. **Profile Format Translation:**
   - JSC JSON format → pprof format ⚠️
   - Heap snapshot → AllocationProfile format ⚠️

2. **Sampling Control:**
   - Heap sampling interval may not be directly configurable ⚠️

3. **Build System:**
   - Need CMake/Zig instead of node-gyp ⚠️

#### ❌ Not Available (Need Alternatives):

1. **CPU Time Tracking:**
   - `collectCpuTime` option ❌
   - May need OS-level CPU time measurement

2. **OOM Monitoring:**
   - `AddNearHeapLimitCallback()` equivalent ❌
   - May need JSC internals or alternative approach

3. **V8-Specific Features:**
   - `v8ProfilerStuckEventLoopDetected()` ❌
   - Return 0 (no-op) for Bun

4. **Direct V8 API Access:**
   - All V8 APIs ❌
   - Must use JSC equivalents

---

### Implementation Strategy for Bun

#### Phase 1: API Shim (No Profiling)

**Goal**: Make pprof-nodejs loadable in Bun without errors

1. Runtime detection: `typeof Bun !== 'undefined'`
2. Implement no-op shims for all public APIs
3. Return empty profiles with correct structure
4. Test with dd-trace-js (should work but produce no data)

#### Phase 2: Basic Time Profiling

**Goal**: Implement working CPU profiling

1. Use `Bun.JSC.startSamplingProfiler()` or FFI to JSC APIs
2. Implement `time.start()` → start JSC SamplingProfiler
3. Implement `time.stop()` → collect stack traces, translate to TimeProfileNode
4. Implement `time.setContext()` → store in AsyncContextFrame or global
5. Implement `time.getState()` → return sample count from profiler
6. Test profile collection and encoding

#### Phase 3: Basic Heap Profiling

**Goal**: Implement working heap profiling

1. Use `Bun.JSC.generateHeapSnapshotForDebugging()` or FFI
2. Implement `heap.start()` → enable heap profiling (may need JSC internals)
3. Implement `heap.profile()` → collect heap snapshot, convert to AllocationProfile
4. Implement `heap.stop()` → disable heap profiling
5. Test heap profile collection

#### Phase 4: Context Tracking

**Goal**: Implement context propagation

1. Use `AsyncContextFrame` for context storage
2. Implement CPED-like behavior (if possible) or manual context tracking
3. Ensure context appears in `generateLabels` callback
4. Test context propagation across async boundaries

#### Phase 5: Advanced Features

**Goal**: Feature parity where possible

1. OOM monitoring (if JSC supports callbacks)
2. CPU time tracking (OS-level measurement)
3. Performance optimizations
4. Full dd-trace-js compatibility testing

---

### Critical Implementation Notes

1. **Profile Format Translation is Critical:**
   - JSC returns JSON, not V8 tree structures
   - Need robust translation: JSC JSON → TimeProfileNode → pprof Profile
   - Heap snapshots are V8-format but structure differs from AllocationProfile

2. **FFI vs Native Module:**
   - Start with FFI for rapid prototyping
   - Consider native module for performance-critical paths
   - Native module would use Zig/C++ with JSC C APIs

3. **Context Tracking Complexity:**
   - `AsyncContextFrame` works but may need manual wrapping
   - May not have CPED-equivalent automatic propagation
   - Test thoroughly with dd-trace's context usage patterns

4. **Build and Distribution:**
   - Need Bun-specific prebuilds
   - May need version detection for Bun compatibility
   - Consider separate package or runtime detection in existing package

5. **Testing Strategy:**
   - Test with dd-trace-js at each phase
   - Verify profile format compatibility with pprof tool
   - Performance benchmarking vs Node.js version
   - Worker thread testing (if applicable)

---

### Files to Investigate Further

For implementing Bun support, these Bun source files are most relevant:

1. **Profiling APIs:**
   - `src/bun.js/modules/BunJSCModule.h` - Sampling profiler implementation
   - `src/bun.js/bindings/webcore/JSWorker.cpp` - Heap profiler usage
   - `src/bun.js/bindings/bindings.cpp` - Control flow profiler

2. **Async Context:**
   - `src/bun.js/bindings/AsyncContextFrame.h` - Context frame definition
   - `src/bun.js/bindings/AsyncContextFrame.cpp` - Context implementation

3. **FFI:**
   - `src/bun.js/api/ffi.zig` - FFI implementation
   - `docs/runtime/ffi.mdx` - FFI documentation

4. **Build System:**
   - `CMakeLists.txt` - CMake configuration
   - `build.zig` - Zig build configuration

---

### Conclusion

Bun provides sufficient profiling infrastructure to implement pprof-nodejs compatibility:

**Strengths:**
- ✅ Sampling profiler available (JSC SamplingProfiler)
- ✅ Heap snapshot generation available
- ✅ Async context tracking available (AsyncContextFrame)
- ✅ FFI for native API access
- ✅ Simpler threading model (single VM)

**Challenges:**
- ⚠️ Profile format translation (JSON → pprof format)
- ⚠️ Some features missing (CPU time, OOM callbacks)
- ⚠️ Different build system
- ⚠️ Need runtime detection and conditional loading

**Recommended Approach:**
1. Start with API-compatible shims
2. Implement basic profiling using JSC APIs via FFI
3. Add profile format translation layer
4. Optimize with native module if needed
5. Test thoroughly with dd-trace-js

The implementation is **feasible** but will require significant translation work between JSC's profiling format and pprof's expected format. The API compatibility layer can be maintained, making it transparent to upstream consumers like dd-trace-js.

---

