# Chat send morph

When the person sends a chat message, the whole input field, its outline and
its words, moves and reshapes into the sent message's bubble. Nothing pops or
jumps: the bubble stays hidden until the field has landed on it, then the two
crossfade (0.16 s).

- The bubble's extra info (who and when, attachments, the delivery status)
  fades in over 0.3 s, starting when the field lands. Later status changes,
  such as "Sending" giving way to a receipt, use the same fade.
- The composer itself never leaves. A copy of the field flies, and the real
  field fades back in empty (0.3 s) so the person can write again at once.
- A long, multi-line draft starts from the lines the composer showed and opens
  out to the full bubble.
- When the history has to scroll to make room for the bubble, it glides up
  (0.25 s) while the field is already travelling, so sending never waits.
- A message sent while reading further up doesn't glide there: the rows between
  have only estimated heights, and a scroll could stop past the end with
  nothing on screen. The history jumps to the sent message's own row. If no row
  is showing then, it steps back up until one is and goes to the end again. The
  field still travels into its bubble.
- If the bubble moves while the copy is in flight (the history gliding up, the
  keyboard), the copy moves with it: the spring carries only how far along the
  flight is, and the copy is drawn that share of the way from the field to
  where the bubble is now. It lands on the bubble's actual place, never short
  of it, and a brief misplaced report of the new row (its estimated place
  before it is measured) cannot send the copy off course at the start.
- Nothing jumps once the field has landed. When a status takes more or less
  space than the one before it, the card and the history around it follow over
  the same 0.3 s as the fade, also while the field is still landing.
- If the send is refused before it is queued, nothing morphs: the words stay
  in the composer and no bubble appears. A message refused later keeps the
  existing failed card with Retry and Edit.
- A flight always ends. If the bubble hasn't reported where it is within
  0.5 s (not built yet, replaced, the app sent to the background), or the
  flight is still going after 2 s, it is dropped: the composer and the bubble
  simply show, without animation.

The motion is `ChatSendMorph.sendSpring`, `.spring(duration: 0.55, bounce: 0)`:
the same family as the answer morph (`AnswerMorph`, `.spring(duration: 0.44,
bounce: 0)`) and a little lazier. The history's glide is
`ChatSendMorph.scrollGlide`, `.easeInOut(duration: 0.25)`. Each length is one
value: `ChatSendMorph.sendDuration` and `ChatSendMorph.scrollGlideDuration`. With
Reduce Motion on, nothing travels or glides: the new bubble fades in over 0.2 s.

Acceptance tests (offline fixture, `HarklightConversationUITests`):
- `ConversationSampleUITests/testChatSendMorphsTheFieldIntoTheBubbleWithoutAGhost`.
  After a multi-line send, the morph diagnostics show one morph that began and
  finished and handed over on the bubble's exact frame, and that the extra
  info stayed hidden until then and faded in; the sent words show
  once (no ghost copy is left), the composer field is back and empty, and the
  sent card does not move after the handover.
- `.../testChatSendFadesInWithReducedMotion`: the same with Reduce Motion on,
  ending in a fade.
- `.../testChatSendMorphEndsWhenItsBubbleNeverReports`: a debug launch
  argument points the morph at a bubble that never exists; the morph is
  abandoned and the composer field and the sent bubble are both visible.

With a real Server (`e2e/run`, suites `ios-iphone` and `ios-ipad`, area `chat`),
`IOS03ChatTests/testChatWithAPictureAndDeliveryStatus` sends one line from
the Chat sheet: one morph begins and ends on its bubble, Cancel upload never
shows for the text send, the words show once in one card in view above the
composer that stays put after the handover, the composer is empty again, and
the Server holds the message once.
`IOS03ChatTests/testSendingWhileReadingFurtherUpEndsAtTheSentMessage` sends
twelve times from further up in a long chat; each sent message must come to
rest just above the composer.

Run them through `Scripts/verify.sh test`, with `HARKLIGHT_ONLY_TESTING` set to
the tests, on isolated iPhone and iPad simulators. A test can't judge the
feel, so screen recordings on iPhone and iPad, in light and dark, are the
evidence for how it looks.
