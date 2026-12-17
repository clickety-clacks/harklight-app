# Chat agent hint

The native request/FYI and Progress detail Chat buttons share one installation
preference. The first three separate visible encounters show exactly
“Chat with your agent!”. Returning from Chat, unread changes and redraws keep
the current encounter. Leaving the message and re-entering counts again.
After three encounters the hint remains absent across app launches.

Focused acceptance test:
`HarklightConversationUITests/ConversationSampleUITests/testChatHintAppearsForThreeVisibleEncountersAcrossMessageKinds`

Run through `Scripts/verify.sh test` with `HARKLIGHT_ONLY_TESTING` set to that
test on isolated iPhone and iPad simulators. It uses the existing isolated UI
test host with real request/FYI and Progress detail views and real Chat
presentations. No account enrollment or external send occurs. Only the test
host's `--reset-chat-hint` argument clears the normal preference before the
first launch; the cold relaunch removes that argument.

The journey checks exact text on request, FYI and Progress, opens/dismisses
Chat twice per encounter, checks the shared count, revisits the first request
without a fourth hint, then terminates/relaunches and opens Progress without
a hint. Keep screenshots for each encounter and the exhausted/relaunch cases.
This is focused local UI proof, not a Server or full-suite qualification.
