---
name: reviewwith-agy
description: "Review a change together with agy (the Antigravity CLI, Gemini): both review the same diff independently, Claude checks every finding against the code, and the user gets one ranked list of confirmed findings plus what was rejected and why. agy stays read-only; nothing is fixed without the user's go. Invoke with /reviewwith-agy [target] (no target: uncommitted changes; or a branch, a commit range, a commit)."
---

# /reviewwith-agy — two reviewers, one list

Two models miss different things. Both review the same change on their own, then Claude verifies
each finding, so the user gets the union of what both saw, minus what does not hold up. agy is
asked through `ask-agy` (see the `ask-agy` skill for how to ask and read its output); it cannot
run anything, so Claude does everything that needs a shell.

## 1. Prepare the change (Claude)

Target from the argument:

- none → uncommitted changes: `git diff HEAD` (`git diff` before the first commit), plus new
  untracked files that belong to the change (`git diff --no-index /dev/null <file>`)
- a branch → `git diff $(git merge-base <default branch> <branch>)..<branch>`
- a range `a..b` or a single commit → `git diff a..b` / `git show <commit>`

agy reads the files on disk, so for anything but uncommitted changes it would see the checked-out
revision, not the reviewed one. Then check the target out into a temporary worktree
(`git worktree add <scratchpad>/review-tree <rev>`), run `ask-agy` from there, and remove the
worktree afterwards (`git worktree remove`).

Write into the scratchpad:

- `review.diff` — the diff, with `-U10` for context.
- `review-context.md` — what the change is meant to do (from the conversation, commit messages or
  the merge request), which tests ran and their result, and the files worth reading beyond the
  diff (callers, the interface it implements, the tests).

Large diff (over roughly 1500 lines): split by area into several files and ask agy per part, in
one conversation: `--new` for the first part only.

## 2. Independent reviews

- Tell the user in one line that agy is reviewing, then start it in the background:
  `ask-agy --new --topic review --timeout 30m --progress <scratchpad>/agy.log --add-dir <scratchpad> "Review the change in <path>/review.diff, context in <path>/review-context.md. Report bugs, risks and missing cases, each with file:line, why it is wrong and a concrete failing case. Rank by severity. No style remarks unless they hide a bug."`
  The progress file shows how far agy is, if the user asks.
- Meanwhile review the diff yourself, the same way, without waiting for agy's list. Write your
  findings down before you read agy's.

## 3. Verify every finding

Merge both lists, removing duplicates, and note for each who found it (agy, Claude, both). Then
check each against the code: read the surrounding code, run the test, write a small reproduction
in the scratchpad. Classify:

- **confirmed** — shown by a test, a reproduction or unambiguous code;
- **plausible** — not shown, but you cannot rule it out; say what would settle it;
- **rejected** — wrong; say why in one line.

When you reject one of agy's findings and are not sure, send agy your reason once and let it
answer (`--topic review --add-dir <scratchpad>`, no `--new`). Do not go back and forth more than once per finding.

## 4. Result to the user

One list, most severe first: finding, `file:line`, failure case, status, found by. Then the
rejected findings, one line each with the reason. Close with a short verdict on the change.

Do not fix anything before the user says which findings to fix. After the fixes, agy may look at
the new diff once more.
