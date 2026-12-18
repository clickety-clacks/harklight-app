# Grouped questions: the checkmark scrolls to the next unanswered question

In a grouped-questions request (iPhone and iPad) the checkmark keeps its
existing look: unavailable until every question is answered. A tap while a
question is still unanswered sends nothing and smoothly scrolls the message
to the next unanswered question after the one last shown, wrapping to the
first unanswered one. Once every question is answered, the tap sends as before.

Focused acceptance test:
- `HarklightUITests/GroupedChoicesUITests/testCheckmarkScrollsToNextUnansweredQuestionThenSends`

Run through `Scripts/verify.sh test` with `HARKLIGHT_ONLY_TESTING` set to that
test on isolated iPhone and iPad simulators. It uses the offline grouped
fixture: tapping with nothing answered shows the first question, with only
the first answered shows the second, with only the second answered wraps back
to the first, and the tap with both answered sends (the request moves to
Replied). No account enrollment or external send occurs.
