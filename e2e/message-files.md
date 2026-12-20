# Inline message files

Server capability: GET /v2/me features.message_files. Missing or false keeps the
previous message and Chat rendering and composer. This build adds no local
override and performs no inline image downloads while the capability is off.
The Server owns rollout; its default remains off.

A standalone Markdown image or link paragraph whose destination is attachment:N
selects the one-based position in that exact entry's ordered files. Top-level
messages use the exact revision.files from the revision API or its cached revision turn; Chat uses that turn's files.
Fenced code, indented code, inline markers, zero, invalid indices and missing
files remain readable text. Documents use open cards, images use the existing
authenticated file cache and image decoder. Cards open with the existing native
file preview mechanism; HTML has no inline renderer.

The Photos/Files composer retains files through its existing draft path. With
the capability on, each retained file offers Insert in message. It appends a
standalone reference at the end of the editable body; the person can move it by
editing the text. Removing a file removes its standalone destination and adjusts
later standalone destinations to keep referring to the same retained files.
No upload is duplicated by inserting another placement.

Focused UI coverage: MessageFilePlacementUITests in MessageLinksUITests.swift
uses the real request and Chat surfaces, with opposite manifest order in Chat.
Run on iPhone and iPad with Scripts/verify.sh test and
HARKLIGHT_ONLY_TESTING=HarklightConversationUITests/MessageFilePlacementUITests.
This fixture establishes native presentation, not Server upload or quota
admission. Integrated uploads, quota rejection and Hosted payer routing require
the Server/Hosted contract and isolated end-to-end stack.

Quota contract: storage_quota_exceeded is a deliberate retry condition on both
upload admission and Chat commit. Native retains the operation, text, file bytes
and already staged handles; it shows the storage-full message and Retry/Edit
instead of automatically retrying. A Manage storage action requires billing_url in the quota response.
Server supplies that URL only for a Hosted personal owner or team billing admin.
No URL means no billing action. The client does not infer payer status from an
account name. Hosted owns which changes are available on that billing page.

Native queue integration coverage in QueuedReplyUploadsTests:
- testQuotaAtUploadRetainsDraftAndRetriesWithSameUploadKey
- testQuotaAtCommitRetainsStagedHandleAndReplyKey

These drive the repository, upload journal, connection and outbox against a
synthetic quota transport. They establish native recovery and concurrent text
behavior, independently of Hosted quota arithmetic or Stripe. Native UI
coverage also exercises retained composer insertion/removal and cached PNG
decoding. Neither fixture is a claim of integrated Server/Hosted acceptance.

Review regression coverage includes refused Edit into a nonempty composer
(including shared retained files), loading/failure/retry of a revision manifest,
the exact revision read route, CRLF bodies, and both history and Progress in
capability-on/off states. The same domain placement parser is used by rendering,
removal and refused-message merge. Each source body's file identities are mapped
onto the merged manifest before text is combined; duplicate retained files do
not shift a placement to another file. Failed revision reads keep ordinary file
access and offer Retry; only a successful manifest can establish a missing
placement. Chat text keeps chatTurn typography and legacy history remains Text
when the capability is off.

The composer and history actions share the same text session. Refused Edit
cancels a scheduled typing-pause save, persists the current buffer before the
merge, and adopts the merged text afterward. Cancel-to-composer uses the same
handoff and pauses editor changes while cancellation is in progress. The
regression testQuotaEditIncludesDirtyComposerAndFencesDebounceBeforeReservation
holds a typing save before it can reserve a write and releases it after Edit;
both bodies and their remapped file identities must remain intact.
