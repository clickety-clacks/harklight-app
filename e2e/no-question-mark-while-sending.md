# No unconfirmed-delivery question mark while a send is on its way

On iPhone and iPad, tapping Seen or Acknowledge, sending a choice, or sending
a written reply never shows the small question mark at the foot of the message
(the "View delivery details" button, `request-unconfirmed-answer`), not even
for a moment. While the send is on its way, the control that sent it shows
Sending, and once the server accepts it, the answer shows its check.

The question mark stays for a real delivery problem: the request closed and
the server never confirmed this device's answer.

Before this fix, any send still in flight was reported as "Submission
unconfirmed", so the question mark appeared from the tap until the server
accepted the send.

Focused acceptance tests (`UITests/SubmissionStateUITests.swift`):
- `testSeenInFlightNeverShowsTheUnconfirmedQuestionMark`: a real Seen
  operation in an in-memory store with no connection, so it stays in flight;
  checked continuously from the tap.
- `testChoiceInFlightAndAcceptedNeverShowsTheUnconfirmedQuestionMark`
- `testReplyInFlightAndAcceptedNeverShowsTheUnconfirmedQuestionMark`
- `testUnconfirmedDeliveryStillShowsTheQuestionMark`: the fixture's
  "answer outcome unconfirmed" result still shows the question mark and its
  delivery details.

Run through `Scripts/verify.sh test` with `HARKLIGHT_ONLY_TESTING` set to
those tests on isolated iPhone and iPad simulators. They use the offline
fixture and debug seeds only; no account enrollment or external send occurs.
