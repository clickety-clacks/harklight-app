# Agent messages arriving in an open chat

When an agent's message arrives in a chat that is open, it moves up into its
place and fades in as it rises. It starts 28 pt below and fully transparent;
both run on the sent chat's motion, `.spring(duration: 0.55, bounce: 0)`
(`ChatArrivalMotion`, `ChatSendMorph.spring`).

- The message itself moves. There is no copy, and it is transparent from its
  first frame, so the finished message never shows before the motion.
- Only arrivals move. What a chat shows when it opens, older pages, and
  anything scrolled into view stay still.
- Several messages arriving together rise together.
- A message that arrives while the person's own message is still flying waits,
  with its space kept, until that lands. The send morph is unchanged.
- Someone reading further up is not moved. The message fades in where it is
  (0.2 s), or is simply there when they scroll down.
- With Reduce Motion on, the message fades in over 0.2 s and nothing travels.

Acceptance tests (offline fixture, `HarklightConversationUITests`), in
`ConversationSampleUITests`:
- `testAgentMessageRisesIntoAnOpenChatOnce`: a chat full of agent messages
  opens with no motion; one arrival then rises once, shows once and stays put.
- `testLongAgentMessageRisesIntoAnOpenChat`
- `testAgentMessagesArrivingTogetherRiseTogether`
- `testAgentMessageArrivingDuringASendLeavesTheSendMorphAlone`
- `testAgentMessageLeavesAReaderFurtherUpInPlace`
- `testAgentMessageFadesInWithReducedMotion`

Run them through `Scripts/verify.sh test`, with `HARKLIGHT_ONLY_TESTING` set to
the tests, on isolated iPhone and iPad simulators. Screen recordings are the
evidence for how the motion looks.
