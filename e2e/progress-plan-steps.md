# Progress plan steps

The Progress detail shows an agent's plan as ordinary text lines, the minimum
effective difference from plain text. There is no "Plan" or "Current step"
heading and no numbers. A done step has a small quiet checkmark in a leading
column; the current step, the one being worked on, has a small indeterminate spinner
in that column instead, and is semibold; every other not-done step has a faint empty ring.
When the bar is blocked, the current step keeps the faint ring (it is not being worked
on) and is semibold with a small grey "blocked" after it, and VoiceOver says "Current step, blocked". No cards, fills, connecting line or colour: it uses only the
existing text and secondary tokens, so it follows light and dark. The coral
"Blocked ·" line under the bar is unchanged.

A step is done when its label is in the plan's `done_steps` list, in any order, even
when it is also the current step. Labels that are not in the step list are ignored, and
an empty list means nothing is done. When the Server sends no `done_steps`, steps listed
before the current step are treated as done, and a finished bar (100%) with no current
step shows every step done. Both rules live in `progressPlanRows`.

Each line keeps `progress-plan-step-N` inside `progress-plan`. VoiceOver reads the
step text with the value "Done", "Current step" or "Current step, blocked"; done
steps also carry the selected trait.

Acceptance tests (isolated UI test host, no account or external send):
- `HarklightConversationUITests/ProgressRenderedUITests/testProgressPlanStepsShowDoneAndCurrentMarks`
  (`--progress-plan-variants`): mid-progress with no done list; ten steps with steps done
  out of order, the current step among them and an unknown label; finished with a null
  list; and an empty list (`--progress-plan-nothing-done`). Light and dark. In the
  mid-progress case the current step's mark changes between screenshots a quarter
  second apart (the spinner), while the done checkmark and upcoming ring do not.
  Screenshots: `progress-plan-steps-mid-<mode>`, `-ten-<mode>`, `-done-<mode>`.
- `.../testProgressPlanEditsRefreshTheOpenDetailAndPreserveBlockedProgress`: the
  blocked state and a plan edit that moves the done/current marks.

Run through `Scripts/verify.sh test` with `HARKLIGHT_ONLY_TESTING` set to the test,
on isolated iPhone and iPad simulators.
