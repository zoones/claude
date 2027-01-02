# ask-agy

A second opinion from another model, without handing it the keys: `/ask-agy <question>` (or "ask
agy" in a prompt) lets Claude ask [agy](https://antigravity.google), the Antigravity CLI, about a
plan, a diff, a bug or a design. agy reads the project and answers; Claude weighs the answer, tells
you what it takes over and why, and makes any change itself.

## Working it out together

`/workwith-agy <problem>` is for the harder cases: agy and Claude each form a view independently,
Claude checks the points they disagree on against the code (agy cannot run anything), agy answers
the evidence, and after at most three rounds you get one proposal plus the disagreements left
open. Claude says before each round what it asks, so you can step in.

`/reviewwith-agy [target]` reviews a change with two reviewers: the uncommitted changes, a branch,
a commit range or a commit. Both review the same diff independently, Claude checks every finding
against the code (test, reproduction), and you get one ranked list of confirmed and plausible
findings, who found each, and what was rejected and why. Nothing is fixed before you say which.

Claude also asks agy unasked, sparingly (at most three times per task, announced in one line):
before a design decision that is hard to undo, on a bug whose cause is still unclear, before a
large refactoring, or on a diff touching security or data deletion.

agy sends what it reads to Google: keep that in mind for code that must not go there.

## Read-only by construction

`bin/ask-agy` runs agy headless (`-p`) in plan mode, and plan mode is what keeps it read-only: it
denies file writes and shell commands. Headless agy *without* plan mode writes files without
asking (tested), so the script always passes `--mode plan` and never
`--dangerously-skip-permissions`. A denied action ends agy's turn, so the script flags an answer
cut short that way.

That holds as long as agy has no allow-rules of its own (`permissions.allow` in its
`settings.json`) and no MCP servers that write (`agy mcp list`).

Not blocked: agy's web search (`search_web`) still works in plan mode, and a deny rule in
`--settings` did not stop it. Search queries go to Google like everything else agy reads. agy also
runs its own hooks, e.g. those of plugins installed for Antigravity.

## Conversation and transcript

Follow-up questions continue the same agy conversation, one per project directory;
`/ask-agy --new …` starts a fresh one. Every question and answer is appended to a Markdown
transcript in `~/.cache/ask-agy/` (override with `ASK_AGY_STATE`).

## Long answers

agy is stopped after 10 minutes. `--timeout 30m` (or `ASK_AGY_TIMEOUT=30m`; the option wins) gives it
longer: seconds, minutes or hours, as in `90s`, `30m`, `1h`. 0 is refused, because a run that hangs
would then never end.

`--progress FILE` overwrites FILE and writes there, while agy works, which files it reads and the
answer so far, for `tail -f` or a look in between. Only you can read the file. Its last line is
`=== ask-agy: SUCCESS` or `=== ask-agy: FAILED: reason`.

When agy runs out of time or fails midway, what it had written is still printed and added to the
transcript, marked as incomplete, with exit code 1. A follow-up continues that conversation: agy
knows the question and the files it read, but not the text of the unfinished answer, so quote where
it should go on.

## Needs

`agy` (signed in) and `jq` (1.6 or newer) on PATH.

## Test

```bash
plugins/ask-agy/tests/ask-agy.tests.sh
```

A stub agy replays its output, so the tests spend no quota.
