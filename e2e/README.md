# End-to-end tests

This repository's part of the Harklight e2e suite: the real app and its real
networking library against a real Server, with a real Agent on the other side.
The contracts are in the `harklight-e2e` repository: the entry point and
`result.json` (C2) and the area names (C3). The stack fixture and `stack.json`
(C1) are in `harklight-server`, under `scripts/e2e-stack/`.

## Entry point

```sh
e2e/run --stack <stack.json> --select <areas|all> --out <dir>
```

`HARKLIGHT_E2E_SUITE` picks the leg:

| Suite | What runs | Where |
|---|---|---|
| `app-lib` | The app's networking and data library (`NativeRelay`, `AttentionDomain`) through `swift test`, target `HarklightNativeRelayE2ETests` in `NativeRelay/Tests/E2E` | A Mac, no simulator |
| `ios-iphone` | The app on an iPhone simulator, through XCUITest | A Mac with Xcode |
| `ios-ipad` | The app on an iPad simulator, through XCUITest | A Mac with Xcode |

It also reads:

| Variable | Meaning |
|---|---|
| `HARKLIGHT_E2E_STACK_TOOL` | The stack fixture's `stack` script. Journeys call its verbs (`enroll`, `owner`, `person`, `stop`, `start`) |
| `HARKLIGHT_E2E_AGENT` | The `harklight-agent` binary under test. Journeys enroll their own agent senders and devices with it |

The leg needs Python 3.12 or later and OpenSSL 3 on `PATH` for the fixture.
Start the stack with `stack up --push-sink`: without a relay the Server refuses
push registration and the push journey is `not_run`.
A journey that skips with a message starting `does not apply:` is for a
feature the builds under test predate: it writes no row, its reason goes in
`result.json`'s `note`, and the leg can still pass. The grouped-questions
journey does this when the Agent under test has no `send --choice-groups-json`,
or when the Agent itself refuses the send with `grouped_choices_unsupported`
because the Server doesn't offer grouped questions. That journey enrolls its
own person, whose only device connects before the send and declares the app's
own API version, and its Agent declares the grouped version (2026-12-11). The
Server holds grouped sends back while any app device of the person declares an
earlier one, and other journeys' devices belong to the first person. A refusal
from the Server fails the journey, so an app whose version is too old fails it.
By hand, `--suite <name>` stands in for `HARKLIGHT_E2E_SUITE`.

`result.json` is written before anything runs, with every selected journey
`not_run`, and is rewritten as each one finishes. Each journey's log is under
`<out>/evidence/<journey id>-<test method>/`. A journey that needs something the stack lacks
(push without a capture sink, for example) is reported `not_run` with the
reason, and counts against the result.

## Journeys

Every journey is listed once in [`journeys.json`](journeys.json) with its
areas and the test that runs it; `--select` picks journeys by area. Each one
enrolls its own device and agent sender and uses titles unique to the run, so
journeys never depend on each other or on an empty inbox. They wait for
conditions with deadlines, never fixed sleeps.

| Journey | Areas |
|---|---|
| AL-01 connect, sign in, sync the inbox, resume the feed (also across a Server stop and start) | `enroll`, `feed` |
| AL-02 every message kind decoded and projected as the app shows it | `inbox`, `send`, `fyi-progress` |
| AL-03 answer shapes reach the agent; answer limits come from the Server | `answer` |
| AL-04 chat both ways with files, bytes and digests intact | `chat`, `files` |
| AL-05 push registration; focus and show; inbox order and priority; Progress dismissal | `push`, `focus-priority`, `inbox`, `fyi-progress` |
| AL-06 a message type or answer format from a newer Server is shown as the update placeholder (the message type through a stand-in, since a real Server refuses one it does not know) | `inbox` |

## Areas

[`areas.toml`](areas.toml) maps this repository's paths to the C3 areas, so
a change selects the tests of every suite that cover what it touched.

## Running a leg on GitHub

`.github/workflows/e2e.yml` runs one leg by hand on the standard `xcode-27`
runner. It builds the Server on the runner from a tag or commit
([`lib/build-server.sh`](lib/build-server.sh), the same layout as a release
package), fetches a released Agent and checks its digest, starts a stack, runs
the leg and keeps `result.json` and the evidence. The stack folder holds keys
and is never uploaded. The full run starts the same legs from `harklight-e2e`.
e2e runs are never a required check.
