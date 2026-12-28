# Agent messages arriving in an open chat

When an agent's message arrives in a chat that is open, it travels from the
prompt field up into its place and fades in on the way, like a sent chat. It
starts fully transparent with its top at the top of the composer, so the start
offset is the distance from the message's top, in its place, to the composer.
It runs on `.spring(duration: 0.7, bounce: 0)` (`ChatArrivalMotion`,
`ChatSendMorph.spring`, length `ChatSendMorph.duration`). A sent chat travels a
little quicker, on `ChatSendMorph.sendSpring` (0.55 s).

- When the history has to scroll to make room, it glides up first (0.25 s,
  `ChatSendMorph.scrollGlideDuration`), then the message rises into the space as
  the glide ends. When there is already room, there is no glide and no wait.
- If the person scrolls during the glide, their scroll wins.
- It never covers the prompt field: the history clips it where the composer
  begins.
- A long message also starts with its top at the composer, however tall it is.
- The message itself moves. There is no copy, and it is transparent from its
  first frame, so the finished message never shows before the motion.
- Only arrivals move. What a chat shows when it opens, older pages, and
  anything scrolled into view stay still.
- Several messages arriving together rise together, by the first one's distance,
  and keep their spacing.
- The history scrolls no further than the top of the arriving message (the first,
  for several). One that fits ends whole, just above the composer. One taller
  than the chat is read from its start, and the chat then stays there: later
  arrivals don't move it until its end has been shown, or the person scrolls or
  sends.
- A message that arrives while the person's own message is still flying joins
  the history once that has landed. Making room sooner would move the bubble
  away from the flight and leave the chat empty. The send morph is unchanged.
- Someone reading further up is not moved. The message fades in where it is
  (0.2 s), or is simply there when they scroll down.
- The motion ends when the spring has come to rest, not when it only looks
  done, so the message never steps the last point or two into place.
- With Reduce Motion on, the message fades in over 0.2 s and nothing travels or
  glides.

Acceptance tests (offline fixture, `HarklightConversationUITests`), in
`ConversationSampleUITests`:
- `testAgentMessageRisesIntoAnOpenChatOnce`: a chat full of agent messages
  opens with no motion; one arrival then rises once, shows once and stays put.
- `testAgentMessageRisesThroughAShortChat`: most of the chat is empty, so the
  message travels far.
- `testLongAgentMessageRisesIntoAnOpenChat`
- `testAgentMessagesArrivingTogetherRiseTogether`
- `testAgentMessageArrivingDuringASendLeavesTheSendMorphAlone`
- `testAgentMessageLeavesAReaderFurtherUpInPlace`
- `testAgentMessageFadesInWithReducedMotion`

Every rise is checked to have started with the (first) message's top at the
composer.

With a real Server (`e2e/run`, area `chat`), in `IOS03ChatTests`:
- `testReplyTallerThanTheChatStopsAtItsTop`
- `testReplyRightAfterASendLetsTheSentMessageLand`

Run them through `Scripts/verify.sh test`, with `HARKLIGHT_ONLY_TESTING` set to
the tests, on isolated iPhone and iPad simulators. Screen recordings are the
evidence for how the motion looks.
