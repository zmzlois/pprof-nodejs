# Testing on macOS

This guide explains how to run tests on macOS. Some tests are Linux-specific, but the core functionality can be tested on macOS.

## Prerequisites

1. **Node.js 18+** (check with `node -v`)
2. **Docker Desktop** (for system tests)
3. **Xcode Command Line Tools** (for building native modules)
   ```bash
   xcode-select --install
   ```

## What Works on macOS

### ✅ Unit Tests (JavaScript/TypeScript)
These are pure JavaScript tests and work on macOS:
```bash
npm install
npm run compile
npm run build
npm test
# or directly:
npm run test:js
```

### ✅ System Tests (via Docker)
The system tests run in Docker containers, so they work on macOS:
```bash
# Make sure Docker Desktop is running
sh system-test/system_test.sh
```

### ❌ Linux-Only Tests (Skip on macOS)
These require Linux-specific tools and won't work on macOS:
- `npm run test:js-asan` - Requires Linux AddressSanitizer
- `npm run test:js-tsan` - Requires Linux ThreadSanitizer  
- `npm run test:js-valgrind` - Requires Valgrind (Linux-only)

## Quick Test Workflow

### 1. Build and Run Unit Tests
```bash
# Install dependencies
npm install

# Compile TypeScript
npm run compile

# Build native bindings
npm run build

# Run unit tests
npm test
```

### 2. Run System Tests (Recommended)
The system tests are the most comprehensive and verify end-to-end functionality:

```bash
# Run system tests in Docker (tests across multiple Node versions)
sh system-test/system_test.sh

# Or test with a single Node version using the test script directly in Docker
docker build -f system-test/Dockerfile.linux --build-arg NODE_VERSION=20 -t pprof-test .
docker run -v $(pwd):/src pprof-test /src/system-test/test.sh
```

### 3. Manual Verification
You can also manually test the package:

```bash
# Build and package
npm install
npm run compile
npm run build
npm pack

# Create a test script (test-manual.js)
cat > test-manual.js << 'EOF'
const pprof = require('./out/src/index.js');
const fs = require('fs');

async function test() {
  console.log('Collecting time profile...');
  const profile = await pprof.time.profile({
    durationMillis: 2000
  });
  const buf = await pprof.encode(profile);
  fs.writeFileSync('test-profile.pb.gz', buf);
  console.log('Profile saved to test-profile.pb.gz');
  console.log('Profile has', profile.sample.length, 'samples');
}

test().catch(console.error);
EOF

# Run it
node test-manual.js
```

## Troubleshooting

### Build Errors
If you get build errors, make sure you have:
- Xcode Command Line Tools: `xcode-select --install`
- Python 3 (for node-gyp): Usually comes with macOS

### Docker Issues
If Docker tests fail:
- Make sure Docker Desktop is running
- Check Docker has enough resources allocated
- Try: `docker system prune` to free up space

### Permission Errors
If you get permission errors:
- Make sure `node_modules` is writable
- Try: `sudo chown -R $(whoami) node_modules`

## What Gets Tested

- **Unit tests**: Test individual functions and modules
- **System tests**: Test full profiling workflow (time + heap profiles)
- **Integration**: Verify profiles can be generated and contain expected data

The system tests are the most important as they verify the entire profiling pipeline works correctly.



