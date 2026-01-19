# Storing Sample Context in V8 Continuation-Preserved Embedder Data

## What is the Sample Context?
Datadog's Node.js profiler has the ability to store a custom object that it will
then associate with collected CPU samples. We refer to this object as the
"sample context." A higher-level embedding (typically, dd-trace-js) will then
update the sample context to keep it current with changes in the execution. A
typical piece of data sample context stores is the tracing span ID, so whenever
it changes, the sample context needs to be updated.

## How is the Sample Context stored and updated?
Before Node 23, the sample context would be stored in a
`std::shared_ptr<v8::Global<v8::Value>>` field on the C++ `WallProfiler`
instance. (In fact, due to the need for ensuring atomic updates and shared
pointers not being effectively updateable atomically it's actually a pair of
fields with an atomic pointer-to-shared-pointer switching between them, but I
digress.) Due to it being a single piece of instance state, it had to be updated
every time the active span changed, possibly on every invocation of
`AsyncLocalStorage.enterWith` and `.run`, but even more importantly on every
async context change, and for that we needed to register a "before" callback
with `async_hooks.createHook`. This meant that we needed to both update the
sample context on every async context change, but more importantly it also meant
we needed to use `async_hooks.createHook` which is getting deprecated in Node.
Current documentation for it is not exactly a shining endorsement:
> Please migrate away from this API, if you can. We do not recommend using the
> createHook, AsyncHook, and executionAsyncResource APIs as they have usability
> issues, safety risks, and performance implications.

Fortunately, first the V8 engine and then Node.js gave us building blocks for a
better solution.

## V8 Continuation-Preserved Embedder Data and Node.js Async Context Frame
In the V8 engine starting from version 12 (the one shipping with Node 22)
`v8::Isolate` exposes an API to set and get embedder-specific data on it so that
it is preserved across executions that are logical continuations of each other
(essentially: across promise chains; this includes await expressions.) Even
though the APIs are exposed on the isolate, the data is stored on a
per-continuation basis and the engine takes care to return the right one when
`Isolate::GetContinuationPreservedEmbedderData()` method is invoked. We will
refer to continuation-preserved embedder data as "CPED" from now on.

Starting with Node.js 23, CPED is used to implement data storage behind Node.js
`AsyncLocalStorage` API. This dovetails nicely with our needs as all the
span-related data we set on the sample context is normally managed in an async
local storage (ALS) by the tracer. An application can create any number of
ALSes, and each ALS manages a single value per async context. This value is
somewhat confusingly called the "store" of the async local storage, making it
important to not confuse the terms "storage" (an identity with multiple values,
one per async context) and "store", which is a value of a storage within a
particular async context.

The new implementation for storing ALS stores introduces an internal Node.js
class named `AsyncContextFrame` (ACF) which is a map that uses ALSes as keys,
and their stores as the map values, essentially providing a mapping from an ALS
to its store in the current async context. (This implementation is very similar
to how e.g. Java implements `ThreadLocal`, which is a close analogue to ALS in
Node.js.) ACF instances are then stored in CPED.

## Storing the Sample Context in CPED, take one
Node.js – as the embedder of V8 – commandeers the CPED to store instances of
ACF in it. This means that our profiler can't directly store our sample context
in the CPED, because then we'd overwrite the ACF reference already in there and
break Node.js. Our first attempt at solving this was to –- since ACF is "just"
an ordinary JavaScript object -- to define a new property on it, and store our
sample context in it! JavaScript properties can have strings, numbers, or
symbols as their keys, with symbols being the recommended practice to define
properties that are hidden from unrelated code as symbols are private to their
creator and only compare equal to themselves. Thus we created a private symbol in
the profiler instance for our property key, and our logic for storing the sample
context thus becomes:
* get the CPED from the V8 isolate
* if it is not an object, do nothing (we can't set the sample context)
* otherwise set the sample context as a value in the object with our property
  key.

Unfortunately, this approach is not signal safe. When we want to read the value
in the signal handler, it now needs to retrieve the CPED, which creates a V8
`Local<Value>`, and then it needs to read a property on it, which creates
another `Local`. It also needs to retrieve the current context, and a `Local`
for the symbol used as a key – four `Local`s in total. V8 tracks the object
addresses pointed to by locals so that GC doesn't touch them. It tracks them in
a series of arrays, and if the current array fills up, it needs to allocate a
new one. As we know, allocation is unsafe in a signal handler, hence our
problem. We were thinking of a solution where we check if there is at least 4
slots free in the current array, but then our profiler's operation would be at
mercy of V8 internal state.

## Storing the Sample Context in CPED, take two

Next we thought of replacing the `AsyncContextFrame` object in CPED with one we
created with an internal field – we can store and retrieve an arbitrary `void *`
in it with `{Get|Set}AlignedPointerInInternalField` methods. The initial idea
was to leverage JavaScript's property of being a prototype-based language and
set the original CPED object as the prototype of our replacement, so that all
its methods would keep being invoked. This unfortunately didn't work because
the `AsyncContextFrame` is a `Map` and our replacement object doesn't have the
internal structure of V8's implementation of a map. The final solution turned
out to be the one where we store the original ACF as a property in our
replacement object (now effectively, a proxy to the ACF), and define all the
`Map` methods and properties on the proxy so that they are invoked on the ACF.
Even though the proxy does not pass an `instanceof Map` check, it is duck-typed
as a map. We even encapsulated this behavior in a special prototype object, so
the operations to set the context are:
* retrieve the ACF from CPED
* create a new object (the proxy) with one internal field
* set the ACF as a special property in the proxy
* set the prototype of the proxy to our prototype that defines all the proxied
methods and properties to forward through the proxy-referenced ACF.
* store our sample context in the internal field of the proxy
* set the proxy object as the CPED.

Now, a keen eyed reader will notice that in the signal handler we still need to
call `Isolate::GetContinuationPreservedEmbedderData` which still creates a
`Local`. That would be true, except that we can import the `v8-internals.h`
header and directly read the address of the object by reading into the isolate
at the offset `kContinuationPreservedEmbedderDataOffset` declared in it.


The chain of data now looks something like this:
```
v8::Isolate (from Isolate::GetCurrent())
 +-> current continuation (internally managed by V8)
   +-- our proxy object
     +-- node::AsyncContextFrame (in proxy's private property, for forwarding method calls)
     +-- prototype: declares functions and properties that forward to the AsyncContextFrame
     +-- dd:PersistentContextPtr* (in proxy's internal field)
       +-> std::shared_ptr<v8::Global<v8::Value>> (in PersistentContextPtr's context field)
         +-> v8::Global (in shared_ptr)
          +-> v8::Value (the actual sample context object)

```
The last 3 steps are the same as when CPED is not being used, except `context`
is directly represented in the `WallProfiler`, so then it looks like this:
```
dd::WallProfiler
 +-> std::shared_ptr<v8::Global<v8::Value>> (in either WallProfiler::ptr1 or ptr2)
  +-> v8::Global (in shared_ptr)
   +-> v8::Value (the actual sample context object)
```

### Memory allocations and garbage collection
We need to allocate a `PersistentContextPtr` (PCP) instance for every proxy we
create. The PCP has two concerns: it both has a shared pointer to the V8 global
that carries the sample context, and it also has a V8 weak reference to the
proxy object it is encapsulated within. This allows us to detect (since weak
references allow for GC callbacks) when the proxy object gets garbage collected,
and at that time the PCP itself can be either deleted or reused. We have an
optimization where we don't delete PCPs -- the assumption is that the number of
live ACFs (and thus proxies, and thus PCPs) will be constant for a server
application under load, so instead of doing a high amount of small new/delete
operations that can fragment the native heap, we keep the ones we'd delete in a
dequeue instead and reuse them.

## Odds and ends
And that's mostly it! There are few more small odds and ends to make it work
safely. We still need to guard reading the value in the signal handler while
it's being written. We guard by introducing an atomic boolean and proper signal
fencing.

The signal handler code also needs to be prevented from trying to access the
data while GC is in progress. For this reason, we register GC prologue and
epilogue callbacks with the V8 isolate so we can know when GCs are ongoing and
the signal handler will refrain from reading the CPED field during them. We'll
however grab the current sample context from the CPED and store it in a profiler
instance field in the GC prologue and use it for any samples taken during GC.

## Changes in dd-trace-js
For completeness, we'll describe the changes in dd-trace-js here as well. The
main change is that with Node 24, we no longer require async hooks. The
instrumentation points for `AsyncLocalStorage.enterWith` and
`AsyncLocalStorage.run` remain in place – they are the only ones that are needed
now.

There are some small performance optimizations that no longer apply with the new
approach, though. For one, with the old approach we did some data conversions
(span IDs to bigint, a tag array to endpoint string) in a sample when a sample
was captured. With the new approach, we do these conversions for all sample
contexts during profile serialization. Doing them after each sample capture
amortized their cost, possibly reducing the latency induced at serialization
time. With the old approach we also called `SetContext` only once per sampling –
we'd install a sample context to be used for the next sample, and then kept
updating a `ref` field in it with a reference to the actual data from pure
JavaScript code. Since we no longer have a single sample context (but one per
continuation) we can not do this anymore, and we need to call `SetContext` on
every ACF change. The cost of this (basically, going into a native call from
JavaScript) are still well offset by not having to use async hooks and do work
on every async context change. We could arguably simplify the code by removing
those small optimizations.

## Implementation 

### Implementation Location

The design is implemented in [`bindings/profilers/wall.cc`](/bindings/profilers/wall.cc) and [`bindings/profilers/wall.hh`](/bindings/profilers/wall.hh).

### Code Implementation

The steps from the documentation map to code as follows:

#### Step 1: Retrieve the ACF from CPED

`wall.cc` Lines 1298-1302:

```cpp
auto cped = isolate->GetContinuationPreservedEmbedderData();
// No Node AsyncContextFrame in this continuation yet
if (!cped->IsObject()) return;
auto cpedObj = cped.As<Object>();
```

#### Step 2: Create a new object (the proxy) with one internal field

`wall.cc` Lines 1310-1312:

```cpp
// Create a new CPED object with an internal field for the context pointer
auto proxyObj =
    cpedProxyTemplate_.Get(isolate)->NewInstance(v8Ctx).ToLocalChecked();
```

The template is created during initialization (`wall.cc` Lines 797-803):

```cpp
if (useCPED_) {
  // Used to create CPED proxy objects that will have one internal field to
  // store the sample context pointer.
  auto cpedObjTpl = ObjectTemplate::New(isolate);
  cpedObjTpl->SetInternalFieldCount(1);
  cpedProxyTemplate_.Reset(isolate, cpedObjTpl);
```

#### Step 3: Set the ACF as a special property in the proxy

`wall.cc` Line 1316:

```cpp
proxyObj->Set(v8Ctx, cpedProxySymbol_.Get(isolate), cpedObj).Check();
```

The symbol is created during initialization (`wall.cc` Lines 804-810):

```cpp
// Symbol used for the property name that stores the proxied object in the
// CPED proxy object.
Local<Symbol> cpedProxySymbol =
    Symbol::New(isolate,
                String::NewFromUtf8Literal(
                    isolate, "WallProfiler::CPEDProxy::ProxiedObject"));
cpedProxySymbol_.Reset(isolate, cpedProxySymbol);
```

#### Step 4: Set the prototype of the proxy to our prototype

`wall.cc` Lines 1313-1315:

```cpp
// Set up the proxy object to hold the proxied object and have the prototype
// that proxies AsyncContextFrame methods and properties
proxyObj->SetPrototype(v8Ctx, proxyProto).Check();
```

The prototype is created and configured during initialization (`wall.cc` Lines 811-818):

```cpp
// Prototype for the CPED proxy object that will have methods and property
// getters that invoke the corresponding methods and properties on the
// proxied object. The set of methods & properties is chosen with the
// assumption that the proxied object is a Node.js AsyncContextFrame.
Local<Object> cpedProxyProto = Object::New(isolate);
cpedProxyProto_.Reset(isolate, cpedProxyProto);
SetupCpedProxyProtoMethods(isolate, cpedProxyProto, cpedProxySymbol);
```

The `SetupCpedProxyProtoMethods` function sets up all the forwarding methods (`wall.cc` Lines 700-744):

```cpp
// Sets up all the proxy methods and properties for the CPED proxy prototype
void SetupCpedProxyProtoMethods(Isolate* isolate,
                                Local<Object> cpedProxyProto,
                                Local<Symbol> cpedProxySymbol) {
  auto context = isolate->GetCurrentContext();

  auto addProxyProtoMethod = [&](Local<Name> methodName) {
    auto data = Array::New(isolate, 2);
    data->Set(context, Number::New(isolate, 0), cpedProxySymbol).Check();
    data->Set(context, Number::New(isolate, 1), methodName).Check();
    cpedProxyProto
        ->Set(context,
              methodName,
              Function::New(context, &CpedProxyMethodCallback, data)
                  .ToLocalChecked())
        .Check();
  };

  // Map methods + AsyncContextFrame.disable method
  static constexpr const char* methodNames[] = {
      "clear", "delete", "entries", "forEach", "get",
      "has",   "keys",   "set",     "values",  "disable"};

  for (const char* methodName : methodNames) {
    addProxyProtoMethod(
        String::NewFromUtf8(isolate, methodName).ToLocalChecked());
  }

  addProxyProtoMethod(Symbol::GetIterator(isolate));

  // Map.size property
  cpedProxyProto
      ->SetNativeDataProperty(context,
                              String::NewFromUtf8Literal(isolate, "size"),
                              &CpedProxyPropertyGetterCallback,
                              nullptr,
                              cpedProxySymbol)
      .Check();
}
```

The callback functions forward calls to the proxied ACF (`wall.cc` Lines 635-684):

```cpp
void CpedProxyMethodCallback(const FunctionCallbackInfo<Value>& info) {
  auto isolate = info.GetIsolate();
  auto context = isolate->GetCurrentContext();
  auto cpedProxy = info.This();

  auto data = info.Data().As<Array>();
  auto symbol = data->Get(context, 0).ToLocalChecked().As<Symbol>();
  auto propertyName = data->Get(context, 1).ToLocalChecked();
  auto proxied = cpedProxy->Get(context, symbol).ToLocalChecked();

  Local<Function> method;
  if (propertyName->IsFunction()) {
    // It was already cached as a method, so we can use it directly
    method = propertyName.As<Function>();
  } else {
    method = proxied.As<Object>()
                 ->Get(context, propertyName)
                 .ToLocalChecked()
                 .As<Function>();
    // replace the property name with the method once resolved so later
    // invocations are faster
    data->Set(context, 1, method).Check();
  }

  MaybeLocal<Value> retval;
  auto arglen = info.Length();
  switch (arglen) {
    case 0:
      retval = method->Call(context, proxied, 0, nullptr);
      break;
    case 1: {
      auto arg = info[0];
      retval = method->Call(context, proxied, 1, &arg);
      break;
    }
    case 2: {
      Local<Value> args[] = {info[0], info[1]};
      retval = method->Call(context, proxied, 2, args);
      break;
    }
    default: {
      // No Map methods take more than 2 arguments, so this path should never
      // get invoked. We still implement it for completeness sake.
      auto args = new Local<Value>[arglen];
      for (int i = 0; i < arglen; ++i) {
        args[i] = info[i];
      }
      retval = method->Call(context, proxied, arglen, args);
      delete[] args;
    }
  }
  info.GetReturnValue().Set(retval.ToLocalChecked());
}
```

#### Step 5: Store our sample context in the internal field of the proxy

`wall.cc` Lines 1317-1326:

```cpp
// Set up the context pointer in the internal field
if (!deadContextPtrs_.empty()) {
  contextPtr = deadContextPtrs_.back();
  deadContextPtrs_.pop_back();
} else {
  contextPtr = new PersistentContextPtr(this);
}
liveContextPtrs_.insert(contextPtr);
contextPtr->RegisterForGC(isolate, cpedObj);
proxyObj->SetAlignedPointerInInternalField(0, contextPtr);
```

#### Step 6: Set the proxy object as the CPED

`wall.cc` Lines 1327-1328:

```cpp
// Set the proxy object as the continuation preserved embedder data
isolate->SetContinuationPreservedEmbedderData(proxyObj);
```

### Complete Flow

The complete implementation in `SetContext` (`wall.cc` Lines 1306-1333):

```cpp
if (!proxyProto->StrictEquals(cpedObj->GetPrototype())) {
  auto v8Ctx = isolate->GetCurrentContext();
  // This should always be called from a V8 context, but check just in case.
  if (v8Ctx.IsEmpty()) return;

  // Create a new CPED object with an internal field for the context pointer
  auto proxyObj =
      cpedProxyTemplate_.Get(isolate)->NewInstance(v8Ctx).ToLocalChecked();

  // Set up the proxy object to hold the proxied object and have the prototype
  // that proxies AsyncContextFrame methods and properties
  proxyObj->SetPrototype(v8Ctx, proxyProto).Check();
  proxyObj->Set(v8Ctx, cpedProxySymbol_.Get(isolate), cpedObj).Check();

  // Set up the context pointer in the internal field
  if (!deadContextPtrs_.empty()) {
    contextPtr = deadContextPtrs_.back();
    deadContextPtrs_.pop_back();
  } else {
    contextPtr = new PersistentContextPtr(this);
  }
  liveContextPtrs_.insert(contextPtr);
  contextPtr->RegisterForGC(isolate, cpedObj);
  proxyObj->SetAlignedPointerInInternalField(0, contextPtr);

  // Set the proxy object as the continuation preserved embedder data
  isolate->SetContinuationPreservedEmbedderData(proxyObj);
} else {
  contextPtr = static_cast<PersistentContextPtr*>(
      cpedObj->GetAlignedPointerFromInternalField(0));
}
contextPtr->Set(isolate, value);
```

This matches the design: it creates a proxy object with an internal field, stores the original ACF as a property, sets up a prototype that forwards Map methods, stores the sample context pointer in the internal field, and replaces the CPED with the proxy.

---

## Safety Mechanisms Implementation

### Implementation Location

The safety mechanisms are implemented in `bindings/profilers/wall.cc` and `bindings/profilers/wall.hh`.
### 1. Atomic Boolean Guard with Signal Fencing

#### The SignalGuard RAII Class

`wall.cc` Lines 84-96:

```cpp
class SignalGuard {
  std::atomic<bool>& guard_;

  inline void store(bool value) {
    std::atomic_signal_fence(std::memory_order_release);
    guard_.store(value, std::memory_order_relaxed);
  }

 public:
  inline SignalGuard(std::atomic<bool>& guard) : guard_(guard) { store(true); }
  inline ~SignalGuard() { store(false); }
};
```

#### Using SignalGuard in SetContext

The guard is used when setting the context to prevent the signal handler from reading during writes (`wall.cc` Line 1304):

```cpp
SignalGuard m(setInProgress_);
```

#### Checking the Guard in Signal Handler

The signal handler checks this flag before reading (`wall.cc` Lines 1339-1346):

```cpp
ContextPtr WallProfiler::GetContextPtrSignalSafe(Isolate* isolate) {
  auto isSetInProgress = setInProgress_.load(std::memory_order_relaxed);
  std::atomic_signal_fence(std::memory_order_acquire);
  if (isSetInProgress) {
    // New sample context is being set. Safe behavior is to not try attempt
    // Object::Get on it and just return empty right now.
    return ContextPtr();
  }
```

The atomic boolean is declared in the header (`wall.hh` Line 70):

```cpp
std::atomic<bool> setInProgress_ = false;
```

### 2. GC Prologue and Epilogue Callbacks

#### Registering the Callbacks

The callbacks are registered during initialization (`wall.cc` Lines 792-795):

```cpp
if (collectAsyncId_ || useCPED_) {
  isolate->AddGCPrologueCallback(&GCPrologueCallback, this);
  isolate->AddGCEpilogueCallback(&GCEpilogueCallback, this);
}
```

#### Callback Wrapper Functions

`wall.cc` Lines 616-628:

```cpp
void GCPrologueCallback(Isolate* isolate,
                        GCType type,
                        GCCallbackFlags flags,
                        void* data) {
  static_cast<WallProfiler*>(data)->OnGCStart(isolate);
}

void GCEpilogueCallback(Isolate* isolate,
                        GCType type,
                        GCCallbackFlags flags,
                        void* data) {
  static_cast<WallProfiler*>(data)->OnGCEnd();
}
```

#### OnGCStart - Grabbing Context Before GC

This captures the current sample context from CPED before GC starts and stores it in a profiler instance field (`wall.cc` Lines 1490-1503):

```cpp
void WallProfiler::OnGCStart(v8::Isolate* isolate) {
  auto curCount = gcCount.load(std::memory_order_relaxed);
  std::atomic_signal_fence(std::memory_order_acquire);
  if (curCount == 0) {
    if (collectAsyncId_) {
      gcAsyncId = GetAsyncIdNoGC(isolate);
    }
    if (useCPED_) {
      gcContext_ = GetContextPtrSignalSafe(isolate);
    }
  }
  std::atomic_signal_fence(std::memory_order_release);
  gcCount.store(curCount + 1, std::memory_order_relaxed);
}
```

#### OnGCEnd - Cleaning Up After GC

`wall.cc` Lines 1505-1512:

```cpp
void WallProfiler::OnGCEnd() {
  auto oldCount = gcCount.fetch_sub(1, std::memory_order_relaxed);
  if (oldCount == 1 && useCPED_) {
    // Not strictly necessary, as we'll reset it to something else on next GC,
    // but why retain it longer than needed?
    gcContext_.reset();
  }
}
```

### 3. Signal Handler Checking GC State

The signal handler checks if GC is in progress and uses the cached context (`wall.cc` Lines 1348-1354):

```cpp
if (useCPED_) {
  auto curGcCount = gcCount.load(std::memory_order_relaxed);
  std::atomic_signal_fence(std::memory_order_acquire);
  if (curGcCount > 0) {
    return gcContext_;
  }
}
```

#### Complete GetContextPtrSignalSafe Flow

`wall.cc` Lines 1339-1357:

```cpp
ContextPtr WallProfiler::GetContextPtrSignalSafe(Isolate* isolate) {
  auto isSetInProgress = setInProgress_.load(std::memory_order_relaxed);
  std::atomic_signal_fence(std::memory_order_acquire);
  if (isSetInProgress) {
    // New sample context is being set. Safe behavior is to not try attempt
    // Object::Get on it and just return empty right now.
    return ContextPtr();
  }

  if (useCPED_) {
    auto curGcCount = gcCount.load(std::memory_order_relaxed);
    std::atomic_signal_fence(std::memory_order_acquire);
    if (curGcCount > 0) {
      return gcContext_;
    }
  }

  return GetContextPtr(isolate);
}
```

### 4. Using in Signal Handler

The signal handler calls `PushContext`, which uses `GetContextPtrSignalSafe` (`wall.cc` Lines 1514-1532):

```cpp
void WallProfiler::PushContext(int64_t time_from,
                               int64_t time_to,
                               int64_t cpu_time,
                               Isolate* isolate) {
  // Be careful this is called in a signal handler context therefore all
  // operations must be async signal safe (in particular no allocations).
  // Our ring buffer avoids allocations.
  if (contexts_.size() < contexts_.capacity()) {
    contexts_.push_back({GetContextPtrSignalSafe(isolate),
                         time_from,
                         time_to,
                         cpu_time,
                         GetAsyncId(isolate)});
    std::atomic_fetch_add_explicit(
        reinterpret_cast<std::atomic<uint32_t>*>(&fields_[kSampleCount]),
        1U,
        std::memory_order_relaxed);
  }
}
```

### Summary

- **Atomic boolean guard**: `setInProgress_` with `SignalGuard` (RAII) prevents reads during writes.
- **Signal fencing**: `std::atomic_signal_fence` ensures memory visibility between threads and signal handlers.
- **GC callbacks**: Registered with `AddGCPrologueCallback` and `AddGCEpilogueCallback`.
- **GC context caching**: `OnGCStart` captures the context before GC; the signal handler uses `gcContext_` when `gcCount > 0`.
- **GC count tracking**: `gcCount` tracks nested GCs; the signal handler checks it before accessing CPED.

These mechanisms ensure the signal handler can safely read the sample context without causing race conditions or accessing data during unsafe states.