# Shared request answer eligibility

`HarklightE2EUITests/IOS02AnswerTests/testSharedRequestEligibilityCheckpoint`
uses a coordinated isolated Hosted fixture and the existing real email-code
sign-in helper. It does not create accounts, enable shared messaging, change
authorization, or infer Server acceptance from a local Chat row.

The fixture has two distinct people in the same team, an approved sender, and
two open named-policy requests with choices Proceed/Defer (and ordinary Other).
Request A names person A as answerer; request B names person B. Both people
receive both requests. Use unique synthetic titles and Chat text for each run.
Person A uses iPhone and person B uses iPad: each device exercises both roles.
Give them distinct reviewer-visible synthetic display names through the fixture's
supported account/profile interface (for example, Example Answerer A and Example
Answerer B). Do not reuse the same fallback display name for both people.
Authoritative person IDs still establish identity in the service readback.

Set `HARKLIGHT_SHARED_ANSWER_ROLE` to a stable fixture role for that disposable
simulator. The value scopes its saved native sign-in across checkpoints.
`HARKLIGHT_SHARED_ANSWER_PHASE` selects a checkpoint. Only the absent phase
skips an ordinary suite run; a selected checkpoint requires all its inputs and
fails if they are missing. Sign-in uses the existing
`HARKLIGHT_HOSTED_FIXTURE_ORIGIN`, `HARKLIGHT_HOSTED_FIXTURE_EMAIL`,
`HARKLIGHT_HOSTED_FIXTURE_MAIL`, and account-selection input where applicable.
No fixture credentials belong in committed files or published results.

Run these checkpoints serially under normal simulator admission:

1. `sign-in` on each device. Verify the actual native enrolled person and
   shared-messages negotiation through the fixture's supported readback.
2. Read each request through each actual enrolled person's interface. Require
   the current request revision, no terminal, and `shared.can_answer` false
   for the peer and true for the named answerer. Keep that evidence associated
   with the native session and exact item, not merely an email or title.
3. `peer-open` on iPhone for B and iPad for A. Supply the exact synthetic title
   in `HARKLIGHT_SHARED_ANSWER_TITLE` and unique peer text in
   `HARKLIGHT_SHARED_ANSWER_CHAT`. The checkpoint requires loaded plain choice
   content, no choice/Other/No comment/Send/form recovery actions, available
   Chat, and one visible copy of the submitted text.
4. Before any settlement, read back each Chat from the real Server and sender.
   Require exactly one entry with the expected peer attribution, text and
   request revision; the request must remain open. A pending local row is not
   sufficient evidence. Retain sanitized readback and checkpoint captures.
5. `eligible-answer` on iPhone for A and iPad for B. The selected Proceed and
   Send controls must be enabled, and the request must appear answered in
   Replied with `request-answered` and a present but disabled `request-finish`
   check. Independently verify the real terminal's answerer, request
   revision, and Proceed outcome through the supported Server/sender read.
6. `peer-settled` on iPhone for B and iPad for A. Supply the answerer's visible
   label in `HARKLIGHT_SHARED_ANSWER_NAME`, the peer's different visible label in
   `HARKLIGHT_SHARED_PEER_NAME`, plus the original title/Chat text. Attribution
   must appear inside `message-card-scroll`, not an adjacent Inbox row.
   Require the attributed settled view, no answer choices, the established
   disabled Send check, and exactly one retained peer Chat entry. Verify final authoritative state separately.

For the Server denial check, the fixture operator creates a **separate** open
named request. Using the peer's normally authenticated supported person API,
submit the current request revision and a valid answer. Record the actual HTTP
status and safe error code; expected behavior on Server 0.2.73 is 403 forbidden.
Read back the request before/after: no terminal, answer, answerer or settlement
change may be credited to the peer attempt. Then let the eligible person answer
through its supported interface and verify that exact terminal. Any acceptance
is a separate Server finding, not something the App change fixes. Never change
or bypass authorization for this probe.

Keep each App/Hosted/Server/Agent/Web revision and device result labelled with
its actual source. A native checkpoint pass does not establish the independent
Server assertions above. Preserve failures and original captures, and clean up
only the owned disposable simulators, scoped trust and fixture after evidence
is retained. No production shared-message activation is part of this journey.

These checkpoints do not create a failed answer. Absence of Edit/Retry in the
open peer view does not establish failure recovery behavior; preservation of
that path is source-review evidence unless a separate runtime case exercises it.
