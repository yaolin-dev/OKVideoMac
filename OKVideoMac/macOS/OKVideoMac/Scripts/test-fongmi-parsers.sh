#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
source "$SCRIPT_DIR/build-environment.sh"

# An optimized, isolated test host. The deliverable is built independently by
# package-app.sh without test-only compilation conditions or test entitlements.
exec xcodebuild -quiet \
  -project "$PROJECT_DIR/OKVideoMac.xcodeproj" \
  -scheme OKVideoMac -configuration Release \
  -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "${OKVIDEOMAC_TEST_DERIVED_DATA:-/tmp/okvideo-fongmi-app-tests}" \
  "OKVIDEOMAC_SPARKLE_ROOT=${OKVIDEOMAC_SPARKLE_ROOT:-$OKVIDEOMAC_BUILD_ROOT/Sparkle}" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=YES EXCLUDED_ARCHS=x86_64 \
  ENABLE_TESTABILITY=YES ENABLE_CODE_COVERAGE=NO \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=OKVIDEO_PERFORMANCE_TEST \
  'PRODUCT_BUNDLE_IDENTIFIER=com.okvideomac.fongmiparsertests.$(PRODUCT_NAME:rfc1034identifier)' \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual ENABLE_HARDENED_RUNTIME=NO \
  "CODE_SIGN_ENTITLEMENTS=$PROJECT_DIR/Supporting/OKVideoMac.dev.entitlements" \
  -only-testing:OKVideoMacTests/FongMiAppParserTests \
  "$@" test
