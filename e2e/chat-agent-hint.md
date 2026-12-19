# Chat agent hint

The native request/FYI and Progress detail Chat buttons share one installation
preference. The first three separate visible encounters show exactly
“Chat with your agent!”. The hint is a theme-amber bubble with white text and a beak pointing at
the Chat button: down when Chat is in the bar below, sideways from the bubble's
edge when the system puts Chat in a rail beside it (a folded iPhone Duo). Tapping it dismisses it for the rest of that encounter without
spending another impression. Returning from Chat, unread changes and redraws
keep the current encounter. Leaving the message and re-entering counts again.
After three encounters the hint remains absent across app launches. A cancelled
back swipe stays in the same encounter. A visit that starts with Chat already
open consumes nothing until closing Chat exposes the hint.

Focused acceptance tests:
- `HarklightConversationUITests/ConversationSampleUITests/testChatHintAppearsForThreeVisibleEncountersAcrossMessageKinds`
- `HarklightConversationUITests/ConversationSampleUITests/testChatHintWaitsUntilInlineChatCloses` (iPad)
- `HarklightConversationUITests/ConversationSampleUITests/testChatHintAppearsOnPushedReplacementWithoutInlineColumn` (iPad)

Run through `Scripts/verify.sh test` with `HARKLIGHT_ONLY_TESTING` set to the
selected tests on isolated iPhone and iPad simulators. It uses the existing isolated UI
test host with real request/FYI and Progress detail views and real Chat
presentations. No account enrollment or external send occurs. Only the test
host's `--reset-chat-hint` argument clears the normal preference before the
first launch; the cold relaunch removes that argument.

The journey checks exact text on request, FYI and Progress, opens/dismisses
Chat twice per encounter, checks the shared count, revisits the first request
without a fourth hint, then terminates/relaunches and opens Progress without
a hint. The third encounter taps the hint away, checks Chat is still hittable, and
that opening and closing Chat does not bring it back. The placement check also
checks the beak is level with the Chat button's center, below or beside the hint.
Run the first journey on a folded iPhone Duo (iOS 27.1 or newer) for the rail. Keep screenshots for each encounter and the exhausted/relaunch cases.
This is focused local UI proof, not a Server or full-suite qualification.

The first journey checks the hint bounds and clear Chat hit target, rotates the
same detail, attempts a cancelled back swipe on iPhone, and scrolls the last
message content above the reserved hint area. Fourth/relaunch absence waits
beyond the settled-appearance callback. The second journey uses the real Inbox
split workspace on iPad: an already-open inline Chat consumes no impression,
its keyboard/composer remain clear, closing Chat exposes the first hint, and
reopening retains the draft without spending a second impression. The optional
count label exists only in the isolated UI test host.

The replacement journey follows the existing Superseded link in the real Inbox
workspace. Its pushed destination inherits the wide layout but has no inline
Chat column, so the hint must appear, leave Chat hittable and count once.
The Progress example seeds a request conversation through the same repository
event path as the other local examples, so opening Chat exercises its history
and composer rather than the no-conversation empty state.
