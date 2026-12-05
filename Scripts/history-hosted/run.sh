#!/usr/bin/env bash
# Move the existing publication rehearsal onto one disposable hosted runner.
set -euo pipefail
umask 077
app_root=$(cd "$(dirname "$0")/../.." && pwd -P)
candidate=$(git -C "$app_root" rev-parse HEAD)
work="$RUNNER_TEMP/history-rehearsal"
logs="$work/logs"
predecessor="$work/predecessor"
server="$work/server"
fixture="$work/native"
mkdir -p "$logs"
server_pid=
approval_pid=
devices=()
stage=prepare

finish() {
    local status=$?
    if [[ -n "$approval_pid" ]]; then kill "$approval_pid" 2>/dev/null || true; fi
    if [[ -n "$server_pid" ]]; then kill "$server_pid" 2>/dev/null || true; wait "$server_pid" 2>/dev/null || true; fi
    for device in "${devices[@]+"${devices[@]}"}"; do xcrun simctl shutdown "$device" >/dev/null 2>&1 || true; done
    if [[ $status != 0 ]]; then
        mkdir -p "$RUNNER_TEMP/history-diagnostics"
        # Never publish fixture state, invitations, approval codes or raw logs.
        for log in "$logs"/*.log; do
            [[ -f "$log" ]] || continue
            sed -nE '/Test (Case|Suite).* (passed|failed)|Executed [0-9]+ tests?|\*\* (TEST|BUILD) (SUCCEEDED|FAILED) \*\*/p' "$log" |
                tail -60 > "$RUNNER_TEMP/history-diagnostics/$(basename "$log")"
        done
        printf 'History rehearsal exited with status %s. See the failed Actions step.\n' "$status" \
            > "$RUNNER_TEMP/history-diagnostics/status.txt"
        printf 'Failed stage: %s\n' "$stage" >> "$RUNNER_TEMP/history-diagnostics/status.txt"
        # Source compilation has no enrollment material; retain a short error tail.
        if [[ "$stage" == server-build || "$stage" == hex ]]; then
            tail -80 "$logs/$stage.log" > "$RUNNER_TEMP/history-diagnostics/build-tail.log"
        fi
    fi
    exit "$status"
}
trap finish EXIT

git init --quiet "$server"
git -C "$server" remote add origin https://github.com/clickety-clacks/harklight-server.git
git -C "$server" fetch --quiet --depth 1 origin "$HISTORY_SERVER_COMMIT"
git -C "$server" checkout --quiet --detach FETCH_HEAD
HISTORY_SERVER_COMMIT=$(git -C "$server" rev-parse HEAD)
fixture_driver="$server/scripts/history-continuity/source-fixture.sh"
stage=hex
mix local.hex --force > "$logs/hex.log" 2>&1
printf 'Building job-local Server fixture from %s\n' "$HISTORY_SERVER_COMMIT"
stage="server-build"
"$fixture_driver" build "$fixture" "$HISTORY_SERVER_COMMIT" > "$logs/server-build.log" 2>&1
stage="server-init"
"$fixture_driver" init "$fixture" localhost > "$logs/server-init.log" 2>&1
"$fixture_driver" serve-old "$fixture" > "$logs/server-old.log" 2>&1 &
server_pid=$!

git init --quiet "$predecessor"
git -C "$predecessor" remote add origin https://github.com/clickety-clacks/harklight-app.git
git -C "$predecessor" fetch --quiet --depth 1 origin "$HISTORY_PREDECESSOR_REF"
git -C "$predecessor" checkout --quiet --detach FETCH_HEAD
export HARKLIGHT_HISTORY_PREDECESSOR_COMMIT
HARKLIGHT_HISTORY_PREDECESSOR_COMMIT=$(git -C "$predecessor" rev-parse HEAD)
# Reuse the release rehearsal's simulator-only enrollment and history driver.
git -C "$predecessor" apply "$app_root/Scripts/history-hosted/predecessor.patch"
printf 'App predecessor=%s candidate=%s\n' "$HARKLIGHT_HISTORY_PREDECESSOR_COMMIT" "$candidate"

xcrun simctl list devices available -j > "$work/available-devices.json"
python3 - "$work/available-devices.json" > "$work/destinations" <<'PY'
import json, re, sys
devices = json.load(open(sys.argv[1]))["devices"]
for family in ("iPhone", "iPad"):
    choices = [(runtime, device["deviceTypeIdentifier"])
               for runtime, entries in devices.items()
               if (m := re.search(r"iOS-(\d+)", runtime)) and int(m[1]) >= 27
               for device in entries
               if device.get("isAvailable") and device.get("deviceTypeIdentifier", "").startswith(
                   "com.apple.CoreSimulator.SimDeviceType." + family)]
    if not choices:
        raise SystemExit("No available iOS 27 or newer " + family + " destination")
    runtime, device_type = sorted(choices)[-1]
    print(family, device_type, runtime)
PY

while read -r family device_type runtime; do
    stage="$family-predecessor"
    device=$(xcrun simctl create "History-$family-$GITHUB_RUN_ID" "$device_type" "$runtime")
    devices+=("$device")
    export HARKLIGHT_SIMULATOR_ID="$device" HARKLIGHT_BOOT_SIMULATOR_FIRST=1
    xcrun simctl boot "$device"
    xcrun simctl bootstatus "$device" -b > "$logs/$family-boot.log" 2>&1
    xcrun simctl keychain "$device" add-root-cert "$fixture/fixture/state/tls/ca.pem"
    "$predecessor/Scripts/verify.sh" build > "$logs/$family-predecessor-build.log" 2>&1
    xcrun simctl install "$device" "$predecessor/DerivedData/Build/Products/Debug-iphonesimulator/Harklight.app"
    data=$(xcrun simctl get_app_container "$device" co.clicketyclacks.Harklight data)
    mkdir -p "$data/tmp"
    "$fixture_driver" invitation "$fixture" > "$logs/$family-invitation.log" 2>&1
    python3 - "$fixture/fixture/invitation.json" "$data/tmp/history-publication-invitation.txt" <<'PY'
import json, pathlib, sys
source, destination = map(pathlib.Path, sys.argv[1:])
destination.write_text(json.loads(source.read_text())["join_url"] + "\n")
destination.chmod(0o600)
source.unlink()
PY
    (
        # Approve the pending code emitted by the existing ordinary-UI driver.
        while :; do
            current=$(xcrun simctl get_app_container "$device" co.clicketyclacks.Harklight data 2>/dev/null) || current=
            if [[ -n "$current" && -s "$current/tmp/history-publication-code.txt" ]]; then
                "$fixture_driver" approve-fixture-device "$fixture" "$current/tmp/history-publication-code.txt" \
                    > "$logs/$family-approval.log" 2>&1
                break
            fi
            sleep 3
        done
    ) &
    approval_pid=$!
    HARKLIGHT_ONLY_TESTING=HarklightUITests/TwoDeviceServerCacheUITests/testPublicationPredecessorEnrollmentAndHistory \
        "$predecessor/Scripts/verify.sh" test > "$logs/$family-predecessor.log" 2>&1
    wait "$approval_pid"
    approval_pid=
    grep -Eq 'Test Case .*testPublicationPredecessorEnrollmentAndHistory.* passed' "$logs/$family-predecessor.log"
    installed=$(xcrun simctl get_app_container "$device" co.clicketyclacks.Harklight app)
    export HARKLIGHT_HISTORY_PREDECESSOR_BUNDLE_BUILD HARKLIGHT_HISTORY_PREDECESSOR_VERSION
    HARKLIGHT_HISTORY_PREDECESSOR_BUNDLE_BUILD=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$installed/Info.plist")
    HARKLIGHT_HISTORY_PREDECESSOR_VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$installed/Info.plist")
    xcrun simctl shutdown "$device"
    printf '%s predecessor enrollment and history: pass\n' "$family"
done < "$work/destinations"

kill "$server_pid"
wait "$server_pid" || true
server_pid=
stage="server-upgrade"
"$fixture_driver" upgrade "$fixture" > "$logs/server-upgrade.log" 2>&1
HISTORY_DASHBOARD_PORT=18447 "$fixture_driver" serve-candidate "$fixture" > "$logs/server-candidate.log" 2>&1 &
server_pid=$!
export HARKLIGHT_ISOLATED_UI_DIAGNOSTIC=1
export HARKLIGHT_HISTORY_RESULTS="$work/results"
export HARKLIGHT_DIAGNOSTIC_HISTORY_UNANSWERED_TITLE="Synthetic unanswered"
export HARKLIGHT_DIAGNOSTIC_HISTORY_ANSWERED_TITLE="Synthetic answered"
export HARKLIGHT_DIAGNOSTIC_HISTORY_DISCUSSED_TITLE="Synthetic discussed"
stage=candidate
"$app_root/Scripts/verify-history-upgrade.sh" "${devices[0]}" "${devices[1]}" \
    "$fixture/fixture/results/manifest.json" "$candidate" > "$logs/candidate.log" 2>&1
python3 - "$HARKLIGHT_HISTORY_RESULTS" "$app_root" <<'PY'
import hashlib, json, os, pathlib, sys
results, candidate = map(pathlib.Path, sys.argv[1:])
overlay = candidate / "Scripts/history-hosted/predecessor.patch"
for family in ("iPhone", "iPad"):
    result = json.loads((results / (family + ".json")).read_text())
    result.update(
        predecessor_commit=os.environ["HARKLIGHT_HISTORY_PREDECESSOR_COMMIT"],
        predecessor_build=os.environ["HARKLIGHT_HISTORY_PREDECESSOR_BUILD"],
        predecessor_bundle_build=os.environ["HARKLIGHT_HISTORY_PREDECESSOR_BUNDLE_BUILD"],
        predecessor_version=os.environ["HARKLIGHT_HISTORY_PREDECESSOR_VERSION"],
        predecessor_overlay_sha256=hashlib.sha256(overlay.read_bytes()).hexdigest(),
    )
    (results / (family + ".json")).write_text(json.dumps(result, indent=2) + "\n")
PY

# The existing Web check must use this same upgraded fixture to join the native
# observations in the existing release-gate. Independent fixtures cannot join.
stage=web
web="$work/web"
web_commit=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["source_commit"])' \
    "$fixture/sources/candidate/priv/harklight-web/manifest.json")
git init --quiet "$web"
git -C "$web" remote add origin https://github.com/clickety-clacks/harklight-web.git
git -C "$web" fetch --quiet --depth 1 origin "$web_commit"
git -C "$web" checkout --quiet --detach FETCH_HEAD
(
    cd "$web"
    npm ci
    npx playwright install chromium
) > "$logs/web-build.log" 2>&1
sudo security add-trusted-cert -d -r trustRoot -k /Library/Keychains/System.keychain \
    "$fixture/fixture/state/tls/ca.pem"
"$fixture_driver" web "$fixture" "$web" > "$logs/web.log" 2>&1
stage="release-gate"
python3 - "$fixture/fixture/results" "$HARKLIGHT_HISTORY_RESULTS" "$RUNNER_TEMP/history-proof.json" <<'PY'
import json, pathlib, sys
fixture_results, native_results, output = map(pathlib.Path, sys.argv[1:])
proof = {
    "manifest": json.loads((fixture_results / "manifest.json").read_text()),
    "results": [
        json.loads((native_results / "iPhone.json").read_text()),
        json.loads((native_results / "iPad.json").read_text()),
        json.loads((fixture_results / "web.json").read_text()),
    ],
}
output.write_text(json.dumps(proof, indent=2) + "\n")
PY
server_version=$(sed -n 's/^version=//p' "$fixture/packages/candidate/BUILD_INFO")
python3 "$server/scripts/history-continuity/verify.py" release-gate \
    "$RUNNER_TEMP/history-proof.json" "$server_version" "$HISTORY_SERVER_COMMIT"
python3 - "$RUNNER_TEMP/history-proof.json" <<'PY'
import html, json, os, pathlib, sys
proof = pathlib.Path(sys.argv[1]).read_text()
with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
    summary.write("## Connected history rehearsal\n\n")
    summary.write("iPhone: pass. iPad: pass. Web: pass. Existing release-gate: pass.\n\n")
    summary.write("All three results use the same upgraded job-local fixture. ")
    summary.write("The accepted-connected-history-proof artifact can feed the Server proof_json input at ")
    summary.write(json.loads(proof)["manifest"]["server_commit"] + ".\n\n")
    summary.write("<details><summary>Accepted history-proof.json</summary>\n\n<pre>")
    summary.write(html.escape(proof) + "</pre>\n\n</details>\n")
PY
