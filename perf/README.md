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
`perf/project.yml`; it does not add tests to the normal App or E2E schemes.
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
| Cold open | Launch the terminated App with 500 cached synthetic messages and wait for the newest Inbox row |
| Live sync burst | Send 20 concurrent FYIs from the isolated Agent and wait for the Inbox digest to reflect every arrival, without pull-to-refresh |
| Uncached Chat open | Open a distinct, previously unopened 240-entry Chat and wait for the newest entry |
| Chat scroll | Swipe six times toward older entries in a loaded 240-entry Chat |

XCTest discards one warm-up and records one observation per available metric
for each test. Live-burst elapsed time includes Agent/driver submission time,
and scroll elapsed time includes XCTest gesture time. These are end-to-end
observations. Clock, hitch, storage and physical-memory metrics are requested
for the App process, and the adapter preserves the metrics actually reported
by XCTest. A metric the simulator does not report stays absent. Memory
start/end or growth is never substituted for a peak. `measurements.json`
lists each journey's emitted metric identifiers.

The output contains tab-separated raw observations in `samples.tsv`, fixture
and simulator metadata in `fixture.json` and `measurements.json`, and any
available raw `.xcresult` bundles and per-journey metrics JSON. The adapter
exits nonzero if a journey, build, or metrics export fails. Result bundles and
any successful samples remain available on failure. The stack root, Agent
state, driver transcript and raw shell logs stay in private temporary storage
and are not published. The shared orchestrator owns aggregation and status.
