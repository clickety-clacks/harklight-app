# Saved messages and company access

Saved-message visibility is separate from the retained account repository. A
known company restriction can mask the entire message workspace without deleting
items, Chat entries, local files, drafts or queued work. Its per-profile state is
persisted with the existing native model and applied before the first live or
archived presentation, including after cold launch. Existing Settings and account
switching remain available. Other profiles retain their own state.

Generic account pause keeps its existing behavior. A network failure, advertised
sign-in method or previous company login does not establish a company lock.
The enrolled native `GET /v2/me` contract adds optional Boolean
`account.company_locked`. A true value identifies a current durable company-source
hold. False is authoritative absence on a supported store; omission is unknown.
The App accepts the signal only for the matching enrolled person/device and
established Server context. Once established, that identity is retained across
missing or mismatched refresh replies; those replies cannot replace the accepted
Server binding or saved `/v2/me` used on cold/archive reopening. Company-access
identity is persisted independently of ordinary push registration metadata, so
inactive push reconciliation or removal cannot replace it. Existing inactive
authenticated reads can also update that profile's known visibility without an
additional request. A persisted confirmed recovery takes precedence over an older
cached hold on offline cold or archive opening; only a cache without a persisted
visibility decision may seed its first known hold from bound discovery. Ordinary
pause and principal updates carry that optional decision unchanged; they do not
turn unknown into confirmed recovery. A failed durable access write does not
advance discovery, company visibility or verified binding. Ordinary runtime
access gating and its existing change notification still take effect even when
its save fails. The ordinary best-effort handoff metadata save/error path also
continues for a validated response when access-state storage fails, without
accepting its company proof or publishing discovery.
Incomplete older discovery responses remain usable for
legacy view hydration, but never establish or clear company visibility. Existing authenticated-read ordering excludes stale
responses. Omission alone never clears a known hide. Failed refresh and an independent
remaining pause keep it hidden. Visibility returns after fresh matching authenticated `account.state: "active"`
when that same response does not report `company_locked: true`. An explicit false
is not additionally required; active access establishes recovery even if the
optional field is absent. Generic administrator-only and billing-only pauses keep their existing
behavior. The additive Server producer is separately delivered; older responses
without the field do not create a company restriction. An old cache without the new optional visibility state keeps its
previous behavior.

Store persistence coverage checks that the visibility restriction and subsequent
restoration leave held content and its cursor intact across reopening. This is
local retention coverage, not real Server company lock or iPhone/iPad proof.
Controlled end-to-end verification must save messages in a target and unrelated
account, learn an authoritative lock, check unavailable content and retained local
data across cold launch, then confirm recovery and restored content. The
unrelated account must remain usable. Preserve failed UI steps separately rather
than expanding the change into navigation fixes.

The local transport UI case
`testKnownCompanyLockHidesRetainedMessagesAcrossColdLaunchAndKeepsOtherAccountUsable`
checks generic pauses remain readable, a learned scoped hold masks an already
open message, the known hide survives a failed cold refresh, another account
remains usable, a remaining independent pause keeps messages hidden, and fresh
matching active access restores them. This synthetic HTTPS peer exercises the
App contract; it does not replace controlled real-Server lock/recovery evidence.

The opt-in joined case
`testGenuineCompanyLockRetainsSavedMessagesAndRecoversAlongsideAnotherAccount`
uses `HARKLIGHT_COMPANY_CACHE_ORIGIN` and `HARKLIGHT_COMPANY_CACHE_CONTROL`.
The external fixture coordinator supplies ordinary fresh email codes and applies
real Server company/administrator holds and recovery. It records each phase and
compares the known saved item's content hash in the normal per-profile model
through hidden, cold-hidden and recovered stages, without reading enrollment
credentials. Run families sequentially because the isolated hold controls are
shared. The intended item must be visible before a hold and after recovery; an
initial Inbox setup failure establishes no company visibility result.

Company sign-in help is display-only metadata from optional authenticated
`account.company_sign_in_contact` (`name` and `email`). The locked screen keeps
its retained-copy explanation and Settings/account switching, and shows either
configured value when available. With neither value it directs the person to
their company's sign-in administrator. It changes no lock/recovery or generic
pause behavior. Accepted per-profile edits and removal are retained for cold and
archive display; a recorded empty contact takes precedence over older cached
contact values. Existing reads update it without a new timer or recovery step.
The Hosted and self-hosted contact producers are delivered separately; absent
support uses the administrator fallback.

The contact increment is a separate branch based on reviewed #785
`12d5ab70cdef7a10f14853b8fc509f910d3c35f9` until that mask dependency is integrated.
It does not amend the mask or self-hosted sign-in PR. Empty accepted contact
metadata is retained explicitly to prevent an older cached name/email returning
after removal; incomplete or foreign enrollment replies cannot update it.
Contact-only edits use ordinary Me request-number ordering and accepted metadata
publication without advancing the access generation or emitting an access change. Functional normal-connection and inactive lifecycle tests
cover these cases alongside the locked-screen UI journey.
