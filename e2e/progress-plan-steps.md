# Progress plan steps

The Progress detail shows an agent's plan as ordinary text lines, the minimum
effective difference from plain text. There is no "Plan" or "Current step"
heading and no numbers. A done step has a small quiet checkmark in a leading
column; every not-done step has a faint empty ring; the current step is semibold.
When the bar is blocked, the current step is semibold with a small grey "blocked"
after it, and VoiceOver says "Current step, blocked". No cards, fills, connecting line or colour: it uses only the
existing text and secondary tokens, so it follows light and dark. The coral
"Blocked ·" line under the bar is unchanged.

The Progress data carries only the step list and the current step, so steps listed
before the current step are treated as done; a finished bar (100%) with no current
step shows every step done. That inference lives in `progressPlanRows` and nowhere
else, so a future per-step flag replaces it.

Each line keeps `progress-plan-step-N` inside `progress-plan`. VoiceOver reads the
step text with the value "Done", "Current step" or "Current step, blocked"; done
steps also carry the selected trait.

Acceptance tests (isolated UI test host, no account or external send):
- `HarklightConversationUITests/ProgressRenderedUITests/testProgressPlanStepsShowDoneAndCurrentMarks`
  (`--progress-plan-variants`): mid-progress, ten steps and finished, light and dark.
  Screenshots: `progress-plan-steps-mid-<mode>`, `-ten-<mode>`, `-done-<mode>`.
- `.../testProgressPlanEditsRefreshTheOpenDetailAndPreserveBlockedProgress`: the
  blocked state and a plan edit that moves the done/current marks.

Run through `Scripts/verify.sh test` with `HARKLIGHT_ONLY_TESTING` set to the test,
on isolated iPhone and iPad simulators.
