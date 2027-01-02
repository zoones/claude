---
name: workwith-agy
description: "Work a hard problem out together with agy (the Antigravity CLI, Gemini) in a few rounds: both form a view independently, Claude checks the points they disagree on against the code, agy answers the evidence, and the user gets one proposal plus the disagreements left open. agy stays read-only; Claude makes the changes. Invoke with /workwith-agy <problem>."
---

# /workwith-agy — two models, one solution

For a problem worth a second mind: a design with lasting consequences, a bug whose cause is still
unclear, a refactoring across many files. Claude moderates and does all the work that needs a shell
or an edit; agy thinks along, read-only, through `ask-agy` (see the `ask-agy` skill for how to ask
and how to read its output). The user is the third participant and decides.

**Problem:** the argument of `/workwith-agy`. Without one, take the open problem of the
conversation and name it in one sentence.

## Rounds

Tell the user in one line before each round what you are asking agy, so they can step in. Call
`ask-agy --topic work --add-dir <scratchpad> …` every time (its own conversation, and agy may read
the scratchpad), in the background when it may take longer than about 30 seconds. For a round that
may take many minutes add `--timeout 30m --progress <scratchpad>/agy.log`; that file shows how far
agy is.

1. **Groundwork (Claude).** agy cannot run commands, so collect what needs one yourself: test
   output, `git log`, logs, query results, the diff. Write it to one file in the scratchpad
   (`agy-context.md`) and keep updating it. Name the relevant files in it.
2. **Independent views.** Start a fresh conversation with `--new` and ask agy for its own
   approach or diagnosis, pointing at `agy-context.md`, *without* your own solution, so it does not
   just anchor on yours. Form your own view meanwhile and write it down before you read agy's.
3. **Compare.** Sort into: agreed, disagreed, only one of you saw. A disagreement is not settled by
   arguing but by evidence: read the code, run the test, try it in the scratchpad. Note for each
   what decided it.
4. **Answer round.** Send agy the disagreements with your evidence (in `agy-context.md`) and ask:
   which of these do you keep, and why? Plus: what is still missing?
5. **Stop** when both agree, when a round brings nothing new, or after three rounds of 4. More
   rounds rarely help; then the user decides.

## Result to the user

- The joint proposal, short.
- What changed thanks to agy (and thanks to you), so the gain is visible.
- Disagreements left open: both positions in one line each, and your recommendation.
- What was checked against the code or a test, and what is only opinion.

Do not start changing code before the user agrees with the proposal. After the change, agy may
review the final diff once (`git diff > <scratchpad>/change.diff`, then ask about that file).
