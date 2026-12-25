# session-title

A Claude Code plugin that names every session after where it works and when it started there, as if
you had typed `/rename`. With several agents in several worktrees you see in the session list which
one is which.

| Session runs in | Title |
|---|---|
| a git worktree | `feature-x · 12-25 07:49` (the worktree's directory) |
| a normal checkout | `my-repo main · 12-25 07:49` (repository and branch) |
| no git repository | left alone |

- **When**: at the start, and with your next prompt after Claude moved into a worktree or the branch
  changed. Claude Code lets hooks set the title only at these two moments, not in the middle of a turn.
- **The time** (month-day hour:minute) is when this session began to work there. Resuming keeps it.
  A second agent in the same worktree gets its own, and so does a fork.
- **Your own names stay**: a title from `/rename` or `--name` is never replaced.
- **Generated titles**: in a git repository this title takes the place of the one Claude Code derives
  from the conversation.
- **Subagents** have no session title, so one that works in its own worktree is not named.

Needs `git` (2.31 or later) and `jq`. If anything fails, the prompt goes through and the title stays.

## Install

For all your sessions (global), type at the prompt of a Claude Code terminal session:

```
/plugin install session-title --marketplace https://gitlab.com/zoones.net/oss/claude.git
```

Answer `y` to add the marketplace and pick the **user** scope. Sessions started from then on are
named at the start, running ones with their next prompt.

## Develop

```bash
claude plugin validate plugins/session-title
plugins/session-title/tests/session-title.tests.sh
```
