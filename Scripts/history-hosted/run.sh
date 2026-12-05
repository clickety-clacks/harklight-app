#!/usr/bin/env bash
# Move the existing publication rehearsal onto one disposable hosted runner.
set -euo pipefail
umask 077
app_root=$(cd "$(dirname "$0")/../.." && pwd -P)
runner_commit=$(git -C "$app_root" rev-parse HEAD)
work="$RUNNER_TEMP/history-rehearsal"
logs="$work/logs"
predecessor="$work/predecessor"
server="$work/server"
fixture="$work/native"
mkdir -p "$logs" "$work/results"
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
printf 'App predecessor=%s runner=%s\n' "$HARKLIGHT_HISTORY_PREDECESSOR_COMMIT" "$runner_commit"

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

while read -r family device_type runtime <&3; do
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
    python3 - "$family" "$work/results" "$fixture/packages/0.1.49/BUILD_INFO" "$app_root/Scripts/history-hosted/predecessor.patch" "$runner_commit" <<'PYRESULT'
import hashlib, json, os, pathlib, sys
family, results, build_info, overlay, runner_commit = sys.argv[1:]
server = dict(line.split("=", 1) for line in pathlib.Path(build_info).read_text().splitlines() if "=" in line)
result = {
    "platform": family,
    "coverage": "predecessor enrollment and history only",
    "outcome": "pass",
    "unattended_enrollment": "pass",
    "predecessor_history": "pass",
    "server_upgrade": "not run",
    "candidate_history": "not run",
    "app_runner_commit": runner_commit,
    "client_commit": os.environ["HARKLIGHT_HISTORY_PREDECESSOR_COMMIT"],
    "predecessor_release_build": os.environ["HARKLIGHT_HISTORY_PREDECESSOR_BUILD"],
    "client_build": os.environ["HARKLIGHT_HISTORY_PREDECESSOR_VERSION"] + " (" + os.environ["HARKLIGHT_HISTORY_PREDECESSOR_BUNDLE_BUILD"] + ")",
    "predecessor_overlay_sha256": hashlib.sha256(pathlib.Path(overlay).read_bytes()).hexdigest(),
    "fixture_source_commit": os.environ["HISTORY_SERVER_COMMIT"],
    "server_version": server["version"],
    "server_commit": server["source_commit"],
    "observations": {
        "unanswered_title": "Synthetic unanswered",
        "answered_title": "Synthetic answered",
        "answer": "Synthetic answer",
        "discussion_title": "Synthetic discussed",
        "discussion": "Synthetic discussion",
    },
}
pathlib.Path(results, family + ".json").write_text(json.dumps(result, indent=2) + "\n")
print(json.dumps(result, sort_keys=True))
PYRESULT
    xcrun simctl shutdown "$device"
    printf '%s predecessor enrollment and history: pass\n' "$family"
done 3< "$work/destinations"

python3 - "$work/results" <<'PYSUMMARY'
import html, os, pathlib, sys
results = pathlib.Path(sys.argv[1])
with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
    summary.write("## Predecessor enrollment and history\n\n")
    summary.write("iPhone: pass. iPad: pass. Fresh simulator enrollment and existing history only.\n\n")
    summary.write("Server upgrade and candidate history are not exercised here; those remain in the separate release rehearsal. ")
    summary.write("These native results are separate from Ubuntu Web release proof.\n\n")
    for family in ("iPhone", "iPad"):
        summary.write(f"<details><summary>{family} result</summary>\n\n<pre>")
        summary.write(html.escape((results / (family + ".json")).read_text()))
        summary.write("</pre>\n\n</details>\n")
PYSUMMARY
