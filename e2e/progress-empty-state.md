# Progress empty state

When the Inbox has no active Progress bars, the Progress page shows a centered
composition (comfortable maximum reading width, vertically centered when it
fits, scrollable when it does not): a Fraunces heading, a short explanation, a
static sample Progress card with the gold bar fill on the elevated panel
surface, and a tap-to-copy pill holding
“give me a Harklight progress bar for [subject]”. Tapping the pill copies that
exact text and shows “Copied” for two seconds. The page uses only the existing
design tokens, so it follows light and dark.

Focused acceptance test:
- `HarklightConversationUITests/ProgressRenderedUITests/testEmptyInboxProgressExplainsBarsAndUpdatesWhenTheFirstBarArrives`

Run through `Scripts/verify.sh test` with `HARKLIGHT_ONLY_TESTING` set to the
test on isolated iPhone and iPad simulators, in light and dark. It uses the
isolated UI test host (`--progress-empty-inbox`); no account or external send
occurs. The journey opens the empty entry, checks the heading, copy, sample card
and prompt, taps the pill and checks the “Copied” feedback (the UI test runner cannot read the app’s pasteboard),
then publishes the first bar and checks the page and Inbox entry switch to the
active state. Screenshots: `progress-empty-help`, `progress-empty-copied`, `progress-empty-help-landscape`,
`progress-first-bar`.
