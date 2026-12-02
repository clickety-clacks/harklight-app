# SwiftUI standards for Harklight (iOS)

These are the rules for SwiftUI code in this app. Each rule has a short reason and a Harklight example. The key Apple sessions are listed at the end.

Review checklist: a change that adds or edits SwiftUI code should be able to answer "yes" to every **Do** below and "no" to every **Don't**.

## 1. Make views small structs with narrow inputs

SwiftUI re-runs a view's `body` when something that body reads changes. A helper function or computed property returning `some View` runs as part of its parent's body, so it re-runs whenever the parent does. A separate `View` struct re-runs only when its own inputs or reads change.

- **Do** extract any subtree longer than about 40 lines, or any part of the screen that changes independently, into its own `View` struct.
- **Do** pass that struct only what it shows (a row, a few flags, an ID). Don't pass the whole store or whole collections.
- **Do** make a struct `Equatable` and add `.equatable()` when its inputs are values and its parent re-runs often.
- **Don't** grow `private func ...() -> some View` or `@ViewBuilder var` helpers into whole screens.
  - Harklight: `InboxList.stagedList` (about 270 lines), `HarklightInbox.workspace` (about 180), `HarklightInbox.detailContent` (about 135) and `LiveRequestDetail.body` (about 330) all re-run as one unit on every store update.
- **Don't** store view-building closures as view properties. Closures can't be compared, so the view always looks changed. Action closures (`onTap`) are fine.
  - Harklight: `HarklightInbox` takes `requestDetail` and `settingsContent` builder closures, so it re-runs fully on every parent update.

## 2. Keep `body`, `init` and `onAppear` cheap

`body` runs often and must be fast and free of side effects.

- **Don't** filter, sort, group, build `Set`/`Dictionary` over all rows, parse JSON or create formatters in `body`, in `init`, or in a computed property that `body` reads.
  - Harklight: `HarklightInbox` runs the full list projection at least twice per body (`cardNavigationIDs` plus `detailCardNavigationIDs`).
  - Harklight: `InboxList` rebuilds every row array on each search keystroke.
  - Harklight: `InboxFriendlyDate.label` creates a `DateFormatter` per row per evaluation.
  - Harklight: Settings decodes `HarklightReleaseNotes.json` in its body.
- **Do** compute derived data in the model (`LivePresentationStore`) once per data change, cache it, and expose the result.
  - Harklight, done right: `inboxRows` is built once per change and shared by the list and the badge (#509).
- **Do** use shared, cached formatters (static, or `Date.FormatStyle`), and cache parsed Markdown and decoded images.
- **Don't** mutate model state from `init` or `body`.
  - Harklight: `LiveRequestDetail.init` calls `store.replyEditorSession(for:)`, which can insert into a store dictionary during a view update.

## 3. Read the smallest observed value you need

With `@Observable`, a view depends on exactly the properties its body reads. Reading a whole collection means re-running on any change to any element.

- **Do** read the one element you need (`store.thread(for: key)`) through an accessor that reads only that element, or give per-item state its own small `@Observable` object.
- **Don't** pass or `onChange(of:)` a whole observed collection.
  - Harklight: `LiveRequestDetail` passes `store.conversationThreads` (every Chat thread) and watches it, so activity in any chat re-runs the open message and deep-compares every thread.
- **Don't** read store data in the `App` body.
  - Harklight: the badge reads `inboxRows` in `HarklightApp.body`. Move it into a small model or a dedicated view.
- **Don't** read high-frequency values (typing text, geometry, scroll offset) in large views. Keep them in the leaf that needs them.
  - Harklight, done right: `ConversationComposerTextSession` keeps keystrokes in the editor leaf.
  - Harklight, still wrong: `LiveCompatibilityActions` reads the draft session in every choice row.

## 4. Keep identity stable

- **Do** use stable, unique, cheap IDs in `ForEach`/`List` (`RequestKey`, entry IDs). Never use indices or freshly generated UUIDs.
  - Harklight: warnings use `ForEach(warnings.indices, id: \.self)`.
- **Don't** wrap a large container in `if`/`else` branches that differ only by a modifier. Each branch is a different view, so switching resets scroll position and `@State`. Apply the modifier conditionally inside one view.
  - Harklight: `InboxList` switches between a `.refreshable` and a plain List when the width class changes (Duo fold or unfold, iPad resize).
- **Don't** use `.id(x)` on large containers unless a full reset is the intended behaviour, and comment why when you do.
- **Avoid** `AnyView`.

## 5. Lists

- **Do** give each `List` row a constant shape: no zero-or-one-view rows from inline `if`, and no filtering inside `ForEach`. Filter in the model.
- **Do** build only what is on screen for very long sections. Page long sections such as Replied when measurement shows a cost.
- **Do** prefer `List` for long scrolling data. Use `LazyVStack` only for custom layouts.
- Keep the #483 row animations (`AnimatedInboxRows`) when restructuring the list. They are product behaviour.

## 6. Async work and the main actor

- **Do** start view-scoped async work with `.task` or `.task(id:)`. It is cancelled when the view goes away.
- **Don't** start `Task {}` in `onAppear`, `onChange` or button handlers when the result writes view state after the view may be gone.
  - Harklight: `requestOlderPage` and the file-open task in the conversation sheet.
- **Do** move disk, encoding and decoding work off the main actor explicitly, for example with `Task.detached`, and apply only the result on the main actor. Marking a function `nonisolated` does not move it: a synchronous `nonisolated` function runs on its caller's thread, and with Swift 6.2's approachable concurrency (SE-0461) a `nonisolated` async function runs on the caller's actor unless it is marked `@concurrent`.
  - Harklight, done right: draft saves (#500) and live-update preparation.
- **Do** order background writes against immediate ones explicitly (see `DraftWriteGate`). Never assume tasks finish in start order.

## 7. Layout across size classes (folded and unfolded Duo, iPad split, iPhone)

- **Do** decide layout from `horizontalSizeClass` and available width, never from `userInterfaceIdiom`. The unfolded Duo is a "phone" with regular width.
  - Harklight: inline chat requires `.pad`, so the unfolded Duo in landscape never gets it.
- **Do** read size class in the view that is being laid out. Remember that columns inside `NavigationSplitView` can report a different size class from the window.
- **Do** test every layout change on: iPhone portrait, Duo folded, Duo unfolded portrait and landscape, iPad full screen, and iPad split.
- **Do** keep full-screen Chat on short screens (`ChatPresentationLayout`).
- **Do** use `presentationCompactAdaptation` for sheets and popovers instead of branching on device type.

## 8. Toolbars

- **Do** count the items a bar can hold at the narrowest width it appears at. When items don't fit, iOS moves them into an overflow "More" menu, and can fold unrelated items into it (#496 hid Settings this way).
- **Do** keep at most two trailing items plus the principal item on compact widths. Prefer moving secondary actions into a menu yourself.
- **Do** use `ToolbarSpacer`, and on iOS 27 `.visibilityPriority`, to control what moves first.
- **Don't** make toolbar structure depend on orientation.
  - Harklight: `isPortraitOverlay` reorders the bottom bar on rotation.

## 9. Accessibility and Dynamic Type

- **Don't** fix heights on containers of text.
  - Harklight: the saved conversation panel uses `.frame(height: 320)`.
- **Do** use `@ScaledMetric` for sizes that sit next to text, and text styles instead of `.font(.system(size:))` (14 uses today).
- **Do** let text wrap at large sizes instead of shrinking it with `minimumScaleFactor`, and use `ViewThatFits` where a layout must switch.
- **Do** give every icon-only button an accessibility label. (Today all of them have one; keep it that way.)

## 10. Measure

- **Do** state before and after numbers for performance changes. Use the SwiftUI template in Instruments (long body updates, cause and effect) on a device or simulator, or a focused timing test for model code.
- **Do** use `Self._printChanges()` locally to see why a body re-ran. Never commit it.

## Lessons from recent regressions

- **Toolbar overflow (#496).** In the side panel, Sort and Settings were folded into one overflow menu that hid Settings. Count the items at the narrowest width where each bar appears (rule 8), and check the folded and unfolded phone.
- **Floating controls (#502).** The Chat jump button used to take a row of its own below the history, which shrank the visible conversation. It now floats in an `overlay` on the history, and the history reserves room for it inside its scroll content (`.contentMargins(.bottom, …, for: .scrollContent)`), so the last message can scroll clear of it without the viewport shrinking. Check that the last row clears any floating control.
- **One presentation decision for every entry point (#497, #510).**
  - Size classes can't tell a folded phone from an iPhone, so full-screen Chat on short screens is decided from the measured scene height.
  - #510 was needed because a second entry point (Progress) did not use that shared decision (`ChatPresentationLayout`).
  - Keep each such rule in one place, and call it from every screen that presents the same thing.
- **Lists built from changing data.** The Progress legend lists stages by position (`ForEach(... enumerated(), id: \.offset)`), so its rows have no stable identity when the stage list changes. Give each item an identity from its data and remove duplicates in the model (rule 4).

## Behaviour to preserve in any refactor

- Explicit Seen.
- Progress only in the Progress section.
- Seen Chat replies hidden.
- The #483 list animations.
- Full-screen Chat on short screens.
- Search across all messages.
- Opening an old message from a notification.

## Key sources

- Demystify SwiftUI (WWDC21): https://developer.apple.com/videos/play/wwdc2021/10022/
- Demystify SwiftUI performance (WWDC23): https://developer.apple.com/videos/play/wwdc2023/10160/
- Discover Observation in SwiftUI (WWDC23): https://developer.apple.com/videos/play/wwdc2023/10149/
- Optimize SwiftUI performance with Instruments (WWDC25): https://developer.apple.com/videos/play/wwdc2025/306/
- Understanding and improving SwiftUI performance (Xcode documentation): https://developer.apple.com/documentation/xcode/understanding-and-improving-swiftui-performance
