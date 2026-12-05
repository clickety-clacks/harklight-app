#!/bin/sh
set -eu

fail() {
    printf '%s\n' "$1" >&2
    exit 2
}

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
ACTION=${1:-test}
DEVICE_ID=${HARKLIGHT_SIMULATOR_ID:-}
BUNDLE_ID=co.clicketyclacks.Harklight

case "$ACTION" in
    build|build-for-testing|test|test-guided-tls|run|host-test|host-run|native-host-test) ;;
    *) fail "Usage: Scripts/verify.sh [build|build-for-testing|test|test-guided-tls|run|host-test|host-run|native-host-test]" ;;
esac

# Shared test hosts may install a local native-resource launcher. Keep hosted
# CI and developer machines without that tool on the existing path.
RESOURCE_LAUNCHER=/Users/Shared/mac-test-resources/mac-test-resources.py
if [ -f "$RESOURCE_LAUNCHER" ] && [ -z "${MAC_TEST_RUN_ID:-}" ]; then
    case "$ACTION" in
        host-test|host-run) ;;
        native-host-test|build-for-testing)
            exec python3 "$RESOURCE_LAUNCHER" run -- "$0" "$@"
            ;;
        *)
            if [ -n "$DEVICE_ID" ]; then
                # Explicit destinations belong to the caller, so leave their
                # lifecycle with the caller and never delete them.
                exec python3 "$RESOURCE_LAUNCHER" run -- "$0" "$@"
            fi
            # Pick an eligible device type/runtime, then create a private
            # device under the launcher's short allocation lock.
            SIM_SPEC=$(xcrun simctl list runtimes --json | python3 -c '
import json, re, sys
for runtime in json.load(sys.stdin)["runtimes"]:
    version = re.search(r"iOS-(\d+)(?:-|$)", runtime["identifier"])
    if runtime.get("isAvailable") and version and int(version.group(1)) >= 27:
        for device in runtime.get("supportedDeviceTypes", []):
            if device.get("productFamily") == "iPhone":
                print(device["identifier"], runtime["identifier"])
                sys.exit(0)
sys.exit("No eligible iOS simulator type/runtime is installed.")
')
            set -- $SIM_SPEC
            exec python3 "$RESOURCE_LAUNCHER" run --simulator "$1" "$2" -- "$0" "$ACTION"
            ;;
    esac
fi
if [ -f "$RESOURCE_LAUNCHER" ] && [ -n "${MAC_TEST_RUN_ID:-}" ] && [ -z "$DEVICE_ID" ] && [ -n "${MAC_TEST_SIMULATOR_UDID:-}" ]; then
    DEVICE_ID=$MAC_TEST_SIMULATOR_UDID
fi

if [ "$ACTION" = native-host-test ]; then
    cd "$ROOT/NativeHost"
    xcrun swift test
    exec node --test TestsJS/*.test.js
fi
if [ "$ACTION" = host-test ] || [ "$ACTION" = host-run ]; then
    if [ "$ACTION" = host-test ]; then
        cd "$ROOT"
        python3 -m unittest discover -s HostFixture/tests -v
        exec node --test HostFixture/tests/test_app.js
    fi
    if [ -n "${ATTENTION_FIXTURE_PAIR_FILE:-}" ]; then
        if [ -n "${ATTENTION_FIXTURE_TRACE_FILE:-}" ]; then
            exec python3 "$ROOT/HostFixture/host.py" --port "${ATTENTION_FIXTURE_PORT:-0}" --pair-secret-file "$ATTENTION_FIXTURE_PAIR_FILE" --trace-file "$ATTENTION_FIXTURE_TRACE_FILE"
        fi
        exec python3 "$ROOT/HostFixture/host.py" --port "${ATTENTION_FIXTURE_PORT:-0}" --pair-secret-file "$ATTENTION_FIXTURE_PAIR_FILE"
    fi
    exec python3 "$ROOT/HostFixture/host.py" --port "${ATTENTION_FIXTURE_PORT:-0}"
fi
if [ "$ACTION" = test ] || [ "$ACTION" = test-guided-tls ] || [ "$ACTION" = build-for-testing ]; then
    "$ROOT/Scripts/prepare-test-tls.sh"
fi
if [ "$ACTION" != build-for-testing ] && [ -z "$DEVICE_ID" ]; then
    DEVICE_ID=$(xcrun simctl list devices available --json | python3 -c '
import json, re, sys
devices = []
for runtime, entries in json.load(sys.stdin)["devices"].items():
    version = re.search(r"iOS-(\d+)(?:-|$)", runtime)
    if version and int(version.group(1)) >= 27:
        devices.extend(device for device in entries if device.get("isAvailable"))
devices.sort(key=lambda device: device.get("state") != "Booted")
if not devices:
    sys.exit("No available iOS 27 or newer simulator can run this app. Set HARKLIGHT_SIMULATOR_ID to an eligible destination.")
print(devices[0]["udid"])
')
fi
# The real sign-in UI test uses the platform HTTPS trust path against its
# synthetic loopback server. Trust only the generated fixture CA on this
# selected test simulator; the app has no certificate bypass.
if [ "$ACTION" = test ]; then
    case "${HARKLIGHT_ONLY_TESTING:-}" in
        ""|*HarklightUITests*)
            xcrun simctl boot "$DEVICE_ID" 2>/dev/null || true
            xcrun simctl bootstatus "$DEVICE_ID" -b
            xcrun simctl keychain "$DEVICE_ID" add-root-cert "$ROOT/TestResources/guided-local-tls.pem"
            ;;
    esac
fi

(cd "$ROOT" && xcodegen generate)

PROJECT="$ROOT/Harklight.xcodeproj"
SCHEME=Harklight
DESTINATION="platform=iOS Simulator,id=$DEVICE_ID"
if [ "$ACTION" = build-for-testing ]; then
    DESTINATION="generic/platform=iOS Simulator"
fi
DERIVED_DATA="$ROOT/DerivedData"

case "$ACTION" in
    build-for-testing)
        # Compile every scheme test target and the separate NativeHost package without running tests.
        xcodebuild -project "$PROJECT" -scheme "$SCHEME" -destination "$DESTINATION" \
            -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build-for-testing
        cd "$ROOT/NativeHost"
        exec xcrun swift build --build-tests
        ;;
    build)
        exec xcodebuild -project "$PROJECT" -scheme "$SCHEME" -destination "$DESTINATION" \
            -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build
        ;;
    test|test-guided-tls)
        set --
        if [ "$ACTION" = test-guided-tls ]; then
            set -- -only-testing:HarklightTests/NativeGuidedTLSTests
        elif [ -n "${HARKLIGHT_ONLY_TESTING:-}" ]; then
            for test_id in $HARKLIGHT_ONLY_TESTING; do
                set -- "$@" "-only-testing:$test_id"
            done
        fi
        # Screenshot pages are an opt-in capture driver, outside acceptance suites.
        if [ "${HARKLIGHT_CAPTURE_PREVIEW_PAGE:-}" != 1 ]; then
            set -- "$@" -skip-testing:HarklightUITests/SampleWorkspaceUITests/testPreviewPageCapturesInboxAndDetail
        fi
        # A test that runs past this many seconds fails by itself instead of holding the run.
        if [ -n "${HARKLIGHT_TEST_TIME_ALLOWANCE:-}" ]; then
            set -- "$@" -test-timeouts-enabled YES \
                -default-test-execution-time-allowance "$HARKLIGHT_TEST_TIME_ALLOWANCE" \
                -maximum-test-execution-time-allowance "$HARKLIGHT_TEST_TIME_ALLOWANCE"
        fi
        # Start tests on a fully booted simulator. A UI test runner started while
        # the device is still finishing its boot can stall before its first test.
        if [ "${HARKLIGHT_BOOT_SIMULATOR_FIRST:-}" = 1 ]; then
            xcrun simctl bootstatus "$DEVICE_ID" -b
        fi
        exec xcodebuild -project "$PROJECT" -scheme "$SCHEME" -destination "$DESTINATION" \
            -derivedDataPath "$DERIVED_DATA" -collect-test-diagnostics never CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- "$@" test
        ;;
    run)
        if [ -f "$RESOURCE_LAUNCHER" ] && [ -n "${MAC_TEST_RUN_ID:-}" ] && [ "$DEVICE_ID" = "${MAC_TEST_SIMULATOR_UDID:-}" ]; then
            xcrun simctl boot "$DEVICE_ID" 2>/dev/null || true
            xcrun simctl bootstatus "$DEVICE_ID" -b
        fi
        xcodebuild -project "$PROJECT" -scheme "$SCHEME" -destination "$DESTINATION" \
            -derivedDataPath "$DERIVED_DATA" CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- build
        APP="$DERIVED_DATA/Build/Products/Debug-iphonesimulator/Harklight.app"
        xcrun simctl install "$DEVICE_ID" "$APP"
        xcrun simctl launch "$DEVICE_ID" "$BUNDLE_ID"
        sleep 2
        SCREENSHOT="$DERIVED_DATA/Harklight-$DEVICE_ID.png"
        xcrun simctl io "$DEVICE_ID" screenshot --display=primary "$SCREENSHOT"
        DEVELOPER_DIR=$(xcode-select -p)
        SIMULATOR_APP="$DEVELOPER_DIR/Applications/Simulator.app"
        if [ ! -d "$SIMULATOR_APP" ]; then
            SIMULATOR_APP="$(dirname "$DEVELOPER_DIR")/Applications/Simulator.app"
        fi
        if [ -d "$SIMULATOR_APP" ]; then
            open -a "$SIMULATOR_APP" || printf 'Simulator GUI could not be opened; CoreSimulator launch and screenshot are available at %s\n' "$SCREENSHOT"
        else
            printf 'Simulator GUI app is absent; CoreSimulator launch and screenshot are available at %s\n' "$SCREENSHOT"
        fi
        ;;
esac
