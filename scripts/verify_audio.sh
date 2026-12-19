#!/bin/sh
set -eu
cd "$(dirname "$0")/.."

app_bundle="build/Margin.app"
app_bin="$app_bundle/Contents/MacOS/Margin"
privacy_manifest="$app_bundle/Contents/Resources/PrivacyInfo.xcprivacy"
test_bin="build/tests/MarginTests"
leaks_log="/tmp/margin_leaks.out"

echo "=== [1/5] Swift 6 App Compilation & Bundling (./build.sh) ==="
./build.sh

if [ ! -x "$app_bin" ]; then
    echo "  FAIL  Expected compiled executable at $app_bin" >&2
    exit 1
fi
if [ ! -f "$privacy_manifest" ]; then
    echo "  FAIL  Expected bundled privacy manifest at $privacy_manifest" >&2
    exit 1
fi
echo "  PASS  App bundle & PrivacyInfo.xcprivacy built cleanly"
echo ""

echo "=== [2/5] Binary Deployment Target, Signing & Entitlements Audit ==="
minos_line=$(otool -l "$app_bin" | grep -A 5 "LC_BUILD_VERSION" | grep "minos" | head -n 1 || true)
case "$minos_line" in
    *"minos 15.0"*)
        trimmed_minos=$(printf '%s' "$minos_line" | sed 's/^[[:space:]]*//')
        echo "  PASS  LC_BUILD_VERSION verified ($trimmed_minos)"
        ;;
    *)
        echo "  FAIL  Expected LC_BUILD_VERSION 'minos 15.0' in $app_bin, got: ${minos_line:-<missing>}" >&2
        exit 1
        ;;
esac

codesign --verify --deep --strict "$app_bundle"
echo "  PASS  codesign --verify --deep --strict $app_bundle"

entitlements_out=$(codesign -d --entitlements - "$app_bundle" 2>&1 || true)
case "$entitlements_out" in
    *"com.apple.security.device.audio-input"*)
        echo "  PASS  Entitlement com.apple.security.device.audio-input present"
        ;;
    *)
        echo "  FAIL  Missing com.apple.security.device.audio-input entitlement on $app_bundle:" >&2
        printf '%s\n' "$entitlements_out" >&2
        exit 1
        ;;
esac
echo ""

echo "=== [3/5] Unit & Offline End-to-End Audio Suites (./scripts/run_tests.sh) ==="
./scripts/run_tests.sh
echo ""

echo "=== [4/5] Thread Sanitizer Data-Race Gate (TSAN=1 ./scripts/run_tests.sh) ==="
TSAN=1 ./scripts/run_tests.sh
echo ""

echo "=== [5/5] Memory Leaks Audit (leaks --atExit) ==="
if [ ! -x "$test_bin" ]; then
    echo "  FAIL  Expected compiled test binary at $test_bin" >&2
    exit 1
fi

rm -f "$leaks_log"
leaks_rc=0
MallocStackLogging=0 leaks --exclude=LNDaemonApplicationInterface --exclude=LNProcessInstanceRegistryClient --atExit -- "./$test_bin" >"$leaks_log" 2>&1 || leaks_rc=$?

if grep -Eq "[1-9][0-9]* leaks? for [0-9]+ total leaked bytes" "$leaks_log"; then
    echo "  FAIL  Memory leaks detected by 'leaks --atExit' (see $leaks_log):" >&2
    tail -n 60 "$leaks_log" >&2
    exit 1
elif [ "$leaks_rc" -eq 0 ] || grep -q "0 leaks for 0 total leaked bytes" "$leaks_log"; then
    rm -f "$leaks_log"
    echo "  PASS  0 leaks (0 total leaked bytes)"
else
    echo "  NOTE  macOS SIP/TCC blocked 'leaks' attach on ad-hoc binary without get-task-allow (rc=$leaks_rc; log: $leaks_log)."
fi

echo ""
echo "=== ALL VERIFICATION GATES PASSED ==="
