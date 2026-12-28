# worklog

Book your working time per Claude Code session — and get it billed right.

- **`wl`** — declare what you are working on right now: `wl acme "order export"`, `wl stop`, `wl amend own`,
  `wl acme=60,own=40 "cutover"`, `wl parallel --from 14:00 "support"`. One line per entry in a plain log, tagged with
  the session, so concurrent tabs keep their own timelines. Claude calls it itself; `/wl` wraps it.
- **Activity stamps** — every tool call and every finished turn stamps the session's last activity, so `wl stop`
  closes at the last real work instead of at the moment somebody remembered to type it. A late stop bills idle time
  for good; a missing one can be repaired — so the stop errs early.
- **The active category in Claude's context** — every prompt carries the session's current category, and Claude
  says so when the work drifts away from it.
- **A band above the prompt** — `⏱ Own ▾ · Stop`: switch the category from now on or rebook the whole interval,
  stop it, without typing `wl` (`ctrl+x tab` focuses it, digits pick, `u`/`f` rebook/continue).
- **`/worktime`** — turns the log, your own keystrokes in the session transcripts, git commits of all configured
  repos, IDE and build logs and VPN sessions (Drawbridge's worktime log: which VPN, why, and the minutes someone
  worked through it) into per-day intervals per category, plus a booking view per billing scope. Parallel
  sessions are never booked twice: `wl parallel` declares a shared window, any other overlap is put to you.
- **Optional booking backend** — over the MCP server of a Zoones instance `/worktime` reads what is already booked,
  books the intervals you approved and reads them back (see "Booking backend").
- **Tickets** — `wl acme --ticket T-123 "export"` logs work on a ticket; with that backend `/worktime` knows the tickets
  not done yet, books the time there and asks where the ticket is unclear.

## Install

### Claude Code

```
/plugin marketplace add https://gitlab.com/zoones.net/oss/claude
/plugin install worklog@zoones
```

### Antigravity CLI (`agy`)

The same plugin folder ships `.antigravity-plugin/plugin.json` and root `hooks.json` — `wl`, activity stamps,
turn-start context injection, `/wl`, `/worktime` and `wl-statusline` all share `~/.claude/worklog/config.json` and
`~/.claude/worklog/worklog.log` with Claude Code (only the interactive band above the prompt is Claude-Code-only):

```bash
agy plugin install /path/to/claude/plugins/worklog
# or register the folder in ~/.gemini/config/plugins.json
```

In `agy`, activate your status line script with `/statusline /path/to/statusline.sh`.

Needs `jq`, `python3` and `git`.

## Configure

Everything about your clients lives in one file, `~/.claude/worklog/config.json` (override with `WL_CONFIG`) —
the scripts know none. `wl config` shows what applies, or prints this example when there is no file yet:

```json
{
  "log": "~/.claude/worklog/worklog.log",
  "author": "Your Name",
  "repos": [
    { "path": "~/projects/app", "name": "APP",
      "pathHints": { "clients/acme": "ACME" },
      "buildLogs": ["/tmp/app-*.log"] }
  ],
  "scopes": ["ACME", "OWN"],
  "categories": {
    "ACME": { "label": "Acme Corp", "short": "Acme", "keywords": ["acme"], "shares": { "ACME": 1 },
              "describe": "work for Acme only" },
    "OWN":  { "label": "Own", "shares": { "OWN": 1 }, "describe": "not debitable: tooling, infrastructure" },
    "BOTH": { "label": "Acme + own", "short": "A+O", "aliases": ["A+O"], "shares": { "ACME": 1, "OWN": 1 },
              "describe": "product work usable by Acme and ourselves", "default": true }
  },
  "rounding": { "granularityMinutes": 15, "leftoverTo": "OWN" },
  "activityTypes": { "D": "DEVELOPMENT", "C": "CONSULTING" },
  "defaultActivityType": "D"
}
```

| Key | Used by | Meaning |
|---|---|---|
| `log` | all | the worklog file (default `~/.claude/worklog/worklog.log`; `WL_LOG` overrides) |
| `scopes` | wl, /worktime | the billing scopes an explicit split may name (`wl acme=60,own=40`) |
| `categories` | all | what an entry is booked to, in the band's hotkey order |
| `…label` / `short` | band | the button / the picker row |
| `…aliases` | wl | other names `wl` takes for the category |
| `…shares` | /worktime | how the category fans out to the scopes |
| `…describe`, `default` | /worktime | what belongs there; the fallback category |
| `…keywords` | /worktime | commit subjects naming one of these words are tagged with the category |
| `author`, `repos` | /worktime | whose commits, in which repos (`pathHints` tag files, `name` tags the rest, `buildLogs` globs); without `repos` the current repo |
| `rounding` | /worktime | booking granularity and where the leftover quarter-hour goes |
| `activityTypes`, `defaultActivityType` | wl, status line, /worktime | optional: one letter per activity type of the instance, e.g. `{ "D": "DEVELOPMENT", "C": "CONSULTING" }`, and the letter an entry without one is of. `wl acme/c` logs consulting; the status line shows `ACME-C` / `ACME-D`; /worktime books with the type's id as `activityType`, `DEVELOPMENT` when nothing is configured |
| `vpn` | /worktime | VPN sessions from [Drawbridge](https://gitlab.com/zoones.net/oss/drawbridge)'s worktime log: `logDir` (default: Drawbridge's own folder) and `profiles` — VPN name glob (case-insensitive) or VPN id → category, e.g. `{ "Acme*": "ACME" }` |

### Booking backend (optional)

`/worktime` books over the MCP server of a Zoones instance (`https://<your instance>/ng_api/mcp`). It needs an API
token — in Zoones: user menu → API tokens, scope `TIME_TRACKING` (work time tools only) or `MCP` (every tool your
user may use). Keep it in a file only you can read (`chmod 600`), e.g. `~/.wow/mcp.env` with the line
`ZOONES_MCP_TOKEN=…`.

**Claude Code** — the token is read from that file at connect time, so it is in no configuration:

```bash
claude mcp add-json --scope user zoones '{
  "type": "http",
  "url": "https://<your instance>/ng_api/mcp",
  "headersHelper": ". \"$HOME/.wow/mcp.env\" && printf '\''{\"Authorization\":\"Bearer %s\"}'\'' \"$ZOONES_MCP_TOKEN\""
}'
claude mcp get zoones        # says "Connected"
```

**Antigravity CLI** — in `~/.gemini/config/mcp_config.json` (`chmod 600`, the token stands in it):

```json
{ "mcpServers": { "zoones": { "serverUrl": "https://<your instance>/ng_api/mcp",
                              "headers": { "Authorization": "Bearer <token>" } } } }
```

Booking writes into the live instance: `/worktime` asks you before it does. The `wl push`, `wl test`, `wl booked` and
`wl tickets` commands of earlier versions still work with `~/.wow/wl.env`, but `/worktime` no longer uses them and they
will be removed.

### Status line and plain terminal

A plugin cannot set the status line. On every session start the plugin keeps stable shims in
`~/.claude/worklog/bin/` pointing at its installed version — use them from your own status line script, and put
the folder on your `PATH` (or alias `wl`) to use `wl` outside Claude:

```bash
input=$(cat)
printf '%s' "$input" | ~/.claude/worklog/bin/wl-statusline     # ⏱ WL: ACME — order export (09:12)
```

## The log

```
2026-11-11T09:12:00+0100|1a2b3c4d|ACME|order export
2026-11-11T11:40:00+0100|1a2b3c4d|STOP|
2026-11-11T14:00:00+0100|parallel|PARALLEL|2026-11-11T15:12:00+0100|1a2b3c4d|support call
```

`ISO_TIMESTAMP|SESSION|CATEGORY|comment`; each entry ends the session's previous interval, `STOP` ends without
opening. `wl parallel` writes its window under the pseudo-session `parallel`, so no reader takes it for an open
interval. A ticket leads the comment: `[#T-123] order export`. Never edit the log by hand — `wl amend` rebooks and re-times entries.

## Develop

```bash
plugins/worklog/tests/wl.tests.sh          # wl, its hooks, status line, shims, VPN log reader (throwaway log and config)
claude plugin test plugins/worklog         # the band
claude plugin validate plugins/worklog
```
