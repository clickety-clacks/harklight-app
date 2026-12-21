# Answer morph

When the person sends an answer, the control they used turns into the
answered card. This happens as soon as they tap, not when the Server replies.

- **A choice.** The picked choice (with its note, if it has one) moves and
  reshapes into the answered card. The choices that were not picked fade out.
- **A written reply.** The reply card, Other included, turns into the answered
  card that shows the words that were sent.
- **Acknowledge.** The Acknowledge button turns into the "Acknowledged" card.
  A plain Seen has no card, so once it is confirmed the button shrinks away.

While the answer sends, the card shows the existing sending spinner where the
check goes. When the Server confirms the answer, the spinner turns into the
check, in the same space, so the answer beside it doesn't move. If the send fails, the card turns back into the controls, and the
picked choice offers the existing Retry. On iPhone, sending still returns to
the list, but only after the morph has finished (about 0.5 s; 0.2 s with
Reduce Motion).

The motion is one SwiftUI `matchedGeometryEffect` shared by the picked control
and the card (`AnswerMorph`). It runs on `.spring(duration: 0.44, bounce: 0)`: unhurried, with no overshoot.
With Reduce Motion on, nothing moves or changes shape: the controls and the
card crossfade over 0.2 s. Grouped (multi-question) requests and No comment
only get the spring crossfade. Earlier versions of a message never morph.

Acceptance tests:
- `HarklightE2EUITests/IOS02AnswerTests/testEachAnswerShowsInRepliedAndReachesTheAgent`
  (e2e, `answer` area, iPhone and iPad legs, real Server and Agent). A choice
  with a note, an Other reply and Acknowledge each settle into a single card:
  the answer shows once, and no choice button, reply field, Seen control or
  sending card is left behind.
- `HarklightUITests/SubmissionStateUITests/testPickedChoiceSpinsWhileSendingThenShowsTheAnswer`
  and `testFailedReplyIsLockedWithEditAndRetry` (offline fixture). While the
  answer sends, the picked choice or written reply is a single
  `request-answer-sending` card and the other choices and the editor are gone.
  After the simulated acceptance there is a single `request-answered` card
  and no sending card. The failed-answer seeds show the controls return with
  Retry.
- `.../testPickedChoiceReachesTheAnswerWithReducedMotion`: the same states
  with Reduce Motion on.

Run the fixture tests through `Scripts/verify.sh test`, with
`HARKLIGHT_ONLY_TESTING` set to the tests, on isolated iPhone and iPad
simulators. Run the e2e journey with `e2e/run --select answer` on the
`ios-iphone` and `ios-ipad` suites. A test can't check the motion frame by
frame, so screen recordings of each case on iPhone and iPad, in light and
dark, are the evidence for how it feels.
