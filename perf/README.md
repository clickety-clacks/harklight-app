# Harklight iOS performance adapter

From the App checkout root, run:

```sh
PERF_DEVICE=iphone \
PERF_SERVER_DIR=/absolute/path/to/harklight-server \
HARKLIGHT_E2E_AGENT=/absolute/path/to/harklight-agent \
perf/run /absolute/path/to/new-output
```

Use `PERF_DEVICE=ipad` for the other simulator leg. Use separate checkouts for
parallel legs. The benchmark generates its own Xcode project and scheme from
`perf/project.yml`.
The runner creates a fresh simulator and a disposable local Server stack. It
uses the Mac resource wrapper when installed.

The existing `xcode-27` simulator runner needs XcodeGen, Python 3.12 or later,
Node, OpenSSL 3 and GNU coreutils on PATH, a compatible Elixir/OTP toolchain
for the Server checkout, and the verified macOS Agent executable used by the
regular App E2E leg. Optionally set `HARKLIGHT_E2E_SERVER_PACKAGE` to a
prebuilt macOS Server package; its `BUILD_INFO` source commit must match
`PERF_SERVER_DIR`. No service or account outside the isolated stack is used.

| Journey | Measurement boundary |
| --- | --- |
| Cold open | Verify 500 items in the on-disk Inbox model, stop the fixture Server outside measurement, then launch the terminated App and wait for the newest cached row |
| Live sync burst | Send 20 concurrent FYIs from the isolated Agent and wait for the Inbox digest to reflect every arrival, without pull-to-refresh |
| Uncached Chat open | Open a distinct, previously unopened 240-entry Chat and wait for the newest entry |
| Chat scroll | Swipe six times toward older entries in a loaded 240-entry Chat, verify visible displacement, then restore the newest visible row outside measurement |

XCTest discards one warm-up and keeps the measured iteration. Live-burst
elapsed time includes Agent submission, and scroll elapsed time includes
XCTest gesture time. The adapter preserves elapsed time, logical writes, and
physical peak memory when XCTest reports them. A missing measurement stays
absent. A memory delta is never used to estimate a peak.

The separate performance App adds a display link to the main run loop in
common modes. Each callback records its arrival, frame timestamp, and target
timestamp in memory. Cold open samples from the first callback after launch.
The other journeys arm the link immediately before starting the XCTest
measurement. The test ends the window after stopping measurement, then the
App writes the buffer. The exporter uses only adjacent callbacks that both
arrived within the recorded XCTest measurement bounds of the second
iteration. The separate calibration test blocks the App main thread for
120 ms. The pair spanning the injection must have a gap at least that
long and span at least two expected refresh intervals.

| TSV metric | Observation |
| --- | --- |
| `main-thread.expected-refresh-interval` | Previous target timestamp minus previous frame timestamp |
| `main-thread.callback-gap` | Time between adjacent callback arrivals |
| `main-thread.callback-gap-excess` | Gap exceeding the previous expected refresh interval, floored at zero |
| `main-thread.callback-deadline-lateness` | Current callback arrival past its own target timestamp, floored at zero |
| `main-thread.long-callback-gaps` | Number of measured gaps at least twice the previous expected refresh interval |

These samples describe App main-thread callback scheduling. Render-server
and GPU timing require their own measurements. A count of zero means a
window had usable callbacks and none crossed the threshold. An unavailable
window produces no rows and has a reason in `measurements.json`.
[Apple’s display-link timing documentation](https://developer.apple.com/documentation/quartzcore/cadisplaylink/targettimestamp)

The output contains tab-separated observations in `samples.tsv`, fixture and
simulator metadata in `fixture.json` and `measurements.json`, and available
raw `.xcresult` bundles, per-journey XCTest metrics, display-link JSON and
recorded measurement boundaries.
The adapter exits nonzero if a journey, build, calibration or elapsed-time
export fails. Available results remain available on failure. Setup errors
include the failed phase, exit status and Swift source locations when found.
The stack root, Agent state, driver transcript and raw shell logs stay in
private temporary storage. A cleanup failure fails the run and identifies the
retained private scratch directory by basename. The shared orchestrator owns
aggregation and status.
