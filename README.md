# Harklight Client

Standalone native SwiftUI fixture app showing three sender documents: an illustrated response, a facilities point-and-note task, and an unfamiliar interface that remains inert. The sender documents determine their supported scenes and exact result shapes. The earlier `actions/1` fixture remains a compatibility regression input.

This demonstration uses fictional bundled data. The app keeps demo drafts and receipts across restarts. The Demo controls screen explains that demo outcomes are simulated and stay on this device. Normal requests and read-only details have no simulation controls.

Harklight is the current product name. The Xcode project, app target, and shared scheme are named `Harklight`. The app uses `co.clicketyclacks.Harklight` for its bundle ID. Historical `Attention` domain symbols and fixture keys remain unchanged for compatibility.

The corrected sender-document examples are bundled in `Resources/attention-client-m2-fixtures.json`. Renderer grammar and exact-result behavior are exercised by the source and tests.

The Xcode project is generated from `project.yml` with XcodeGen. Run `Scripts/verify.sh build`, `Scripts/verify.sh test`, or `Scripts/verify.sh run` with Xcode and a selected booted simulator. The default destination is the existing iPhone Duo; set `HARKLIGHT_SIMULATOR_ID` to use an iPad or another simulator for product validation. `run` installs and launches on that destination and saves a CoreSimulator screenshot. For `test`, set `HARKLIGHT_ONLY_TESTING` to space-separated test identifiers (for example `HarklightUITests/SampleWorkspaceUITests/testDesignedControlsAndComponentScreenshotsNoticesAndChat`) to run only those tests; without it the full suite runs. Desktop-window screenshots use Xcode Device Hub. Follow the repository [Harklight guidance](HARKLIGHT_GUIDANCE.md) for tests and gates.

## UI preview screenshot pages

`Scripts/capture-preview-page.py` is an opt-in capture driver for design reviews, not an acceptance test. It runs a targeted simulator UI capture through `Scripts/verify.sh test`, once in light appearance and once in dark appearance. The tool explicitly enables `HARKLIGHT_CAPTURE_PREVIEW_PAGE=1`; the wrapper excludes this driver from default and hosted CI suites, and the driver skips unless explicitly enabled. The capture scenario opens the sample Inbox, searches for `Archive`, selects the matching request, and captures the Inbox and selected detail. It uses the portrait orientation and does not change or infer the simulator's fold state. The page includes one switch for both appearances and records the source revision, capture timestamps, screenshot hashes and change-to-page time.

Set `HARKLIGHT_SIMULATOR_ID` to a booted iPhone Duo simulator. The generated page folder must be outside the source checkout.

```sh
HARKLIGHT_SIMULATOR_ID=<booted-iPhone-Duo-UUID> \
  Scripts/capture-preview-page.py \
  --page-dir "$HOME/Library/HarklightPreviews/palette-iteration" \
  --page-title "Palette iteration" \
  --pushed-at "2026-10-26T15:12:00Z"
```

This capture path currently produces portrait screenshots only. It does not capture landscape or fold states.

## License

This project is licensed under the MIT license (see `LICENSE`). The bundled Fraunces font is not covered by it; it keeps its own SIL Open Font License (see `Resources/Fraunces-OFL.txt`).
