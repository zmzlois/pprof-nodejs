#!/bin/bash

# Simple test script for macOS
# This runs the tests that work on macOS

set -e

echo "=== Testing pprof-nodejs on macOS ==="
echo ""

# Check prerequisites
echo "Checking prerequisites..."
if ! command -v node &> /dev/null; then
  echo "ERROR: Node.js not found. Please install Node.js 18+"
  exit 1
fi

NODE_VERSION=$(node -v | cut -d'v' -f2 | cut -d'.' -f1)
if [ "$NODE_VERSION" -lt 18 ]; then
  echo "ERROR: Node.js 18+ required. Found: $(node -v)"
  exit 1
fi

echo "✓ Node.js $(node -v)"

if ! command -v docker &> /dev/null; then
  echo "WARNING: Docker not found. System tests will be skipped."
  DOCKER_AVAILABLE=false
else
  echo "✓ Docker available"
  DOCKER_AVAILABLE=true
fi

echo ""

# Install dependencies
echo "=== Installing dependencies ==="
npm install

# Compile TypeScript
echo ""
echo "=== Compiling TypeScript ==="
npm run compile

# Build native bindings
echo ""
echo "=== Building native bindings ==="
npm run build

# Run unit tests
echo ""
echo "=== Running unit tests ==="
npm run test:js

echo ""
echo "✓ Unit tests passed!"

# Run system test if Docker is available
if [ "$DOCKER_AVAILABLE" = true ]; then
  echo ""
  echo "=== Running system test in Docker ==="
  echo "This will test the full profiling workflow..."
  
  # Check if Docker is running
  if ! docker info &> /dev/null; then
    echo "WARNING: Docker is not running. Start Docker Desktop and try again."
  else
    # Build test image
    docker build -f system-test/Dockerfile.linux \
      --build-arg NODE_VERSION=20 \
      -t pprof-macos-test system-test/ || {
      echo "ERROR: Docker build failed"
      exit 1
    }
    
    # Run test
    docker run --rm \
      -v "$(pwd):/src" \
      pprof-macos-test \
      /src/system-test/test.sh || {
      echo "ERROR: System test failed"
      exit 1
    }
    
    echo ""
    echo "✓ System test passed!"
  fi
else
  echo ""
  echo "⚠ Skipping system test (Docker not available)"
  echo "  Install Docker Desktop to run system tests"
fi

echo ""
echo "=== All macOS-compatible tests passed! ==="
echo ""
echo "Note: Some Linux-specific tests (asan, tsan, valgrind) are skipped on macOS."
echo "These are only needed for advanced memory debugging and are typically run in CI."



