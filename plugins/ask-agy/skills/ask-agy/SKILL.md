---
name: ask-agy
description: "Ask agy (the Antigravity CLI, Gemini) for a second opinion on a plan, a diff, a bug or a design, read-only: agy reads the project and answers, Claude decides and makes the changes. Invoke with /ask-agy <question>, /ask-agy --new <question> for a fresh agy conversation, or when the user says \"ask agy\" / \"frag agy\". Also use it unasked, sparingly, before a design decision with lasting consequences, when a bug's cause is still unclear after two hypotheses failed, or before a large refactoring (see Proactive use)."
---

# /ask-agy — a second opinion from agy

agy advises, Claude acts. agy never changes anything: `ask-agy` (the plugin's `bin/ask-agy`, on the
Bash tool's PATH) runs it headless in plan mode, where every file write and every shell command is
denied. It can read the project's files and answer. Whatever it proposes, Claude checks and, if it
holds up, makes the change itself.

## How to ask

1. Run it from the project directory agy should read (the session's working directory, as a rule):

   ```bash
   ask-agy "question"            # continues this project's agy conversation
   ask-agy --new "question"      # starts a fresh one (new subject, or agy got stuck)
   ask-agy --add-dir <dir> "question"   # agy may also read <dir>, e.g. the scratchpad
   ask-agy --topic <name> "question"    # a separate conversation per project and topic
   ask-agy --timeout 30m --progress <scratchpad>/agy.log "question"   # a large job
   ```

   agy reads only inside the project and the `--add-dir` directories: a file elsewhere is
   denied and its turn ends empty.

   An answer takes from 20 seconds to a few minutes. Run it with `run_in_background: true` when it
   may take longer than about 30 seconds, and wait for the completion notice.

   agy is stopped after 10 minutes. For a large job (a long draft, a review of many files) use
   `run_in_background: true` together with `--timeout 30m --progress <scratchpad>/agy.log`.
   Durations look like `90s`, `30m`, `1h`; `ASK_AGY_TIMEOUT` sets another default. The progress file
   is overwritten at the start and shows, while agy works, which files it reads and the answer so
   far; its last line is `=== ask-agy: SUCCESS` or `=== ask-agy: FAILED: …`. Look there when the
   user asks how far agy is, not in a loop.

2. Write a question agy can answer from the files alone, since it cannot run anything:
   - Name the files, functions or the diff it should look at. For a diff, put it in a file first
     (e.g. `git diff > <scratchpad>/change.diff`), name the file and pass
     `--add-dir <scratchpad>`: agy cannot run `git diff`.
   - Say what you want back: objections, a better approach, a proposed diff, a yes/no with reasons.
   - Ask for text only. A denied action ends agy's turn, so an answer that trails off after
     "I'll inspect …" means it tried to run something; ask again, narrower.

3. Give the user agy's answer in short (quote what matters), then your own verdict: what you take
   over, what you do not, and why. Do not adopt agy's proposal unchecked, and do not dismiss it
   without a reason.

## Proactive use

Ask agy on your own when a second mind is worth a minute of waiting:

- before a design decision that is hard to undo (data model, interfaces, architecture),
- when a bug's cause is still unclear after two hypotheses failed,
- before a large refactoring or migration, on the plan,
- on a diff that touches security, money, billing or data deletion,
- when a behaviour spans many files and you are not sure you see all of it.

Not for what a test, the compiler or reading one file answers, and not for routine work. At most
three unasked questions per task. Say in one line beforehand that you are asking agy and about
what, so the user can stop it. For a problem that needs more than one or two questions, suggest
`/workwith-agy` instead.

## Output

stdout carries agy's answer, then a line `[ask-agy] conversation … · transcript …`. When agy
tried an action that was denied, a `[ask-agy] agy tried something that was denied (…)` note
follows the answer. Exit 1 with agy's error on stderr when agy produced no result or ended with
an error (not signed in, quota, timeout). Report that to the user, do not retry in a loop. What agy
had written by then is on stdout between two `[ask-agy] INCOMPLETE ANSWER` lines; never pass it off as
the whole answer. The conversation is kept, so a follow-up can continue it, with a longer
`--timeout`. agy still knows the question and what it read, but not the text of its unfinished
answer: quote its last lines and say what is missing, "go on" alone is not enough. A saved
conversation agy no longer knows is dropped and the question asked again in a fresh one, with a
note saying so.

Every question and answer is appended to the transcript, one Markdown file per project in
`~/.cache/ask-agy/`.

## Limits

- agy cannot run tests, `git log` or other commands, so it sees only what is in files.
- agy is a different model with its own blind spots. Its agreement is no proof either.
- Not for handing agy work to do: for that the user starts agy themselves.
- agy can still search the web (it cannot be switched off), so do not paste secrets into a
  question.
- agy sends what it reads to Google. In a project whose code must not go there, do not ask
  unasked; ask the user first.
