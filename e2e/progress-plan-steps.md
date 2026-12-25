# Progress detail widget

The Progress detail is one widget: a full-width 24-point bar with a 64-point
touch area, the selected report's note directly beneath it, and the plan's
steps underneath on the same 0–100% scale. The design source is the approved
v3 Progress prototype.

## Bar and note

The bar fills to the current percent. A dot marks each earlier report; a short
tick marks now. A fall after a regression is hatched in coral, and the `−N%`
button beside the update count opens that report. The pin marks the selected
report and its stem runs into the top edge of the note.

The note shows the latest report until the reader drags or taps the bar, taps
a step, or walks with the arrows. It shows the percent and change, the step
(when it differs from the stage), the stage, the note (a long note shows its
first sentence until More), and the time. Several reports at one percentage
open a strip of dates. The `N updates` button opens an index of every report;
the old list of every note is otherwise hidden.

A horizontal drag scrubs; a vertical swipe still scrolls the page. VoiceOver
adjusts the bar one report at a time.

## Steps

All steps are visible. A done step has a teal check, the step being worked on
spins, a blocked step shows a coral pause and an upcoming step an empty ring.
State comes from `progressPlanRows`: a step is done when its label is in
`done_steps`; without that list, steps before the current one are done, and a
finished bar with no current step shows every step done.

When the Server records the plan's current step on each report (the optional
`step` label, with `plan_revision`, on a segment; matched to the plan's steps
exactly, and left unassigned when the label isn't in the list), each step marks its reports' positions, tapping
a step opens its latest report, and scrubbing highlights the matching step.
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

- One report: the bar and an "Updated" time, no note panel or history.
- Every report at one percentage: the strip of times stays open; a report
  without a note offers the last earlier note.
- A plan with no current step and nothing done: a plain numbered list.
- No plan: the bar and note only.
- Stamps that no longer match the plan: no step positions from them.
- Reports that kept only their width use the end of their drawn segment and
  show no invented percent, change or time.

## Tests

- `HarklightConversationUITests/ProgressRenderedUITests/testProgressWidgetCasesInBothAppearances`
  (`--progress-widget-cases`): every case above in light and dark, with a
  scrub, a step tap, the regression button and the index. Screenshots
  `progress-widget-<case>-<mode>`.
- `.../testProgressPlanStepsShowDoneAndCurrentMarks` and
  `.../testProgressPlanEditsRefreshTheOpenDetailAndPreserveBlockedProgress`:
  step states, the spinner, and a plan edit on an open detail.
- E2E `IOS04FYIProgressTests/testProgressWidgetScrubsReportsAndPicksSteps`
  against a real Server and Agent.

Run through `Scripts/verify.sh test` with `HARKLIGHT_ONLY_TESTING` set to the
test, on isolated iPhone and iPad simulators.
