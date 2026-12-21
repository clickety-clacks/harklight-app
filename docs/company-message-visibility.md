# Saved messages and company access

Saved-message visibility is separate from the retained account repository. A
known company restriction can mask the entire message workspace without deleting
items, Chat entries, local files, drafts or queued work. Its per-profile state is
persisted with the existing native model and applied before the first live or
archived presentation, including after cold launch. Existing Settings and account
switching remain available. Other profiles retain their own state.

Generic account pause keeps its existing behavior. A network failure, advertised
sign-in method or previous company login does not establish a company lock.
Authoritative current-account lock and authenticated recovery semantics must be
agreed before connecting the visibility state to native replies. The present
preparatory implementation has no wire producer and changes no generic pause
behavior. An old cache without the new optional visibility state keeps its
previous behavior.

Store persistence coverage checks that the visibility restriction and subsequent
restoration leave held content and its cursor intact across reopening. This is
local retention coverage, not real Server company lock or iPhone/iPad proof.
Controlled end-to-end verification must save messages in a target and unrelated
account, learn an authoritative lock, check unavailable content and retained local
data across cold launch, then confirm recovery and restored content. The
unrelated account must remain usable. Preserve failed UI steps separately rather
than expanding the change into navigation fixes.
