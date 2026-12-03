#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
swift test --scratch-path .local/swift-build --cache-path .local/swift-cache \
  --config-path .local/swift-config --security-path .local/swift-security
