# Native company sign-in

Native sign-in accepts the `company` method returned by the Server's existing
`POST /v2/auth/sign-in` transaction redemption. It uses the same saved verifier,
device proof, callback matching, account retention and retry behavior as the
other methods.

For Hosted, the company browser entry is
`/account/sign-in/company?return=app&transaction=<original transaction>`.
Hosted asks for a company-specific sign-in link and owns company identification,
provider authentication and account selection. The app does not discover teams
from an email address. Completion returns
`harklight://sign-in?transaction=<original transaction>`.

The app offers company sign-in only when the existing `GET /v2/auth/methods`
response advertises `company`. An absent method keeps the offer hidden. Hosted's
browser controls and company routes are independently controlled by its company
sign-in flag. Existing
personal sign-in, passkey, invitation and manual Server entry remain available
under their current conditions. Account-lock display and saved-message handling
remain separate work.

The native transport tests cover company and existing redemption methods,
discovery with company absent or present, and the Hosted company transaction URL
and callback. Those fixture tests do not establish a real provider or physical
iPhone/iPad completion; simulator browser continuation requires the isolated
Hosted fixture and stand-in identity provider.

The normal simulator UI selector
`HarklightUITests/HarklightUITests/testHostedCompanySignInAndColdRelaunchAgainstIsolatedStack`
uses the existing Debug simulator redirect coordinator. Supply the isolated
`HARKLIGHT_HOSTED_FIXTURE_ORIGIN` and a fresh `HARKLIGHT_E2E_SIGNUP_ATTEMPT`;
optionally supply `HARKLIGHT_HOSTED_FIXTURE_QUESTION` to check a message in the
intended account. The coordinator follows the App-owned `launch.url`, enters the
generated same-origin company link and the local provider, verifies the original
transaction and intended person/device on the real Server, then supplies the
matching callback. The test checks native account opening and cold relaunch.
Retain the coordinator's matching result alongside the XCTest result; a skipped
selector or native-only assertion is not joined company sign-in proof.

After company redemption, the receipt requires the active enrollment, live
presentation and running native profile to match the returned person/device.
The receipt belongs to the initiating task and is emitted synchronously when
that activation generation publishes the live profile. Its receipt token binds
once to the first activation generation, so an inheriting replacement task cannot
claim it. Cancellation before that
publication or a superseded generation produces no receipt, including when a
replacement opens the same profile. Normal dismissal after publication keeps the
successful receipt. The opted-in Debug
simulator handoff also writes `company-result.json` with only the returned
`method`, `person_id` and `device_id`. The coordinator compares those identifiers
with the intended fixture person and real Server device record. It contains no
bearer, verifier, cookie or device proof and is unavailable in ordinary builds.

In the opted-in Debug path, cancellation is checked before ownership transfers to
a dedicated activation task. That task owns the publication outcome; normal
navigation removing the sign-in view does not cancel it. Its own cancellation and
activation-generation checks remain in force. Ordinary builds retain their
existing activation path.

## Self-hosted Server

Choose **Sign in to a Server**, enter the HTTPS dashboard address, and continue.
The selected Server's `GET /v2/auth/methods` controls the company offer. When it
advertises `company`, **Sign in with your company** opens
`/sign-in/company?return=app&transaction=<original transaction>` on that exact
Server origin. This differs from the Hosted `/account/sign-in/company` entry.
The existing browser sheet validates the original transaction on return and
uses the existing native proof redemption, retry and account activation APIs.
The current add-account context is retained. The app introduces no email lookup,
account chooser or account creation rule.

The owner-code form remains available only when `owner_code` is advertised.
A company-enabled Server can offer company sign-in without owner codes. An absent
company method leaves that action hidden, including when the administrator has
left the optional company connection off. Full invitation entry and existing
personal, passkey, legacy and recovery paths keep their current conditions.
Changing Server clears the selected capabilities. No app setting enables company
sign-in; the administrator controls it on their Server.

For isolated simulator evidence use these normal UI selectors:

- `testSelectedServerCompanyOfferKeepsOwnerCodeConditional` checks the selected
  Server on/off offer, owner-code visibility, change-Server and invitation return.
- `testServerCompanySignInAndColdRelaunchAgainstIsolatedStack` uses
  `HARKLIGHT_SERVER_FIXTURE_ORIGIN` and `HARKLIGHT_E2E_SIGNUP_ATTEMPT` with the
  existing Debug simulator handoff and real local-provider coordinator.
- `testServerOwnerCodeAndColdRelaunchAgainstIsolatedStack` uses
  `HARKLIGHT_SERVER_FIXTURE_ORIGIN` and a synthetic
  `HARKLIGHT_SERVER_FIXTURE_OWNER_CODE` with company off.

Optionally set `HARKLIGHT_SERVER_FIXTURE_QUESTION` for a fixture message assertion.
The exact packaged Server, provider binding, original transaction, callback,
active native receipt and real Server device association must accompany XCTest
results. A receipt proves activation independently of a later Inbox assertion.
Preserve any failed UI step and baseline comparison separately; neither a skipped
selector nor a cached principal establishes a complete UI journey. Simulator
stand-in evidence establishes no physical-device or real-provider timing claim.
