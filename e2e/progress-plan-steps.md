# Progress detail widget

The Progress detail reads in four parts, top to bottom. The design source is
the approved Progress hierarchy prototype (Dec 25), which keeps the v3
interactions and data model.

1. A small sender line above the title and the large percentage, then one
   sentence: `Blocked` and the reason, `In progress`, or `Complete`.
2. The bar: a 20-point track with the progress fill and one solid handle at
   the selected update, in a 62-point touch area. Nothing else sits inside the
   bar. A faint row of ticks above it appears while the reader touches or
   browses; a taller tick means several updates at that percentage. When
   reports carry a step, the current step's stretch takes the state color and
   hairline gaps mark where each step's reports end.
3. One unboxed note, tied to the bar by a hairline with a notch under the
   handle: the stage, the note (a long note shows its first sentence until
   More), and a line with `Latest` and its time plus `N updates`. When the
   last movement was a drop, `down N%` on that line opens it. The stepper
   (`<`, `n of N`, `>`) and `Latest` appear only once the reader leaves the
   latest update. `N updates` opens every update, newest first, grouped by
   day, each drop marked in coral.
4. A quiet plan list, then the next update time and the message ID at the
   bottom left, short of the Chat button's column.

## Bar and note

The note shows the latest report until the reader drags or taps the bar, taps
a step, walks with the arrows or picks from the update list. While browsing it
also names the report's step (when it differs from the stage), and the time
line shows the report's percent with `↓` or `↑` and its change. Tapping the
handle at the latest update shows or hides the stepper. Lifting a drag or tap
on the latest update returns to rest.

A horizontal drag scrubs; a vertical swipe still scrolls the page. VoiceOver
adjusts the bar one report at a time.

## Steps

All steps are visible. A check means done, the step being worked on spins, a
blocked step shows a coral pause and an upcoming step a faint ring. The current
step is the only full-weight row. Finished steps keep to one line; tapping one
shows it in full. A step picked away from the latest update reads in full
weight with its percentage range.
State comes from `progressPlanRows`: a step is done when its label is in
`done_steps`; without that list, steps before the current one are done, and a
finished bar with no current step shows every step done.

When the Server records the plan's current step on each report (the optional
`step` label, with `plan_revision`, on a segment; matched to the plan's steps
exactly, and left unassigned when the label isn't in the list), tapping a step opens its latest report and
lights its stretch of the bar, and scrubbing highlights the matching step.
A stamped label that isn't in the plan (a rename) leaves that report
unassigned; the current step doesn't take its place. Only a latest report with
no stamp at all gives the plan's current step a position, the current percent.
Older items and older Servers send no stamps: then only the current step has a
position, earlier reports stay unlinked, and tapping another step says it has
no linked report.

Each row keeps `progress-plan-step-N` inside `progress-plan`. VoiceOver reads
the step text with the value "Done", "Current step" or "Current step,
blocked"; the picked step carries the selected trait.

## Sparse data

- One report: the bar, its stage and an "Updated" time, no history controls.
- Every report at one percentage: the update list and stepper reach each
  report; a report without a note offers the last earlier note.
- A plan with no current step and nothing done: a plain numbered list.
- No plan: the bar and note only.
- Stamps that no longer match the plan: no step positions from them.
- Reports that kept only their width use the end of their drawn segment and
  show no invented percent, change or time.

## Tests

- `HarklightConversationUITests/ProgressRenderedUITests/testProgressWidgetCasesInBothAppearances`
  (`--progress-widget-cases`): every case above in light and dark, with a
  scrub, a step tap, the drop shortcut and the update list. Screenshots
  `progress-widget-<case>-<mode>`.
- `.../testProgressWidgetHierarchyScreens`: the blocked, active and complete
  cases at rest, browsing, with the update list open and scrolled to the end,
  in light and dark, on iPhone, iPad and the unfolded Duo viewport; the last
  line stays clear of Chat. Screenshots
  `progress-hierarchy-<layout>-<mode>-<case>-<state>`.
- `.../testProgressPlanStepsShowDoneAndCurrentMarks` and
  `.../testProgressPlanEditsRefreshTheOpenDetailAndPreserveBlockedProgress`:
  step states, the spinner, and a plan edit on an open detail.
- E2E `IOS04FYIProgressTests/testProgressWidgetScrubsReportsAndPicksSteps`
  against a real Server and Agent: latest-only navigation visibility, scrubbing,
  finished-step expansion, step snapshots and reorder, spinner motion, a live
  blocked sentence, footer clearance when Chat is available, sparse reports, and
  a single current step mid-plan (earlier steps done, it spins, later steps wait).
  On a Server that advertises `features.progress_plan_current_steps`, the same
  plan then gets two active steps out of plan order (`current_steps`): both
  spin, the done step keeps its check, the step after them waits, and the
  latest report sits on the Server's `current_step`, also when the reports
  were sent before the plan.

Run through `Scripts/verify.sh test` with `HARKLIGHT_ONLY_TESTING` set to the
test, on isolated iPhone and iPad simulators.
