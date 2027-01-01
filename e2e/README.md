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
| AL-03 answer shapes reach the agent; answer limits come from the Server; a refusal the app could not save is shown in the Error Log with Retry and stays stopped after Retry and a relaunch | `answer` |
| AL-04 chat both ways with files, bytes and digests intact | `chat`, `files` |
| AL-05 push registration; focus and show; inbox order and priority; Progress dismissal | `push`, `focus-priority`, `inbox`, `fyi-progress` |
| AL-06 a message type or answer format from a newer Server is shown as the update placeholder (the message type through a stand-in, since a real Server refuses one it does not know) | `inbox` |

The simulator legs (`ios-iphone`, `ios-ipad`) run the XCUITests in
`UITests/E2E` (target `HarklightE2EUITests`, scheme `HarklightE2E`). The runner
builds once for a simulator it creates for the leg, then runs each journey in
its own `xcodebuild test-without-building` and keeps its `.xcresult`. A small
local driver (`lib/driver.py`) does what a test on the simulator cannot: it
starts Agents and sends, answers and enrolls second devices for them, takes
every address, port and certificate from `stack.json`, and delivers the
Server's push to the simulator as Apple would (`xcrun simctl push`), from a
local stand-in for Apple (`lib/apns_sink.mjs`) the Server sends to. Where a journey needs known scores, a
local stand-in for the ranking provider (`lib/ranker.mjs`) gives them. They need
`xcodegen` and `node` on `PATH`.

| Journey | Areas |
|---|---|
| IOS-01 join by invitation, owner approves, inbox, cold relaunch; a signed-in phone and an invited device reopen their account after an unreadable store | `enroll` |
| IOS-02 answer: choice with note, Other, Seen, No comment; each in Replied. The App Store review prompt is asked for once, right after the third Request answer is confirmed (Seen does not count), and a relaunch onto answered history does not ask (through a test stand-in for the system sheet). Answers with files: a note with a picture from Photos and a pasted image, an Other with a file from Files, a grouped answer with a note and a file; each answered card shows them, and the agent reads and fetches them (does not apply before Server 0.2.103) | `answer`, `files` |
| IOS-03 single line breaks shown as written; a sent chat lands once on its bubble with no Cancel upload; chat with a picture, explicit receipts, identical queued messages retaining their cards, and a second-image upload failure with reuse of the first upload | `chat`, `files` |
| IOS-04 progress to dismissal; supersede and retract; the byline names the sending agent, and a grouped FYI card shows each sender once; the Progress detail widget: scrub to an earlier report, pick plan steps, one-report fallback; a message's inline HTML shows in place of its body (the Inbox row keeps title and body), runs its script, stays off the network, opens a tapped link in the browser, and follows a revision that changes or clears it; a page without a doctype revised to a much shorter one shrinks the view to the new page, with the file card and answer controls moving back up below it | `fyi-progress`, `inbox` |
| IOS-05 inbox order, badge, history paging, search | `inbox` |
| IOS-06 a second device stays in step; Seen from either swipe and the toolbar; a replacement keeps the earlier chat read-only | `feed` |
| IOS-07 disconnect, sign out, the owner revokes this device | `enroll` |
| IOS-08 a notification opens the right message | `push` |
| IOS-09 an administrator marks messages Not pressing or Buried and undoes it; Buried follows how the message was opened; an ordinary account sees and sends nothing | `inbox`, `focus-priority` |
| IOS-10 the open message joins a thread (a Server that gives each message its own thread): it stays open and shows its thread as a picked threaded message does, on iPhone, iPad and an unfolded Duo; on iPhone and iPad, shaking over a message picked in that thread shows the diagnostics report for the tap, which Copy puts on the clipboard; on iPhone, a lone message reached with Previous from inside a thread stays mounted when it joins a thread, and Back shows that new thread with the message highlighted | `inbox` |
| IOS-11 a comment in the Inbox list on a message in a thread opens that message inside its thread with its Chat open, on iPhone, iPad (also while the message is already open) and an unfolded Duo | `inbox`, `chat` |
| UP-03 a Server upgrade keeps messages, answers and chat; an app update keeps the account and messages | `upgrade` |

The IOS-04 widget journey requires a Server that records `step` and
`plan_revision` on new Progress segments. It also sends reports before adding
a plan to exercise absent snapshots. It verifies note selection, step
highlighting on the bar, and active-step spinner motion. Its several-active-steps
part runs only when the Server advertises `features.progress_plan_current_steps`.

The IOS-04 inline HTML journey sends the page with `send --html-file` and changes
and clears it with `revise --html-file` and `revise --clear-html` (Agent 0.2.57
and later). With an older Agent it sends the message, then sets and clears `html`
with `revise --message-json`.
The message carries a file. Its card is checked below the page only when the
Server advertises `features.message_files` (feature-flags JSON
`{"message_files": true}`, passed with `stack up --feature-flags`); otherwise
only the answer controls are checked.

`upgrade` belongs to version cell C and is never part of `all`. A cell C leg
gets one input: `HARKLIGHT_E2E_UPGRADE_SERVER_PACKAGE` runs the Server upgrade,
`HARKLIGHT_E2E_CELL=C` with `HARKLIGHT_E2E_PREVIOUS_APP_COMMIT` runs the app
update; the other upgrade journey is left out.

## Release checks

[`release/customer_boundary_journey.py`](release/customer_boundary_journey.py)
is the release owner's customer-boundary Check A journey. It builds fixture
`.xcarchive` bundles and runs `ci_scripts/check_customer_references.py` on them:
a clean archive passes with an owner-only receipt naming the build, and an
archive that ships an internal record ID, a local path, a private host or
link, a dead public link or a missing bundle file is blocked with each one in
the receipt. An approved allowlist entry lets its passage ship. It then runs
`ci_scripts/ci_post_xcodebuild.sh` with Xcode Cloud's variables: a blocked
archive fails the **Public testflight** archive action, other workflows only
warn, and pull request builds and non-archive actions skip the check. It needs
Python 3 and internet access for the public links. The release owner runs it
before a release:

```sh
python3 e2e/release/customer_boundary_journey.py
```

## Areas

[`areas.toml`](areas.toml) maps this repository's paths to the C3 areas, so
a change selects the tests of every suite that cover what it touched.

## Running a leg on GitHub

`.github/workflows/e2e.yml` runs one leg by hand on the standard `xcode-27`
runner. It builds the Server on the runner from a tag or commit
([`lib/build-server.sh`](lib/build-server.sh), the same layout as a release
package), fetches a released Agent and checks its digest, starts a stack, runs
the leg and keeps `result.json` and the evidence. `upgrade_server_ref` and
`previous_app_commit` run the upgrade journeys. The stack folder holds keys
and is never uploaded. The full run starts the same legs from `harklight-e2e`.
This workflow is optional. The Hosted signup and sign-in check below is required before release.

### Hosted simulator journeys

The private Hosted fixture runs `hosted-ios-iphone` and `hosted-ios-ipad`
through the same `e2e/run` entry point, with its real released Server in
`--stack`. Each leg reports IOS-01(a) unreadable-store recovery and IOS-07
session sign-out. The public simulator legs cover invitation enrollment,
invited-device recovery, disconnect and revocation.

Supply `HARKLIGHT_HOSTED_FIXTURE_ORIGIN`, `HARKLIGHT_HOSTED_FIXTURE_EMAIL`,
`HARKLIGHT_HOSTED_FIXTURE_MAIL`, `HARKLIGHT_HOSTED_FIXTURE_AGENT` (the name
recorded by `hosted-stack connect-agent` for the same account), and
`HARKLIGHT_HOSTED_FIXTURE_REVISION`.
Set `HARKLIGHT_HOSTED_FIXTURE_ACCOUNT` when the email flow offers an account
picker. Run each device with an isolated mailbox and account fixture. Each
leg writes its own result with the app, Hosted and Server revisions for
the Hosted result merge.

### Debug simulator signup handoff

The isolated browser coordinator can select the App-owned redirect handoff
by supplying `TEST_RUNNER_HARKLIGHT_E2E_SIGNUP_ATTEMPT` to the signup test.
The value is a fresh 32-character lowercase hexadecimal attempt ID. Only the
opted-in Debug simulator App consumes the redirect. Signup still uses the
existing pending native transaction and redemption. Ordinary signup and
returning sign-in use their usual paths.

The coordinator reads readiness from `launch.url` in the App's
`tmp/harklight-e2e-signup/<attempt>` directory, claims it once, and stages
`callback.url` atomically. Use the fixture's advertised HTTPS loopback origin
and port. The App claims and removes the redirect privately. `await.closed`
reports closure only. After the corresponding fixed native assertion marker
and exact XCTest pass, the coordinator publishes `signup.passed` or
`returning.passed` as an empty, owner-only file without replacing an existing
receipt. Keep the directory through both tests and remove it after both
peers stop. The browser coordinator supplies the web form and Checkout
assertions and retains no URL evidence.

Run the matching, mismatched and invalid-attempt canary selectors in
`HarklightUITests` first. The mismatch case verifies the await stays pending
until the test cancels it. These cases exercise the private handoff without
opening a browser or redeeming a signup.

### Hosted signup and sign-in before release

From a `harklight-e2e` checkout with the prerelease runner, use the following
command until the current app release includes these tests. Replace the
first supported app revision below with the exact candidate under test.

```sh
lib/full-run.sh run --candidate app=9df2492907024c8436efc96500dad320333fa875 --out report
```

With an app release containing PR #691 or later, omit the app override to
test the default release. The runner starts the
Hosted workflow with `customer_journeys=true` and `hosted_ios_app` pinned to
that revision. Its Mac job runs the paired simulator suites on an isolated
stack. Both `hosted-ios-iphone/result.json` and `hosted-ios-ipad/result.json`
in the merged report must pass, including the signup and existing-account
rows for both trial modes.

#### Running a single phase locally

For development, run from the app checkout with Xcode, XcodeGen, Python 3 and iOS
27 or newer iPhone and iPad simulator runtimes. Use the isolated Hosted
release stack with a synthetic mailbox. Set `STACK` to its JSON path and
`OUT` to a private output directory. Logs and XCTest results may contain
sign-in codes. The JSON must include `hosted.site_url` (fixture HTTPS),
`hosted.site_ca_file` (local path) and `hosted.mail_url`. For a remote stack,
forward both ports to the same local ports and copy the fixture CA locally.

The Hosted suite owns the phase changes. Run one command per phase.

1. After beta ends, open public signup with the 15-day no-card trial.
   Run `e2e/hosted-signup "$STACK" no_card "$OUT/no_card"`.
2. Switch to the 15-day card trial. Configure Stripe **test** Checkout and
   test webhooks on the stack. Never supply Stripe keys to the app.
   Run `HARKLIGHT_STRIPE_TEST_CHECKOUT=1 e2e/hosted-signup "$STACK" card "$OUT/card"`
   only with that test configuration. Without it the test stops before
   payment and fails.
3. Approve a fresh invite, complete no-card signup and connect an agent.
   Send its first question with a unique title and leave it unanswered.
   Export `HARKLIGHT_HOSTED_FIXTURE_EMAIL` with the approved email address
   and `HARKLIGHT_HOSTED_FIXTURE_QUESTION` with the title.
   Run `e2e/hosted-signup "$STACK" invite "$OUT/invite"`.

Both public phases require iPhone and iPad to start from Sign up, verify
email, finish any required test Checkout, return to the app and reopen Inbox
after a cold launch. Each then reinstalls the app and signs in to the same
account with a fresh email code. The invite phase requires the approved
account's iPhone Inbox to show the matching request. Every selected test
must pass. A skip or a stop on the payment page fails the run. Use the
printed addresses for Hosted trial and Server session readbacks.

The Chat receipt journey wraps only its isolated authenticated test transport to hold the first committed reply response while feed/readback continue. Same-item sends remain serialized: a second identical message stays queued until release. The image-failure journey imports two generated PNGs through the normal importer, forwards the first upload to the fixture Server, and rejects only the second until explicit test recovery. It checks retained text/files, explicit Retry upload, no cancellation on a demonstrably pending card after reply handoff but before Server commit, one committed reply, and no repeated first upload. The same image card and ordered preview rows must survive reopening Chat and a cold app launch. A separate journey holds the first reply before sending, queues a second image message, cancels it back to the original text/files, and proves only the first reply commits, including after relaunch. Neither control is present without the DEBUG real-sign-in test flags. The `chat` selection also includes the existing replacement/read-only and cold-relaunch journey.

For a named layout comparison, `HARKLIGHT_E2E_SIMULATOR_TYPE` selects an exact installed simulator device-type identifier within the suite’s device family. The runner still creates and cleans up its own simulator, uses the newest available supported runtime for that type, and fails if the requested type is unavailable. Without it, an iPhone leg runs on the newest standard iPhone (the first type simctl lists) of the newest runtime that has one, never the iPhone Duo; an iPad leg's choice is unchanged. Set `HARKLIGHT_E2E_SIMULATOR_TYPE=com.apple.CoreSimulator.SimDeviceType.iPhone-Duo` to run a leg on the Duo.

### Uncached Chat paging

IOS-03 `testNewestUncachedPageAppearsBeforeOlderHistory` creates 205 real Agent entries before enrolling the app. A DEBUG real-sign-in-only transport fixture holds every older entries response after the authenticated request succeeds. The journey requires the newest message to be visible with incomplete history before releasing it, checks unchanged position after completion, reaches the oldest entry and reopens at the saved position. The companion `testManuallyScrolledPageStaysPutWhenOlderHistoryArrives` checks the same strict position tolerance after the person scrolls to an earlier message while the older responses remain held. The fixture changes no response bytes or production paging limit. Run the same journey against baseline and candidate sources to preserve before/after evidence.

IOS-03 `testLiveEntrySurvivesFirstUncachedHistoryLoad` seeds 205 person replies from another enrolled device, with no agent replies. While the first app open holds older history, that device sends another real reply. The fixture reads only the enrolled app's saved cursor, completion state and selected item's entry identities to prove the live event was consumed and retained exactly once. It checks creation order, the manually selected message's position, complete history and cached reopening. The local `/app-chat-state` readback never changes the app model or Server.
