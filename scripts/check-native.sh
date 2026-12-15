#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
run_tests() {
  swift test --scratch-path .local/swift-build --cache-path .local/swift-cache \
    --config-path .local/swift-config --security-path .local/swift-security "$@"
}

# Appearance renders are opt-in. Use the real OS accessibility preference in
# separate processes: SwiftUI's contrast environment cannot be overridden by a
# window appearance. Restore the developer/runner's original preference on exit.
if [ -n "${RECOLLECT_SNAPSHOT_DIR:-}" ]; then
  original_contrast=$(defaults read com.apple.universalaccess increaseContrast 2>/dev/null || true)
  restore_contrast() {
    case "$original_contrast" in
      0|1) defaults write com.apple.universalaccess increaseContrast -bool "$original_contrast" ;;
      *) defaults delete com.apple.universalaccess increaseContrast ;;
    esac
  }
  trap restore_contrast 0
  trap 'exit 130' 2
  trap 'exit 143' 15
  defaults write com.apple.universalaccess increaseContrast -bool false
  run_tests
  defaults write com.apple.universalaccess increaseContrast -bool true
  RECOLLECT_HIGH_CONTRAST=1 run_tests --skip-build --filter BrandVisualTests
else
  run_tests
fi

# Vision's first model load can stall the timing-sensitive tests when run in parallel.
RECOLLECT_RUN_VISION_TESTS=1 run_tests --skip-build --filter LocalVisualTextTests
