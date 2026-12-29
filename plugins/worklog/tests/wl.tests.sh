#!/usr/bin/env bash
# Tests for wl + its hooks — run directly: plugins/worklog/tests/wl.tests.sh
#
# Everything runs against a throwaway log and activity dir (WL_LOG / WL_ACTIVITY_DIR), so the
# real worklog is never touched. The focus is the stop timestamp: that value goes into billing
# unchallenged, so every branch that can produce it is pinned here.
set -uo pipefail

BIN="$(cd "$(dirname "${BASH_SOURCE[0]}")/../bin" && pwd)"
WL="$BIN/wl"
HOOK="$BIN/wl-activity-hook"
CONTEXT_HOOK="$BIN/wl-context-hook"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export WL_LOG="$tmp/worklog.log"
export WL_ACTIVITY_DIR="$tmp/activity"
export WL_SESSION="testsess"
# The categories the tests below book to — the scripts themselves know none.
export WL_CONFIG="$tmp/config.json"
cat > "$WL_CONFIG" <<'JSON'
{
  "scopes": ["ACME", "BETA", "OWN"],
  "categories": {
    "ACME": { "shares": { "ACME": 1 } },
    "BETA": { "shares": { "BETA": 1 } },
    "CLIENTS": { "shares": { "ACME": 1, "BETA": 1 } },
    "CLIENTS+OWN": { "aliases": ["C+O", "cl+own"], "shares": { "ACME": 1, "BETA": 1, "OWN": 1 } },
    "OWN": { "shares": { "OWN": 1 } }
  }
}
JSON

pass=0
fail=0

check() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    pass=$((pass + 1))
    printf '  PASS  %s\n' "$name"
  else
    fail=$((fail + 1))
    printf '  FAIL  %s\n        expected: %s\n        actual:   %s\n' "$name" "$expected" "$actual"
  fi
}

# Substring check as a function: a `case` pattern inside $( ) would close the substitution
# on its own `)`.
contains() {
  case "$1" in
    *"$2"*) printf 'yes' ;;
    *) printf 'no (%s)' "$1" ;;
  esac
}

# "stamped now" assertions straddle a minute boundary every now and then — accept the minute
# before and after, so the suite fails on behaviour and not on the clock.
checkNow() {
  local name="$1" actual="$2" before="$3" after
  after=$(date +%H:%M)
  if [ "$actual" = "$before" ] || [ "$actual" = "$after" ]; then
    pass=$((pass + 1))
    printf '  PASS  %s\n' "$name"
  else
    fail=$((fail + 1))
    printf '  FAIL  %s\n        expected: %s or %s\n        actual:   %s\n' "$name" "$before" "$after" "$actual"
  fi
}

# The timestamp of the last STOP line of the test session, as HH:MM.
lastStopTime() {
  awk -F'|' -v s="$WL_SESSION" '$2==s && $3=="STOP" {t=$1} END {print substr(t,12,5)}' "$WL_LOG"
}

# HH:MM <minutes> ago (negative = in the future) — for explicit --at times, where the test itself
# chooses the time and no stamp is involved
clockAgo() {
  local epoch=$(( $(date +%s) - $1 * 60 ))
  date -r "$epoch" +%H:%M 2>/dev/null || date -d "@$epoch" +%H:%M
}

# HH:MM of <seconds> after the last stamp written by stampActivity — expected stops are derived
# from the stamp's own epoch, like wl does, so a minute rolling over mid-test cannot split them.
afterStamp() {
  local epoch=$(( stampEpoch + $1 ))
  date -r "$epoch" +%H:%M 2>/dev/null || date -d "@$epoch" +%H:%M
}

stampEpoch=0
stampActivity() {  # stampActivity <secondsAgo> — call WITHOUT $( ) so stampEpoch is kept
  mkdir -p "$WL_ACTIVITY_DIR"
  local epoch iso
  epoch=$(( $(date +%s) - $1 ))
  stampEpoch=$epoch
  iso=$(date -r "$epoch" +%FT%T%z 2>/dev/null || date -d "@$epoch" +%FT%T%z)
  printf '%s|%s\n' "$epoch" "$iso" > "$WL_ACTIVITY_DIR/$WL_SESSION"
  printf '%s' "${iso:11:5}"
}

# Opens an interval that started <minutesAgo> ago (default 2h) for <session> (default the test
# session). Written directly, because wl can only stamp "now" — and an interval that started this
# second would make every backdated stop look like it precedes its own start.
reset() {
  local minutesAgo="${1:-120}" session="${2:-$WL_SESSION}" epoch iso
  rm -rf "$WL_ACTIVITY_DIR"
  epoch=$(( $(date +%s) - minutesAgo * 60 ))
  iso=$(date -r "$epoch" +%FT%T%z 2>/dev/null || date -d "@$epoch" +%FT%T%z)
  printf '%s|%s|OWN|test entry\n' "$iso" "$session" > "$WL_LOG"
}

echo "wl tests"

# --- the bug this exists for: an idle tail must not be booked ------------------------------
# The stop lands on the last activity plus at most the reading tail (default 3 min — reading the
# last answer is work); everything beyond is dropped.
reset
stampActivity 3600 > /dev/null
out=$("$WL" stop)
check "idle tail is cut back to the last activity plus the reading tail" "$(afterStamp 180)" "$(lastStopTime)"
check "the dropped idle time is reported" "yes" "$(contains "$out" "57 min idle not booked")"

# --- a gap just under the old 10-minute threshold is not booked whole -------------------------
# What happened on 2026-10-06: last answer 09:52, /wl stop at 10:01. A threshold booked the
# whole 9 minutes because they were under it; one minute more and it booked none — the cap has
# no such jump.
reset
stampActivity 540 > /dev/null
"$WL" stop > /dev/null
check "a 9-minute gap books only the reading tail" "$(afterStamp 180)" "$(lastStopTime)"

# --- the stop request itself must not count as activity ---------------------------------------
# The context hook fires BEFORE the turn that runs `wl stop`. If it stamped the activity file,
# the idle gap would always be ~0 and the clip could never engage — the whole feature would be
# dead on the one path everybody uses (/wl stop).
reset
stampActivity 3600 > /dev/null
printf '{"session_id":"%s-aaaa"}' "$WL_SESSION" | "$CONTEXT_HOOK" > /dev/null
"$WL" stop > /dev/null
check "a prompt right before the stop does not defeat the clip" "$(afterStamp 180)" "$(lastStopTime)"

# --- a gap within the reading tail is booked in full --------------------------------------------
reset
stampActivity 120 > /dev/null
"$WL" stop > /dev/null
checkNow "gap within the reading tail stamps now" "$(lastStopTime)" "$(date +%H:%M)"

# --- the reading tail is configurable -----------------------------------------------------------
reset
stampActivity 300 > /dev/null
WL_READ_TAIL=60 "$WL" stop > /dev/null
check "WL_READ_TAIL shortens the booked tail" "$(afterStamp 60)" "$(lastStopTime)"

reset
stampActivity 300 > /dev/null
out=$(WL_READ_TAIL=abc "$WL" stop 2>&1)
check "a non-numeric WL_READ_TAIL falls back to 180s" "$(afterStamp 180)" "$(lastStopTime)"
check "and says so" "yes" "$(contains "$out" "WL_READ_TAIL must be seconds")"

# --- explicit overrides -----------------------------------------------------------------------
reset
stampActivity 3600 > /dev/null
"$WL" stop --now > /dev/null
checkNow "--now overrides the activity stamp" "$(lastStopTime)" "$(date +%H:%M)"

# A fixed clock time would make this test pass or fail depending on the hour it runs at.
reset 600
pastTime=$(date -r "$(( $(date +%s) - 5400 ))" +%H:%M 2>/dev/null || date -d '90 minutes ago' +%H:%M)
"$WL" stop --at "$pastTime" > /dev/null
check "--at takes an explicit time" "$pastTime" "$(lastStopTime)"

# --- an end in the future would over-book ------------------------------------------------------
reset
futureTime=$(date -r "$(( $(date +%s) + 5400 ))" +%H:%M 2>/dev/null || date -d '90 minutes' +%H:%M)
out=$("$WL" stop --at "$futureTime")
checkNow "--at in the future is pulled back to now" "$(lastStopTime)" "$(date +%H:%M)"
check "and it says why" "yes" "$(contains "$out" "future")"

reset
expected=$(date -r "$(( $(date +%s) - 1800 ))" +%H:%M 2>/dev/null || date -d '30 minutes ago' +%H:%M)
"$WL" stop --ago 30m > /dev/null
check "--ago counts back from now" "$expected" "$(lastStopTime)"

# --- a missing stamp must be visible, not silently "now" --------------------------------------
reset
out=$("$WL" stop)
check "no activity data is reported" "yes" "$(contains "$out" "no activity data")"
checkNow "no activity data still stamps now" "$(lastStopTime)" "$(date +%H:%M)"

# --- work outside the session (IDE, phone) must not be clipped away ----------------------------
# The hook only sees this session. An activity stamp older than the interval start therefore
# means "nothing happened IN here", not "work ended then" — over-booking is visible and
# amendable, silently swallowing hours of IDE work is not.
reset 60
stampActivity 7200 > /dev/null
out=$("$WL" stop)
checkNow "a stamp older than the interval start does not clip" "$(lastStopTime)" "$(date +%H:%M)"
check "and it says why" "yes" "$(contains "$out" "precedes")"

# ...also when the stamp is only a minute before the start — the usual case, since the call that
# opened the interval sits right after the previous turn's stamp. Checked on the stamp itself: with
# the reading tail added it would land after the start and book the interval as 0-3 minutes.
reset 60
stampActivity 3660 > /dev/null
out=$("$WL" stop)
checkNow "a stamp just before the interval start does not clip either" "$(lastStopTime)" "$(date +%H:%M)"
check "and it says why" "yes" "$(contains "$out" "precedes")"

# --- a stop must never precede this session's own last entry ----------------------------------
reset
out=$("$WL" stop --at 00:01)
checkNow "end before the session start falls back to now" "$(lastStopTime)" "$(date +%H:%M)"
check "the fallback says why" "yes" "$(contains "$out" "precedes")"

# --- an unwritable timestamp must never reach the log -------------------------------------------
# WorklogParser aborts the whole import on the first unparseable line, so one bad entry makes
# the entire log unpushable — and `amend --at` only re-times lines of the own session, so a bad
# stamp must never be written in the first place.
# Exit 1, not 2: the refusal happens at the single validation choke point in front of the
# write, not at the argument parser. (A corrupt activity stamp is caught earlier: only its epoch
# is used, and a non-numeric one reports "no activity data".)
reset
"$WL" stop --at 19:99 > /dev/null 2>&1
check "an out-of-range time is rejected" "1" "$?"
check "and nothing was logged" "" "$(awk -F'|' '$3=="STOP"' "$WL_LOG")"

reset
mkdir -p "$WL_ACTIVITY_DIR"
printf '%s|\n' "$(( $(date +%s) - 3600 ))" > "$WL_ACTIVITY_DIR/$WL_SESSION"   # truncated stamp
"$WL" stop > /dev/null 2>&1
check "a truncated activity stamp writes no empty timestamp" "" \
  "$(awk -F'|' '$1=="" {print "EMPTY TIMESTAMP WRITTEN"}' "$WL_LOG")"

# --- everything wl writes has to parse back ------------------------------------------------------
reset
stampActivity 3600 > /dev/null
"$WL" stop > /dev/null
written=$(awk -F'|' '$3=="STOP" {print $1}' "$WL_LOG")
check "the written stamp round-trips through date" "yes" \
  "$( (date -j -f '%Y-%m-%dT%H:%M:%S%z' "$written" +%s > /dev/null 2>&1 || date -d "$written" +%s > /dev/null 2>&1) && echo yes || echo "no ($written)")"

# --- bad arguments are rejected, not guessed --------------------------------------------------
reset
"$WL" stop --at 25h > /dev/null 2>&1
check "--at rejects garbage" "2" "$?"
"$WL" stop --ago 5x > /dev/null 2>&1
check "--ago rejects garbage" "2" "$?"
"$WL" stop -now > /dev/null 2>&1
check "a mistyped flag is refused, not logged as a comment" "2" "$?"
check "and nothing was logged" "" "$(awk -F'|' '$3=="STOP"' "$WL_LOG")"

# --- a stop for yesterday needs the date, not just the time -------------------------------------
reset
yesterday=$(date -r "$(( $(date +%s) - 86400 ))" +%F 2>/dev/null || date -d 'yesterday' +%F)
printf '%sT08:00:00%s|%s|OWN|yesterday\n' "$yesterday" "$(date +%z)" "$WL_SESSION" > "$WL_LOG"
"$WL" stop --at "$yesterday 17:00" > /dev/null
check "--at accepts an explicit date" "${yesterday}T17:00:00" \
  "$(awk -F'|' '$3=="STOP" {print substr($1,1,19)}' "$WL_LOG")"

# --- the comment argument still works (old signature) -----------------------------------------
reset
"$WL" stop "feierabend" > /dev/null
check "comment is kept" "feierabend" "$(awk -F'|' '$3=="STOP" {c=$4} END {print c}' "$WL_LOG")"

# --- sessions stay independent -----------------------------------------------------------------
reset
stampActivity 3600 > /dev/null
WL_SESSION=othersess "$WL" stop > /dev/null
check "another session does not consume this session's stamp" "" "$(lastStopTime)"

# --- an explicit share split goes into the category field ----------------------------------------
# The import takes either a category or explicit shares per billing scope; the log carries the
# split in the category field so every line keeps its four fields.
lastCategory() {
  awk -F'|' -v s="$WL_SESSION" '$2==s {c=$3} END {print c}' "$WL_LOG"
}
reset
"$WL" acme=60,own=40 "migration" > /dev/null
check "shares are written upper-case in the given order" "ACME=60,OWN=40" "$(lastCategory)"
check "the comment stays the fourth field" "migration" "$(awk -F'|' -v s="$WL_SESSION" '$2==s {c=$4} END {print c}' "$WL_LOG")"
"$WL" acme=33.5,beta=33.5,own=33 > /dev/null
check "decimal percentages are accepted" "ACME=33.5,BETA=33.5,OWN=33" "$(lastCategory)"
"$WL" acme=060,own=40.0 > /dev/null
check "percentages are written in canonical form" "ACME=60,OWN=40" "$(lastCategory)"
"$WL" acme,own > /dev/null
check "scopes without percentages mean an even split" "ACME,OWN" "$(lastCategory)"

reset
before=$(cat "$WL_LOG")
"$WL" acme=60,own=30 > /dev/null 2>&1
check "shares not adding up to 100 are refused" "2" "$?"
"$WL" acme=60,own > /dev/null 2>&1
check "a mix of set and unset percentages is refused" "2" "$?"
"$WL" acme=60,acme=40 > /dev/null 2>&1
check "a scope named twice is refused" "2" "$?"
"$WL" acme=50,clients=50 > /dev/null 2>&1
check "a category is not a billing scope" "2" "$?"
"$WL" acme=100 > /dev/null 2>&1
check "a single scope is a category, not a split" "2" "$?"
"$WL" acme=60,own=40, > /dev/null 2>&1
check "a trailing comma is refused" "2" "$?"
"$WL" acme,,own > /dev/null 2>&1
check "an empty part is refused" "2" "$?"
"$WL" "acme beta,own" > /dev/null 2>&1
check "whitespace inside a scope is refused" "2" "$?"
"$WL" acme=50,own=50.001 > /dev/null 2>&1
check "a sum just off 100 is refused" "2" "$?"
"$WL" acme=50,own=50.00000000001 > /dev/null 2>&1
check "more than two decimals are refused" "2" "$?"
# Unquoted word splitting would also glob: `ACM?` matched a file named ACME and passed as a scope.
(cd "$tmp" && touch ACME && "$WL" 'acm?,own' > /dev/null 2>&1)
check "a glob pattern is not expanded into a scope" "2" "$?"
"$WL" acme=100,own=0 > /dev/null 2>&1
check "a zero share is refused" "2" "$?"
"$WL" acme=abc,own=40 > /dev/null 2>&1
check "a non-numeric share is refused" "2" "$?"
check "and none of them was logged" "$before" "$(cat "$WL_LOG")"

reset
"$WL" amend acme=60,own=40 > /dev/null
check "amend accepts shares" "ACME=60,OWN=40" "$(lastCategory)"
check "and keeps the comment" "test entry" "$(awk -F'|' -v s="$WL_SESSION" '$2==s {c=$4} END {print c}' "$WL_LOG")"
"$WL" amend acme=60,own=50 > /dev/null 2>&1
check "amend refuses invalid shares" "2" "$?"
check "and leaves the line alone" "ACME=60,OWN=40" "$(lastCategory)"

# --- amend --at re-times an entry already written ---------------------------------------------
# A stop written too late (the old idle threshold) is the reason this exists: the only other way
# to correct it was editing the log by hand, where one unparseable stamp makes it unpushable.
reset
"$WL" stop --at "$(clockAgo 60)" "feierabend" > /dev/null
"$WL" amend --at "$(clockAgo 90)" > /dev/null
check "amend --at moves the line" "$(clockAgo 90)" "$(lastStopTime)"
check "and keeps it a STOP with its comment" "STOP|feierabend" \
  "$(awk -F'|' -v s="$WL_SESSION" '$2==s {l=$3"|"$4} END {print l}' "$WL_LOG")"

before=$(cat "$WL_LOG")
"$WL" amend --at "$(clockAgo -3600)" > /dev/null 2>&1
check "amend --at refuses the future" "2" "$?"
"$WL" amend --at "$(clockAgo 180)" > /dev/null 2>&1
check "amend --at refuses a time before the session's previous entry" "2" "$?"
"$WL" amend --at 19:99 > /dev/null 2>&1
check "amend --at refuses an invalid time" "2" "$?"
check "and none of them changed the log" "$before" "$(cat "$WL_LOG")"

# the entry before a later one cannot be moved past it — the later one written 70 min ago
# directly, since wl itself only stamps "now"
nextEpoch=$(( $(date +%s) - 70 * 60 ))
printf '%s|%s|OWN|next\n' "$(date -r "$nextEpoch" +%FT%T%z 2>/dev/null || date -d "@$nextEpoch" +%FT%T%z)" \
  "$WL_SESSION" >> "$WL_LOG"
"$WL" amend -2 --at "$(clockAgo 60)" > /dev/null 2>&1
check "amend --at refuses a time after the session's next entry" "2" "$?"

# with a category the line is rebooked AND re-timed in one go
reset
"$WL" amend --at "$(clockAgo 100)" acme "moved" > /dev/null
check "amend --at with a category rebooks too" "ACME|moved" \
  "$(awk -F'|' -v s="$WL_SESSION" '$2==s {l=$3"|"$4} END {print l}' "$WL_LOG")"
check "and re-times it" "$(clockAgo 100)" \
  "$(awk -F'|' -v s="$WL_SESSION" '$2==s {t=substr($1,12,5)} END {print t}' "$WL_LOG")"

# --- a new entry may start earlier than now, never before the session's last entry ---------------
# "since 14:00 this is ACME": without --at the only way was a new entry now plus amend --at, which
# cannot move it past nothing — or a hand edit of the log.
reset
"$WL" acme --at "$(clockAgo 30)" "cutover" > /dev/null
check "an entry --at starts at the given time" "$(clockAgo 30)|ACME|cutover" \
  "$(awk -F'|' -v s="$WL_SESSION" '$2==s {l=substr($1,12,5)"|"$3"|"$4} END {print l}' "$WL_LOG")"

before=$(cat "$WL_LOG")
# Appended at the end, an earlier stamp would make it the session's "last line" while a later
# entry exists — every reader takes the last line as the open interval.
"$WL" beta --at "$(clockAgo 60)" > /dev/null 2>&1
check "an entry --at refuses a time before the session's last entry" "2" "$?"
"$WL" beta --at "$(clockAgo -60)" > /dev/null 2>&1
check "an entry --at refuses the future" "2" "$?"
"$WL" beta --at 25:61 > /dev/null 2>&1
check "an entry --at refuses an invalid time" "2" "$?"
check "and none of them was logged" "$before" "$(cat "$WL_LOG")"

# --- parallel: sessions open in a window share its time --------------------------------------------
# Two tabs at once are one person: /worktime must not book that wall-clock time twice. The window is
# its own line under the pseudo-session `parallel`, so it is nobody's open interval.
reset
"$WL" parallel --from "$(clockAgo 90)" --to "$(clockAgo 30)" "VPN" > /dev/null
check "a parallel window is written under its own pseudo-session, naming the declaring one" \
  "$(clockAgo 90)|parallel|PARALLEL|$(clockAgo 30)|$WL_SESSION|VPN" \
  "$(awk -F'|' '$2=="parallel" {print substr($1,12,5)"|"$2"|"$3"|"substr($4,12,5)"|"$5"|"$6}' "$WL_LOG")"
check "the session's open interval is still its own entry" "OWN" "$(lastCategory)"
check "the context hook still sees the session's own entry" "yes" \
  "$(contains "$(printf '{"session_id":"%s-aaaa"}' "$WL_SESSION" | "$CONTEXT_HOOK")" "OWN")"
"$WL" amend acme > /dev/null
check "amend still reaches the session's own entry" "ACME" "$(lastCategory)"
check "and leaves the window alone" "PARALLEL" "$(awk -F'|' '$2=="parallel" {print $3}' "$WL_LOG")"

reset
before=$(date +%H:%M)
"$WL" parallel --from "$(clockAgo 10)" > /dev/null
checkNow "--to defaults to now" "$(awk -F'|' '$2=="parallel" {print substr($4,12,5)}' "$WL_LOG")" "$before"

reset
before=$(cat "$WL_LOG")
"$WL" parallel --to "$(clockAgo 10)" > /dev/null 2>&1
check "parallel refuses a window without --from" "2" "$?"
"$WL" parallel --from "$(clockAgo 10)" --to "$(clockAgo 20)" > /dev/null 2>&1
check "parallel refuses a window running backwards" "2" "$?"
"$WL" parallel --from "$(clockAgo 10)" --to "$(clockAgo -60)" > /dev/null 2>&1
check "parallel refuses a window into the future" "2" "$?"
"$WL" parallel --from 14:61 > /dev/null 2>&1
check "parallel refuses an invalid time" "2" "$?"
"$WL" parallel -from "$(clockAgo 10)" > /dev/null 2>&1
check "parallel refuses a mistyped flag" "2" "$?"
check "and none of them was logged" "$before" "$(cat "$WL_LOG")"

# --- the configuration names the categories, the scripts none ---------------------------------------
# One file for wl, hooks, status line, /worktime and the worklog band: another project with other
# clients needs another file, not another script.
reset
"$WL" c+o "alias" > /dev/null
check "an alias of the configuration books its category" "CLIENTS+OWN" "$(lastCategory)"
"$WL" cl+own > /dev/null
check "aliases are matched case-insensitively" "CLIENTS+OWN" "$(lastCategory)"
before=$(cat "$WL_LOG")
"$WL" gamma > /dev/null 2>&1
check "a category the configuration does not name is refused" "2" "$?"
"$WL" "acme beta" > /dev/null 2>&1
check "two names are not one category (the lists are space-separated)" "2" "$?"
check "and nothing was logged" "$before" "$(cat "$WL_LOG")"

cat > "$tmp/other.json" <<'JSON'
{ "scopes": ["GAMMA", "DELTA"], "categories": { "GAMMA": {}, "DELTA": {} } }
JSON
WL_CONFIG="$tmp/other.json" "$WL" gamma=60,delta=40 "other project" > /dev/null
check "another configuration brings its own categories and scopes" "GAMMA=60,DELTA=40" "$(lastCategory)"
WL_CONFIG="$tmp/other.json" "$WL" acme > /dev/null 2>&1
check "  and only those" "2" "$?"

reset
before=$(cat "$WL_LOG")
out=$(WL_CONFIG="$tmp/missing.json" "$WL" acme 2>&1)
check "without a configuration a category is refused" "yes" "$(contains "$out" "no configuration at $tmp/missing.json")"
check "  and nothing was logged" "$before" "$(cat "$WL_LOG")"
WL_CONFIG="$tmp/missing.json" "$WL" stop > /dev/null
check "  but stop still works" "STOP" "$(lastCategory)"
check "wl config shows an example when there is none" "yes" \
  "$(contains "$(WL_CONFIG="$tmp/missing.json" "$WL" config)" '"categories"')"

printf '{ "scopes": ["A"], "categories": { "A|B": {} } }' > "$tmp/bad.json"
WL_CONFIG="$tmp/bad.json" "$WL" a > /dev/null 2>&1
check "a name the log cannot carry is refused" "2" "$?"
printf 'not json' > "$tmp/broken.json"
WL_CONFIG="$tmp/broken.json" "$WL" a > /dev/null 2>&1
check "a broken configuration is refused" "2" "$?"

# The log file named in the configuration is where wl writes AND where the hooks read.
printf '{ "log": "%s", "scopes": ["OWN"], "categories": { "OWN": {} } }' "$tmp/sub/fromconfig.log" > "$tmp/withlog.json"
env -u WL_LOG WL_CONFIG="$tmp/withlog.json" "$WL" own "logged there" > /dev/null
check "wl writes to the log the configuration names (creating its folder)" "OWN|logged there" \
  "$(awk -F'|' -v s="$WL_SESSION" '$2==s {print $3"|"$4}' "$tmp/sub/fromconfig.log" 2>/dev/null)"
check "the context hook reads that log too" "yes" \
  "$(contains "$(printf '{"session_id":"%s-aaaa"}' "$WL_SESSION" | env -u WL_LOG WL_CONFIG="$tmp/withlog.json" "$CONTEXT_HOOK")" "OWN")"
check "wl config shows it" "yes" "$(contains "$(env -u WL_LOG WL_CONFIG="$tmp/withlog.json" "$WL" config)" "$tmp/sub/fromconfig.log")"
check "the status line reads that log too" "yes" \
  "$(contains "$(printf '{"session_id":"%s-aaaa"}' "$WL_SESSION" | env -u WL_LOG WL_CONFIG="$tmp/withlog.json" "$BIN/wl-statusline")" "OWN")"

echo "wl-statusline tests"

# --- the status line shows this session's interval, nothing of other sessions ------------------------
statusOf() {  # statusOf <session tag> — the status line without its colours
  printf '{"session_id":"%s-aaaa"}' "$1" | "$BIN/wl-statusline" | sed $'s/\033\\[[0-9;]*m//g'
}
reset
"$WL" acme "order export" > /dev/null
check "the running interval with its comment" "yes" "$(contains "$(statusOf "$WL_SESSION")" "ACME — order export")"
"$WL" parallel --from "$(clockAgo 30)" "other tab" > /dev/null
check "a parallel window line is nobody's interval" "yes" "$(contains "$(statusOf "$WL_SESSION")" "ACME — order export")"
check "another session sees nothing of it" "⏱ WL: —" "$(statusOf othersess)"
"$WL" stop > /dev/null
check "a stop shows as stopped" "yes" "$(contains "$(statusOf "$WL_SESSION")" "stopped")"

# --- activity types: one letter after the category, the default written without it -----------------
# A code review billed as consulting is decided when it is logged, so the status line can show it.
cat > "$tmp/typed.json" <<'JSON'
{
  "scopes": ["ACME", "OWN"],
  "categories": { "ACME": { "shares": { "ACME": 1 } }, "OWN": { "shares": { "OWN": 1 } } },
  "activityTypes": { "D": "DEVELOPMENT", "C": "CONSULTING" },
  "defaultActivityType": "D"
}
JSON
reset
WL_CONFIG="$tmp/typed.json" "$WL" acme/c "review" > /dev/null
check "a type letter is logged after the category" "ACME/C" "$(lastCategory)"
check "the status line shows it as CATEGORY-LETTER" "yes" \
  "$(contains "$(WL_CONFIG="$tmp/typed.json" statusOf "$WL_SESSION")" "ACME-C — review")"
WL_CONFIG="$tmp/typed.json" "$WL" amend own > /dev/null
check "amend without a letter keeps the line's type" "OWN/C" "$(lastCategory)"
WL_CONFIG="$tmp/typed.json" "$WL" amend own/d > /dev/null
check "the default letter is written without a suffix" "OWN" "$(lastCategory)"
check "and the status line shows the default letter" "yes" \
  "$(contains "$(WL_CONFIG="$tmp/typed.json" statusOf "$WL_SESSION")" "OWN-D — review")"
WL_CONFIG="$tmp/typed.json" "$WL" acme=60,own=40/c "joint review" > /dev/null
check "a split takes a letter too" "ACME=60,OWN=40/C" "$(lastCategory)"
check "the context hook names the type with the category" "yes" \
  "$(contains "$(printf '{"session_id":"%s-aaaa"}' "$WL_SESSION" | WL_CONFIG="$tmp/typed.json" "$CONTEXT_HOOK")" "ACME=60,OWN=40/C")"
check "wl config lists the letters" "yes" \
  "$(contains "$(WL_CONFIG="$tmp/typed.json" "$WL" config)" "C=CONSULTING")"
before=$(cat "$WL_LOG")
WL_CONFIG="$tmp/typed.json" "$WL" acme/x > /dev/null 2>&1
check "a letter the configuration does not name is refused" "2" "$?"
"$WL" acme/c > /dev/null 2>&1
check "without activityTypes no letter is accepted" "2" "$?"
check "and none of them was logged" "$before" "$(cat "$WL_LOG")"
"$WL" acme "plain" > /dev/null
check "without activityTypes the status line shows no letter" "yes" \
  "$(contains "$(statusOf "$WL_SESSION")" "ACME — plain")"
printf '{ "scopes": ["A"], "categories": { "A": {} }, "activityTypes": { "CO": "CONSULTING" } }' > "$tmp/badtype.json"
WL_CONFIG="$tmp/badtype.json" "$WL" a > /dev/null 2>&1
check "an activity type that is not one letter is refused" "2" "$?"

# --- a ticket leads the comment, so every reader of the log shows it ---------------------------------
lastEntry() { tail -1 "$WL_LOG" | cut -d'|' -f3-; }
reset
"$WL" acme --ticket t-202612ab34 "order export" > /dev/null
check "a ticket is logged in front of the comment" "ACME|[#T-202612AB34] order export" "$(lastEntry)"
check "the status line shows it" "yes" "$(contains "$(statusOf "$WL_SESSION")" "ACME — [#T-202612AB34] order export")"
"$WL" amend own > /dev/null
check "rebooking keeps the ticket" "OWN|[#T-202612AB34] order export" "$(lastEntry)"
"$WL" amend own "label print" > /dev/null
check "rewording keeps the ticket" "OWN|[#T-202612AB34] label print" "$(lastEntry)"
"$WL" amend --ticket "#T-7" > /dev/null
check "amend --ticket alone moves the entry to another ticket" "OWN|[#T-7] label print" "$(lastEntry)"
"$WL" amend acme --ticket T-8 "a | b" > /dev/null
check "the options may follow the category" "ACME|[#T-8] a | b" "$(lastEntry)"
"$WL" amend --no-ticket > /dev/null
check "amend --no-ticket takes it off" "ACME|a | b" "$(lastEntry)"
"$WL" acme --ticket T-9 > /dev/null
check "with a ticket the comment may be missing" "ACME|[#T-9]" "$(lastEntry)"
"$WL" amend own > /dev/null
check "  also after an amend" "OWN|[#T-9]" "$(lastEntry)"
"$WL" acme "[#T-9] carried over" > /dev/null
check "a comment already led by a ticket stays as it is (the band continues an entry that way)" \
  "ACME|[#T-9] carried over" "$(lastEntry)"
"$WL" acme "next" > /dev/null
check "a new entry does not inherit the ticket" "ACME|next" "$(lastEntry)"
reset
"$WL" acme --ticket T-5 --at "$(clockAgo 60)" "earlier" > /dev/null
check "--ticket and --at go together" "$(clockAgo 60) ACME|[#T-5] earlier" \
  "$(tail -1 "$WL_LOG" | awk -F'|' '{print substr($1,12,5) " " $3 "|" $4}')"
before=$(cat "$WL_LOG")
"$WL" acme --ticket "order export" > /dev/null 2>&1
check "a comment in place of the number is refused" "2" "$?"
"$WL" acme --ticket "T-1|STOP" > /dev/null 2>&1
check "a number that would break the line is refused" "2" "$?"
"$WL" acme --ticket > /dev/null 2>&1
check "a missing number is refused" "2" "$?"
"$WL" acme --tikcet T-1 "typo" > /dev/null 2>&1
check "a mistyped option is refused, not logged as the comment" "2" "$?"
"$WL" acme "export" --ticket T-1 > /dev/null 2>&1
check "an option behind the comment is refused, not logged as part of it" "2" "$?"
"$WL" amend acme "export" --no-ticket > /dev/null 2>&1
check "  in amend too" "2" "$?"
check "and none of them was logged" "$before" "$(cat "$WL_LOG")"
"$WL" acme "--at is documented" > /dev/null
check "a comment may start with an option's name" "ACME|--at is documented" "$(lastEntry)"
"$WL" stop --now > /dev/null
before=$(cat "$WL_LOG")
"$WL" amend --ticket T-1 > /dev/null 2>&1
check "a stop takes no ticket" "2" "$?"
check "  and stays as it was" "$before" "$(cat "$WL_LOG")"
"$WL" amend -2 --ticket T-1 > /dev/null
check "  the entry before it does" "yes" "$(contains "$(cat "$WL_LOG")" "ACME|[#T-1] --at is documented")"
reset
"$WL" amend --at "$(clockAgo 90)" --ticket T-3 > /dev/null
check "amend takes --at and --ticket together" "$(clockAgo 90) OWN|[#T-3] test entry" \
  "$(tail -1 "$WL_LOG" | awk -F'|' '{print substr($1,12,5) " " $3 "|" $4}')"
"$WL" amend --at "$(clockAgo 80)" > /dev/null
check "re-timing keeps the ticket" "OWN|[#T-3] test entry" "$(lastEntry)"
"$WL" stop --at "$(clockAgo 30)" "[#T-3] done" > /dev/null
"$WL" amend --at "$(clockAgo 40)" > /dev/null
check "a stop whose comment names a ticket can still be re-timed" "$(clockAgo 40) STOP|[#T-3] done" \
  "$(tail -1 "$WL_LOG" | awk -F'|' '{print substr($1,12,5) " " $3 "|" $4}')"
"$WL" acme --no-ticket "[#T-3] carried over" > /dev/null
check "--no-ticket drops the ticket of a carried-over comment" "ACME|carried over" "$(lastEntry)"

echo "wl-shims tests"

# --- stable entry points outside Claude's Bash tool ------------------------------------------------------
# A status line and a plain terminal do not get the plugin's bin/ on their PATH, and the plugin's folder
# changes with every update: the SessionStart hook keeps shims in ~/.claude/worklog/bin pointing at it.
shimHome="$tmp/home"
mkdir -p "$shimHome"
HOME="$shimHome" CLAUDE_PLUGIN_ROOT="${BIN%/bin}" "$BIN/wl-shims"
check "the session start writes a wl shim" "yes" "$([ -x "$shimHome/.claude/worklog/bin/wl" ] && echo yes || echo no)"
check "and a status line shim" "yes" "$([ -x "$shimHome/.claude/worklog/bin/wl-statusline" ] && echo yes || echo no)"
check "the shim runs the plugin's wl" "yes" "$(contains "$("$shimHome/.claude/worklog/bin/wl" config)" "categories:")"
before=$(ls -l "$shimHome/.claude/worklog/bin/wl")
sleep 1
HOME="$shimHome" CLAUDE_PLUGIN_ROOT="${BIN%/bin}" "$BIN/wl-shims"
check "an unchanged shim is not rewritten" "$before" "$(ls -l "$shimHome/.claude/worklog/bin/wl")"
HOME="$shimHome" CLAUDE_PLUGIN_ROOT="$tmp/elsewhere" "$BIN/wl-shims"
check "a shim to a plugin folder without the command is left alone" "$before" "$(ls -l "$shimHome/.claude/worklog/bin/wl")"
mkdir -p "$tmp/newer/bin" && cp -p "$BIN"/* "$tmp/newer/bin/"
HOME="$shimHome" CLAUDE_PLUGIN_ROOT="$tmp/newer" "$BIN/wl-shims"
check "an update points the shim at the new folder" "yes" "$(contains "$(cat "$shimHome/.claude/worklog/bin/wl")" "$tmp/newer/bin/wl")"

echo "wl-context-hook tests"

# --- the context hook must NOT stamp activity ----------------------------------------------------
# It fires before the turn runs; stamping here is what silently disabled the clip (see the
# interaction test above). It still has to deliver its context JSON.
rm -rf "$WL_ACTIVITY_DIR"
out=$(printf '{"session_id":"11112222-3333-4444-5555-666677778888"}' | "$CONTEXT_HOOK")
check "a user prompt does NOT stamp activity" "no" \
  "$([ -e "$WL_ACTIVITY_DIR/11112222" ] && echo yes || echo no)"
check "the context hook still emits its context" "yes" "$(contains "$out" "additionalContext")"

echo "wl-activity-hook tests"

# --- the hook stamps the session from the payload ----------------------------------------------
# WL_SESSION is unset here on purpose: the payload path is what runs in production.
rm -rf "$WL_ACTIVITY_DIR"
printf '{"session_id":"abcdef12-3456-7890-abcd-ef1234567890","tool_name":"Bash"}' | \
  env -u WL_SESSION -u CLAUDE_CODE_SESSION_ID -u ANTIGRAVITY_CONVERSATION_ID "$HOOK"
check "hook writes the session file" "yes" "$([ -r "$WL_ACTIVITY_DIR/abcdef12" ] && echo yes || echo no)"
check "hook writes epoch|iso" "yes" \
  "$(grep -qE '^[0-9]+\|[0-9]{4}-[0-9]{2}-[0-9]{2}T' "$WL_ACTIVITY_DIR/abcdef12" && echo yes || echo no)"
check "hook leaves no temp file behind" "" "$(find "$WL_ACTIVITY_DIR" -name '.*' -type f | head -1)"

# --- whitespace in the payload must not corrupt the tag ----------------------------------------
rm -rf "$WL_ACTIVITY_DIR"
printf '{ "session_id" : "beef1234-0000-0000-0000-000000000000" }' | \
  env -u WL_SESSION -u CLAUDE_CODE_SESSION_ID -u ANTIGRAVITY_CONVERSATION_ID "$HOOK"
check "hook survives whitespace around the key" "yes" \
  "$([ -r "$WL_ACTIVITY_DIR/beef1234" ] && echo yes || echo no)"

# --- the jq fallback must produce the same tag as the fast path ---------------------------------
# An escaped character is what the parameter-expansion path cannot resolve on its own.
rm -rf "$WL_ACTIVITY_DIR"
printf '{"other":"a\\"b","session_id":"0badf00d-1111"}' | \
  env -u WL_SESSION -u CLAUDE_CODE_SESSION_ID -u ANTIGRAVITY_CONVERSATION_ID "$HOOK"
check "hook falls back to jq for awkward payloads" "yes" \
  "$([ -r "$WL_ACTIVITY_DIR/0badf00d" ] && echo yes || echo no)"

# --- the env var wins and needs no payload ------------------------------------------------------
rm -rf "$WL_ACTIVITY_DIR"
env -u WL_SESSION CLAUDE_CODE_SESSION_ID=cafebabe-1111 "$HOOK" < /dev/null
check "hook prefers CLAUDE_CODE_SESSION_ID" "yes" \
  "$([ -r "$WL_ACTIVITY_DIR/cafebabe" ] && echo yes || echo no)"

# --- wl and the hook must agree on the tag -------------------------------------------------------
# A disagreement would not look broken: wl would just report "no activity data" forever.
# The interval is opened first, then the stamp is written 30 min later — reset() clears the
# activity dir, so stamping before it would be wiped.
reset 120 feedface
mkdir -p "$WL_ACTIVITY_DIR"
stampEpoch=$(( $(date +%s) - 1800 ))
printf '{"session_id":"feedface-2222-3333-4444-555566667777"}' | \
  env -u WL_SESSION -u CLAUDE_CODE_SESSION_ID -u ANTIGRAVITY_CONVERSATION_ID "$HOOK"
printf '%s|%s\n' "$stampEpoch" "$(date -r "$stampEpoch" +%FT%T%z 2>/dev/null || date -d "@$stampEpoch" +%FT%T%z)" \
  > "$WL_ACTIVITY_DIR/feedface"
check "hook and wl derive the same tag" "yes" \
  "$(contains "$(WL_SESSION=feedface "$WL" stop)" "last activity")"

# --- a hook must never break the tool call it follows -------------------------------------------
printf 'not json at all' | CLAUDE_CODE_SESSION_ID= "$HOOK" > /dev/null 2>&1
check "hook exits 0 on garbage input" "0" "$?"
WL_ACTIVITY_DIR=/proc/nonexistent/nope "$HOOK" < /dev/null > /dev/null 2>&1
check "hook exits 0 when the directory is unwritable" "0" "$?"

# --- push / test against a stubbed curl ------------------------------------------------------------
# The stub records the URL and the payload it was called with and answers with WL_TEST_STATUS /
# WL_TEST_BODY (default: a clean, empty import) in the shape `curl -w '\n%{http_code}'` produces.
mkdir -p "$tmp/stubbin"
cat > "$tmp/stubbin/curl" <<'STUB'
#!/usr/bin/env bash
cat > "$WL_TEST_CURL_DIR/payload"
for arg in "$@"; do last="$arg"; done
printf '%s' "$last" > "$WL_TEST_CURL_DIR/url"
printf '%s\n' "$@" > "$WL_TEST_CURL_DIR/args"
if [ -n "${WL_TEST_CURL_RC:-}" ]; then
  # an unreachable host: curl prints its error and the "000" of -w, and fails
  echo "curl: (7) Failed to connect" >&2
  printf '\n000'
  exit "$WL_TEST_CURL_RC"
fi
clean='{"created":0,"updated":0,"alreadyPresent":0,"skipped":[]}'
printf '%s\n%s' "${WL_TEST_BODY-$clean}" "${WL_TEST_STATUS:-200}"
STUB
chmod +x "$tmp/stubbin/curl"
printf 'export ZOONES_URL=https://own.example/\nexport ZOONES_API_TOKEN=test-token\n' > "$tmp/wl.env"
chmod 600 "$tmp/wl.env"

# Runs `wl <subcommand>` against the stub with the test config only — nothing from the caller's
# shell or ~/.wow leaks in. Prints the output; the exit code lands in $tmp/rc.
remote() {
  rm -f "$tmp/payload" "$tmp/url" "$tmp/args"
  env -u ZOONES_URL -u ZOONES_API_TOKEN -u ZOONES_ACTIVITY_TYPE \
      PATH="$tmp/stubbin:$PATH" WL_ENV_FILE="$tmp/wl.env" WL_TEST_CURL_DIR="$tmp" \
      "$WL" "$@" 2>&1
  echo "$?" > "$tmp/rc"
}

# What /worktime hands to `wl push`: one interval with a category, one with an explicit split.
cat > "$tmp/intervals.json" <<'JSON'
[
  {"start": "2026-10-01T08:00:00", "end": "2026-10-01T10:00:00", "category": "ACME", "comment": "synthesised entry", "source": "worktime"},
  {"start": "2026-10-01T10:00:00", "end": "2026-10-01T11:00:00", "shares": {"ACME": 60, "OWN": 40}, "comment": "split entry", "source": "worktime"}
]
JSON

# "https://host/" is how a URL gets copied out of a browser; joined naively it becomes "//ng_api/…",
# which the server answers with 400 — so the push failed on configuration that looks right.
reset
out=$(remote push "$tmp/intervals.json")
check "push strips a trailing slash from ZOONES_URL" \
  "https://own.example/ng_api/workTimeManager/entries/commands/importIntervals?activityTypeId=DEVELOPMENT" \
  "$(cat "$tmp/url" 2>/dev/null)"
check "and names the normalised target" "yes" "$(contains "$out" "pushing to https://own.example as")"
check "push sends the intervals file as is" "$(cat "$tmp/intervals.json")" "$(cat "$tmp/payload" 2>/dev/null)"
check "push reports the import counts" "yes" "$(contains "$out" "0 imported, 0 updated, 0 already there, 0 need review")"

# The raw log is never sent: it records moments, and "until the next line" is how overnight hours
# got invented. Without a synthesised file there is nothing to push — and no request at all.
reset
out=$(remote push)
check "push without a file is refused" "2" "$(cat "$tmp/rc")"
check "and points at /worktime" "yes" "$(contains "$out" "/worktime")"
check "and sends nothing" "no" "$([ -e "$tmp/url" ] && echo yes || echo no)"

printf '{"start": "not a list"}' > "$tmp/not-a-list.json"
out=$(remote push "$tmp/not-a-list.json")
check "a file that is not a JSON list is refused before any request" "no" "$([ -e "$tmp/url" ] && echo yes || echo no)"
check "and named" "yes" "$(contains "$out" "not-a-list.json is not a JSON list")"

out=$(remote push "$tmp/no-such-file.json")
check "a missing file is named" "yes" "$(contains "$out" "cannot read")"
check "and refused" "2" "$(cat "$tmp/rc")"

# `test` goes through the very same request with an empty list: proves URL, token scope and
# activity type without booking anything.
reset
out=$(remote test)
check "test sends an empty list" "[]" "$(cat "$tmp/payload" 2>/dev/null)"
check "test hits the import endpoint" "yes" \
  "$(contains "$(cat "$tmp/url" 2>/dev/null)" "/ng_api/workTimeManager/entries/commands/importIntervals?")"
check "test reports success" "yes" "$(contains "$out" "connection OK")"
check "test exits 0 on success" "0" "$(cat "$tmp/rc")"

: > "$WL_LOG"
remote test > /dev/null
check "test also runs with an empty log" "[]" "$(cat "$tmp/payload" 2>/dev/null)"

# A refused token used to surface as "unexpected answer from Zoones:" with nothing after it.
out=$(WL_TEST_STATUS=401 WL_TEST_BODY= remote test)
check "a refused token is named as such" "yes" "$(contains "$out" "token refused")"
check "and points at the scope" "yes" "$(contains "$out" "TIME_TRACKING")"
check "and fails" "1" "$(cat "$tmp/rc")"

reset
out=$(WL_TEST_STATUS=401 WL_TEST_BODY= remote push "$tmp/intervals.json")
check "push names a refused token too" "yes" "$(contains "$out" "token refused")"

out=$(WL_TEST_STATUS=400 WL_TEST_BODY='{"message":"bad things"}' remote test)
check "a server error carries status and message" "yes" "$(contains "$out" "(HTTP 400): bad things")"
check "and fails" "1" "$(cat "$tmp/rc")"

# The status is split off at the LAST newline — a pretty-printed body must stay whole.
out=$(WL_TEST_STATUS=400 WL_TEST_BODY=$'{\n  "message" : "bad things"\n}' remote test)
check "a multi-line body is parsed whole" "yes" "$(contains "$out" "(HTTP 400): bad things")"

# An unreachable host is the most likely thing `test` is run to find.
out=$(WL_TEST_CURL_RC=7 remote test)
check "an unreachable host is named" "yes" "$(contains "$out" "cannot reach https://own.example")"
check "and fails with 1, not curl's code" "1" "$(cat "$tmp/rc")"

# --- booked: what Zoones already has, hand entries included -----------------------------------------
# /worktime reads this before it proposes intervals, so a manual entry is left alone instead of
# coming back as a clash after the push.
booked='[
 {"workStart":"2026-10-05T08:00:00","workEnd":"2026-10-05T10:30:00","comment":"call with ACME","billed":true,"inactive":false,
  "shares":[{"scope":{"scopeId":"ACME"},"share":null}]},
 {"workStart":"2026-10-05T06:30:00","workEnd":"2026-10-05T08:00:00","comment":"cutover","externalId":"wl:2026-10-05T06:30:worktime",
  "billed":false,"inactive":false,"shares":[{"scope":{"scopeId":"ACME"},"share":50},{"scope":{"scopeId":"OWN"},"share":50}]},
 {"workStart":"2026-10-05T11:00:00","workEnd":"2026-10-05T12:00:00","comment":"typo entry","billed":false,"inactive":true,"shares":[]},
 {"workStart":"2026-10-06T09:00:00","workEnd":"2026-10-06T10:00:00","comment":"code review","externalId":"wl:2026-10-06T09:00:worktime",
  "activityType":{"activityTypeId":"CONS"},"billed":false,"inactive":false,"shares":[{"scope":{"scopeId":"ACME"},"share":null}]}
]'
out=$(WL_TEST_BODY="$booked" remote booked 2026-10-05 2026-10-06)
check "booked reads the entries endpoint" "https://own.example/ng_api/workTimeManager/entries" "$(cat "$tmp/url" 2>/dev/null)"
check "as a GET" "yes" "$(contains "$(cat "$tmp/args" 2>/dev/null)" "-G")"
check "from the first day's start" "yes" "$(contains "$(cat "$tmp/args" 2>/dev/null)" "from=2026-10-05T00:00:00")"
# the upper bound is exclusive on the server: midnight after the last day, not 23:59:59
check "to midnight after the last day" "yes" "$(contains "$(cat "$tmp/args" 2>/dev/null)" "to=2026-10-07T00:00:00")"
check "sends no body" "" "$(cat "$tmp/payload" 2>/dev/null)"
check "lists entries in start order" "yes" "$(contains "$(printf '%s' "$out" | sed -n 2p)" "06:30-08:00")"
check "names a hand entry as manual" "yes" "$(contains "$out" "call with ACME  [manual, billed]")"
check "names a pushed one as wl, with its split" "yes" "$(contains "$out" "ACME=50,OWN=50")"
check "and marks it" "yes" "$(contains "$out" "cutover  [wl]")"
check "shows a struck-out entry as such" "yes" "$(contains "$out" "[manual, struck out]")"
check "names the activity type it was booked as" "yes" "$(contains "$out" "code review  [wl, CONS]")"
check "but does not count it" "yes" "$(contains "$out" "5.00h booked")"
check "booked exits 0" "0" "$(cat "$tmp/rc")"

# a timer started in Zoones has no end yet — it claims everything after it, so it has to say so
running='[
 {"workStart":"2026-10-05T13:00:00","workEnd":null,"comment":"timer","billed":false,"inactive":false,
  "shares":[{"scope":{"scopeId":"ACME"},"share":null}]}
]'
out=$(WL_TEST_BODY="$running" remote booked 2026-10-05)
check "marks a running entry" "yes" "$(contains "$out" "timer  [manual, running]")"

out=$(remote booked)
check "booked defaults to today" "yes" "$(contains "$(cat "$tmp/args" 2>/dev/null)" "from=$(date +%F)T00:00:00")"

out=$(WL_TEST_BODY='[]' remote booked 2026-10-05)
check "an empty period says so" "yes" "$(contains "$out" "nothing booked")"
check "a single day is from and to" "yes" "$(contains "$(cat "$tmp/args" 2>/dev/null)" "to=2026-10-06T00:00:00")"
out=$(WL_TEST_BODY='[]' remote booked 2026-10-31)
check "the day after crosses the month" "yes" "$(contains "$(cat "$tmp/args" 2>/dev/null)" "to=2026-11-01T00:00:00")"

for bad in "5.10." "2026-13-45" "2026-10-06 2026-10-05"; do
  # shellcheck disable=SC2086 # the reversed range is two words on purpose
  out=$(remote booked $bad)
  check "booked refuses '$bad'" "2" "$(cat "$tmp/rc")"
  check "  before any request" "no" "$([ -e "$tmp/url" ] && echo yes || echo no)"
done

out=$(WL_TEST_STATUS=500 WL_TEST_BODY='"oops"' remote booked 2026-10-05)
check "a non-object error body is reported, not a stack trace" "yes" "$(contains "$out" "reading entries failed (HTTP 500)")"

out=$(WL_TEST_STATUS=401 WL_TEST_BODY= remote booked 2026-10-05)
check "booked names a refused token" "yes" "$(contains "$out" "token refused")"

# --- tickets: what a log line or an interval may name ------------------------------------------------
# A status or company the answer repeats comes back as its bare "@id" (@JsonIdentityInfo).
tickets='[
 {"ticketId":"T-202612AB34","subject":"Labels are\n printed \u001b[31mtwice","internal":false,
  "status":{"@id":"s1","name":"In progress"},"companyParty":{"@id":"p1","name":"Acme Corp"}},
 {"ticketId":"T-202612CD56","subject":"Order export","internal":false,"status":"s1","companyParty":"p1"},
 {"ticketId":"T-202612EF78","subject":"Clean up","internal":true,"status":{"@id":"s2","name":"New"},"companyParty":null}
]'
out=$(WL_TEST_BODY="$tickets" remote tickets)
check "tickets reads the ticket list" "https://own.example/ng_api/workTimeManager/tickets" "$(cat "$tmp/url" 2>/dev/null)"
check "  as a GET" "no" "$(grep -q -e '^-X$' -e '^--data' "$tmp/args" && echo yes || echo no)"
check "  one line each, a subject without line breaks and escapes" \
  "T-202612AB34 Acme Corp In progress Labels are printed [31mtwice" "$(printf '%s\n' "$out" | sed -n 2p | tr -s ' ')"
check "  a repeated status and company are resolved" \
  "T-202612CD56 Acme Corp In progress Order export" "$(printf '%s\n' "$out" | sed -n 3p | tr -s ' ')"
check "  an internal one says so" "T-202612EF78 - New Clean up [internal]" "$(printf '%s\n' "$out" | sed -n 4p | tr -s ' ')"
check "  and counts them" "yes" "$(contains "$out" "3 open tickets")"
check "tickets exits 0" "0" "$(cat "$tmp/rc")"
out=$(WL_TEST_BODY='[]' remote tickets)
check "no ticket says so" "yes" "$(contains "$out" "no open tickets")"
out=$(WL_TEST_STATUS=403 WL_TEST_BODY= remote tickets)
check "a refusal may mean an instance without a ticket list" "yes" "$(contains "$out" "offers no ticket list")"
check "  and fails" "1" "$(cat "$tmp/rc")"

onTicket='[
 {"workStart":"2026-10-05T08:00:00","workEnd":"2026-10-05T09:00:00","comment":"export","billed":false,"inactive":false,
  "ticket":{"@id":"t1","ticketId":"T-202612AB34"},"shares":[{"scope":{"scopeId":"ACME"},"share":null}]},
 {"workStart":"2026-10-05T09:00:00","workEnd":"2026-10-05T10:00:00","comment":null,"billed":false,"inactive":false,
  "ticket":"t1","shares":[{"scope":{"scopeId":"ACME"},"share":null}]}
]'
out=$(WL_TEST_BODY="$onTicket" remote booked 2026-10-05)
check "booked shows an entry's ticket like the log does" "yes" "$(contains "$out" "[#T-202612AB34] export  [manual]")"
check "  also without a text" "yes" "$(contains "$out" "[#T-202612AB34]  [manual]")"

printf '[{"start":"2026-10-01T08:00:00","end":"2026-10-01T09:00:00","category":"ACME","comment":"[#T-1] export","source":"worktime"}]' \
  > "$tmp/marked.json"
out=$(remote push "$tmp/marked.json")
check "push refuses a ticket mark in the invoice text" "2" "$(cat "$tmp/rc")"
check "  before any request" "no" "$([ -e "$tmp/url" ] && echo yes || echo no)"
check "  and names ticketId" "yes" "$(contains "$out" "ticketId")"

# ---------------------------------------------------------------------------
# VPN sessions from Drawbridge's worktime log (section 9 of gather-worktime.sh)
# ---------------------------------------------------------------------------
echo
echo "── VPN sessions ──"
vpnDir="$tmp/drawbridge"
mkdir -p "$vpnDir"
vpnConfig="$tmp/vpn-config.json"
cat > "$vpnConfig" <<JSON
{ "vpn": { "logDir": "$vpnDir",
           "profiles": { "6a1f0d2c-1111-4c3b-8e2a-00000000000b": "beta", "contoso*": "ACME" } } }
JSON
C='"vpn":{"id":"6a1f0d2c-1111-4c3b-8e2a-000000000001","name":"Contoso","group":null}'
N='"vpn":{"id":"6a1f0d2c-1111-4c3b-8e2a-00000000000b","name":"Northwind","group":null}'
P='"vpn":{"id":"6a1f0d2c-1111-4c3b-8e2a-00000000000c","name":"Private","group":null}'
H='"v":1,"kind":"vpn","device":"Work MacBook"'
# October: a session that starts before midnight on the 31st and ends in November's file
cat > "$vpnDir/worktime-2026-10.jsonl" <<JSONL
{$H,"ts":"2026-10-31T22:30:00+01:00","event":"start","session":"s-month",$P,"protocol":"ssl","start":"2026-10-31T22:30:00+01:00","end":null,"reason":null}
JSONL
cat > "$vpnDir/worktime-2026-11.jsonl" <<JSONL
{$H,"ts":"2026-11-01T00:30:00+01:00","event":"end","session":"s-month",$P,"protocol":"ssl","start":"2026-10-31T22:30:00+01:00","end":"2026-11-01T00:30:00+01:00","outcome":"connected","endReason":"user","endEstimated":false,"active":[["2026-10-31T22:30:00+01:00","2026-11-01T00:30:00+01:00"]],"present":[["2026-10-31T22:30:00+01:00","2026-10-31T23:15:00+01:00"],["2026-11-01T00:00:00+01:00","2026-11-01T00:20:00+01:00"]],"sleep":[],"unobserved":[],"reason":null}
{$H,"ts":"2026-11-23T08:02:11+01:00","event":"start","session":"s-day",$C,"protocol":"ikev2","start":"2026-11-23T08:02:11+01:00","end":null,"reason":"Ticket 4711 – mail migration"}
{"v":1,"kind":"connection","device":"Work MacBook","ts":"2026-11-23T08:20:40+01:00","event":"launch","session":"c-1","connection":{"id":"x","name":"Mail server SSH","type":"ssh"},"vpnSession":"s-day"}
{$H,"ts":"2026-11-23T09:00:00+01:00","event":"checkpoint","session":"s-day",$C,"from":"2026-11-23T08:02:11+01:00","to":"2026-11-23T09:00:00+01:00","active":[["2026-11-23T08:03:00+01:00","2026-11-23T09:00:00+01:00"]],"present":[["2026-11-23T08:02:00+01:00","2026-11-23T09:00:00+01:00"]],"sleep":[],"unobserved":[]}
{$H,"ts":"2026-11-23T10:15:03+01:00","event":"reason","session":"s-day",$C,"reason":"Firewall review"}
{$H,"ts":"2026-11-23T12:41:57+01:00","event":"end","session":"s-day",$C,"protocol":"ikev2","start":"2026-11-23T08:02:11+01:00","end":"2026-11-23T12:41:57+01:00","outcome":"connected","endReason":"user","endEstimated":false,"active":[["2026-11-23T08:03:00+01:00","2026-11-23T10:48:00+01:00"],["2026-11-23T11:52:00+01:00","2026-11-23T12:41:00+01:00"]],"present":[["2026-11-23T08:02:00+01:00","2026-11-23T10:51:00+01:00"],["2026-11-23T11:50:00+01:00","2026-11-23T12:42:00+01:00"]],"sleep":[],"unobserved":[],"reason":"Firewall review"}
{$H,"ts":"2026-11-24T08:00:40+01:00","event":"end","session":"s-fail",$C,"protocol":"ikev2","start":"2026-11-24T08:00:00+01:00","end":"2026-11-24T08:00:40+01:00","outcome":"failed","endReason":"error","endEstimated":false,"active":[],"present":[["2026-11-24T08:00:00+01:00","2026-11-24T08:01:00+01:00"]],"sleep":[],"unobserved":[],"reason":null}
{$H,"ts":"2026-11-24T09:10:00+01:00","event":"start","session":"s-open",$N,"protocol":"openvpn","start":"2026-11-24T09:10:00+01:00","end":null,"reason":"Rollout"}
{$H,"ts":"2026-11-24T10:00:00+01:00","event":"checkpoint","session":"s-open",$N,"from":"2026-11-24T09:10:00+01:00","to":"2026-11-24T10:00:00+01:00","active":[["2026-11-24T09:11:00+01:00","2026-11-24T10:00:00+01:00"]],"present":[["2026-11-24T09:10:00+01:00","2026-11-24T09:40:00+01:00"]],"sleep":[],"unobserved":[]}
{$H,"ts":"2026-11-24T11:00:00+01:00","event":"checkpoint","session":"s-open",$N,"from":"2026-11-24T10:00:00+01:00","to":"2026-11-24T11:00:00+01:00","active":[["2026-11-24T10:00:00+01:00","2026-11-24T10:30:00+01:00"]],"present":[],"sleep":[],"unobserved":[["2026-11-24T10:00:00+01:00","2026-11-24T11:00:00+01:00"]]}
{$H,"ts":"2026-11-26T14:10:00+01:00","event":"end","session":"s-rdp",$C,"protocol":"ikev2","start":"2026-11-26T14:00:00+01:00","end":"2026-11-26T14:10:00+01:00","outcome":"connected","endReason":"user","endEstimated":false,"active":[["2026-11-26T14:00:00+01:00","2026-11-26T14:02:00+01:00"]],"present":[["2026-11-26T14:00:00+01:00","2026-11-26T14:10:00+01:00"]],"sleep":[],"unobserved":[],"reason":"Deploy"}
{"v":1,"kind":"connection","device":"Work MacBook","ts":"2026-11-26T14:08:00+01:00","event":"end","session":"c-rdp","connection":{"id":"y","name":"Terminal server","type":"rdp"},"vpnSession":"s-rdp","start":"2026-11-26T14:01:00+01:00","end":"2026-11-26T14:08:00+01:00","endReason":"closed"}
{"v":1,"kind":"connection","device":"Work MacBook","ts":"2026-11-27T09:20:00+01:00","event":"end","session":"c-late","connection":{"id":"y","name":"Terminal server","type":"rdp"},"vpnSession":"s-nocp","start":"2026-11-27T09:05:00+01:00","end":"2026-11-27T09:20:00+01:00","endReason":"closed"}
{$H,"ts":"2026-11-27T09:00:00+01:00","event":"start","session":"s-nocp",$C,"protocol":"ikev2","start":"2026-11-27T09:00:00+01:00","end":null,"reason":"Deploy"}
{$H,"ts":"2026-11-28T10:00:00+01:00","event":"start","session":"s-fix",$C,"protocol":"ikev2","start":"2026-11-28T10:00:00+01:00","end":null,"reason":"First wrong"}
{$H,"ts":"2026-11-28T10:20:00+01:00","event":"reason","session":"s-fix",$C,"since":"2026-11-28T10:00:00+01:00","reason":"First fixed"}
{$H,"ts":"2026-11-28T10:30:00+01:00","event":"reason","session":"s-fix",$C,"since":"2026-11-28T10:30:00+01:00","reason":"Second wrong"}
{$H,"ts":"2026-11-28T10:45:00+01:00","event":"reason","session":"s-fix",$C,"since":"2026-11-28T10:30:00+01:00","reason":"Second fixed"}
{$H,"ts":"2026-11-28T11:00:00+01:00","event":"end","session":"s-fix",$C,"protocol":"ikev2","start":"2026-11-28T10:00:00+01:00","end":"2026-11-28T11:00:00+01:00","outcome":"connected","endReason":"extension-update","endEstimated":false,"active":[["2026-11-28T10:00:00+01:00","2026-11-28T11:00:00+01:00"]],"present":[["2026-11-28T10:00:00+01:00","2026-11-28T11:00:00+01:00"]],"sleep":[],"unobserved":[],"reason":"Second fixed"}
{"v":2,"kind":"vpn","device":"Work MacBook","ts":"2026-11-24T12:00:00+01:00","event":"start","session":"s-future",$C,"start":"2026-11-24T12:00:00+01:00"}
{$H,"ts":"2026-11-24T12:00:00+01:00","event":"something-new","session":"s-open"}
{$H,"ts":"2026-11-24T12:30:00+01:00","event":"end","session":"s-cut
JSONL
vpn() { TZ=Europe/Vienna WL_CONFIG="$vpnConfig" python3 "$BIN/_wl_vpn_sessions.py" "$@" 2>&1; }

out=$(vpn 2026-11-23 2026-11-23)
check "maps a VPN by name glob, case-insensitive" "yes" "$(contains "$out" "Contoso [ACME] ikev2 08:02–12:42  (end: user)")"
check "splits the session at the reason change" "yes" "$(contains "$out" "08:02–10:15  work 132m = 08:03–10:15 · active 132m · present 133m · \"Ticket 4711 – mail migration\"")"
check "work is active AND present — the lunch break drops out" "yes" "$(contains "$out" "10:15–12:42  work  82m = 10:15–10:48, 11:52–12:41")"
check "the end's intervals win over the checkpoints" "yes" "$(contains "$out" "Σ work: ACME 214m")"
check "lists a launch under its VPN" "yes" "$(contains "$out" "ssh \"Mail server SSH\" 08:20")"

out=$(vpn 2026-10-31 2026-11-01)
check "a session over midnight is clipped to its first day" "yes" "$(contains "$out" "Private [?] ssl 22:30–00:00")"
check "  with that day's work" "yes" "$(contains "$out" "22:30–00:00  work  45m = 22:30–23:15")"
check "and continues on the next, from the next month's file" "yes" "$(contains "$out" "Private [?] ssl 00:00–00:30  (since 2026-10-31 22:30; end: user)")"
check "  with that day's work" "yes" "$(contains "$out" "00:00–00:30  work  20m = 00:00–00:20")"
check "an unmapped VPN shows as ?" "yes" "$(contains "$out" "Σ work: ? 20m")"

out=$(vpn 2026-11-24 2026-11-25)
check "maps a VPN by id over any glob" "yes" "$(contains "$out" "Northwind [BETA] openvpn 09:10–11:00")"
check "an open session has activity data up to its last checkpoint" "yes" "$(contains "$out" "OPEN — no end yet; activity data up to 2026-11-24 11:00 (last checkpoint)")"
check "  from the checkpoints' intervals" "yes" "$(contains "$out" "work  29m = 09:11–09:40")"
check "active while the app did not run is shown apart" "yes" "$(contains "$out" "app not running, active 30m = 10:00–10:30 (presence unknown)")"
check "a failed attempt says so" "yes" "$(contains "$out" "failed, never connected; end: error")"
check "skips lines of a newer format version" "0" "$(printf '%s\n' "$out" | grep -c '12:00–')"
check "survives a cut-off last line" "yes" "$(contains "$out" "Σ work: BETA 29m")"
check "a day without sessions says so" "yes" "$(contains "$out" "(no VPN sessions)")"

out=$(vpn 2026-11-26 2026-11-27)
check "an open remote desktop counts as work while someone is there" "yes" "$(contains "$out" "14:00–14:10  work   8m = 14:00–14:08 · active 2m · present 10m · connections open 7m")"
check "an open session without checkpoint runs to its last sign of life" "yes" "$(contains "$out" "Contoso [ACME] ikev2 09:00–09:20")"
check "  and says there is no activity data yet" "yes" "$(contains "$out" "activity data none yet (first checkpoint at the next full hour); last sign of life 2026-11-27 09:20")"

out=$(vpn 2026-11-28 2026-11-28)
check "a corrected reason replaces the start's" "yes" "$(contains "$out" "10:00–10:30  work  30m = 10:00–10:30 · active 30m · present 30m · \"First fixed\"")"
check "a new reason starts a stretch, its correction replaces it there" "yes" "$(contains "$out" "10:30–11:00  work  30m = 10:30–11:00 · active 30m · present 30m · \"Second fixed\"")"
check "no corrected-away reason is left" "0" "$(printf '%s\n' "$out" | grep -c 'wrong')"

out=$(TZ=Europe/Vienna WL_CONFIG="$tmp/none.json" python3 "$BIN/_wl_vpn_sessions.py" 2026-11-24 2026-11-24 2>&1)
check "without a configuration it reads Drawbridge's own folder" "yes" "$(contains "$out" "Library/Application Support/Drawbridge/Worktime")"
check "  and asks for the profile mapping" "yes" "$(contains "$out" "map VPN names to categories")"

# ---------------------------------------------------------------------------
# Antigravity CLI (agy) dual-support: env var, camelCase hook payloads, protojson stdout
# ---------------------------------------------------------------------------
echo
echo "── Antigravity CLI support ──"
reset 120 agy12345

# wl derives the 8-char session tag from ANTIGRAVITY_CONVERSATION_ID when Claude's var is absent
env -u WL_SESSION -u CLAUDE_CODE_SESSION_ID ANTIGRAVITY_CONVERSATION_ID=agy12345-6789-0000 "$WL" acme "agy work" > /dev/null
check "wl tags entries from ANTIGRAVITY_CONVERSATION_ID" "ACME|agy work" \
  "$(awk -F'|' '$2=="agy12345" {l=$3"|"$4} END {print l}' "$WL_LOG")"

# wl-statusline accepts .conversation_id (and .conversationId) in addition to .session_id
agyStatus=$(printf '{"conversation_id":"agy12345-6789-0000"}' | "$BIN/wl-statusline" | sed $'s/\033\\[[0-9;]*m//g')
check "wl-statusline reads .conversation_id" "yes" "$(contains "$agyStatus" "ACME — agy work")"

# wl-context-hook emits Antigravity's PreInvocation injectSteps on invocationNum == 0 (or omitted),
# and {} on follow-up model calls inside the same turn (invocationNum > 0)
rm -rf "$WL_ACTIVITY_DIR"
agyCtx0=$(printf '{"conversationId":"agy12345-6789-0000","hookEventName":"PreInvocation","invocationNum":0}' | \
  env -u WL_SESSION -u CLAUDE_CODE_SESSION_ID -u ANTIGRAVITY_CONVERSATION_ID "$CONTEXT_HOOK")
check "context hook emits injectSteps for Antigravity invocationNum 0" "yes" \
  "$(printf '%s' "$agyCtx0" | jq -e '.injectSteps[0].systemMessage.systemMessage | contains("ACME")' >/dev/null 2>&1 && echo yes || echo no)"
check "context hook on Antigravity does NOT stamp activity" "no" \
  "$([ -e "$WL_ACTIVITY_DIR/agy12345" ] && echo yes || echo no)"

agyCtxOmitted=$(printf '{"conversationId":"agy12345-6789-0000","hookEventName":"PreInvocation"}' | \
  env -u WL_SESSION -u CLAUDE_CODE_SESSION_ID -u ANTIGRAVITY_CONVERSATION_ID "$CONTEXT_HOOK")
check "context hook treats omitted invocationNum as 0 (protojson default)" "yes" \
  "$(printf '%s' "$agyCtxOmitted" | jq -e '.injectSteps[0].systemMessage.systemMessage | contains("ACME")' >/dev/null 2>&1 && echo yes || echo no)"

agyCtx1=$(printf '{"conversationId":"agy12345-6789-0000","hookEventName":"PreInvocation","invocationNum":1}' | \
  env -u WL_SESSION -u CLAUDE_CODE_SESSION_ID -u ANTIGRAVITY_CONVERSATION_ID "$CONTEXT_HOOK")
check "context hook skips follow-up model calls (invocationNum > 0)" "{}" "$agyCtx1"

# wl-activity-hook reads camelCase conversationId and emits {} for Antigravity, empty for Claude
rm -rf "$WL_ACTIVITY_DIR"
agyActOut=$(printf '{"conversationId":"agy12345-6789-0000","hookEventName":"PostToolUse"}' | \
  env -u WL_SESSION -u CLAUDE_CODE_SESSION_ID -u ANTIGRAVITY_CONVERSATION_ID "$HOOK")
check "activity hook stamps from Antigravity conversationId" "yes" \
  "$([ -r "$WL_ACTIVITY_DIR/agy12345" ] && echo yes || echo no)"
check "activity hook emits {} for Antigravity" "{}" "$agyActOut"

rm -rf "$WL_ACTIVITY_DIR"
agyEnvOut=$(env -u WL_SESSION -u CLAUDE_CODE_SESSION_ID ANTIGRAVITY_CONVERSATION_ID=deadbeef-9999 "$HOOK" < /dev/null)
check "activity hook stamps from ANTIGRAVITY_CONVERSATION_ID" "yes" \
  "$([ -r "$WL_ACTIVITY_DIR/deadbeef" ] && echo yes || echo no)"
check "activity hook emits {} for ANTIGRAVITY_CONVERSATION_ID" "{}" "$agyEnvOut"

claudeActOut=$(printf '{"session_id":"clau1234-0000"}' | env -u WL_SESSION -u CLAUDE_CODE_SESSION_ID -u ANTIGRAVITY_CONVERSATION_ID "$HOOK")
check "activity hook keeps stdout empty for Claude Code" "" "$claudeActOut"

# wl-shims honors PLUGIN_ROOT and emits {} for Antigravity
agyHome="$tmp/agy-home"
mkdir -p "$agyHome"
agyShimOut=$(HOME="$agyHome" env -u CLAUDE_PLUGIN_ROOT PLUGIN_ROOT="${BIN%/bin}" "$BIN/wl-shims" --json)
check "wl-shims honors PLUGIN_ROOT" "yes" "$([ -x "$agyHome/.claude/worklog/bin/wl" ] && echo yes || echo no)"
check "wl-shims emits {} with --json" "{}" "$agyShimOut"

# ---------------------------------------------------------------------------
# /worktime and git worktrees below a configured repo (.claude/worktrees)
# ---------------------------------------------------------------------------
echo
echo "── /worktime with git worktrees ──"
wtHome="$tmp/wt-home"
mkdir -p "$wtHome/app"
wtHome=$(cd "$wtHome" && pwd -P)
wtRepo="$wtHome/app"
git -C "$wtRepo" init -q
git -C "$wtRepo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "init"
wtConfig="$tmp/wt-config.json"
printf '{ "author": "t", "log": "%s", "repos": [{ "path": "~/app", "name": "APP" }] }\n' "$tmp/wt.log" > "$wtConfig"

# Section 7 of gather-worktime.sh: a worktree's checkout writes every source file on the day it is made.
# A day nobody books, so that the report in /tmp cannot be a real one.
mkdir -p "$wtRepo/src" "$wtRepo/.claude/worktrees/feature/src"
for wtFile in src/A.java .claude/worktrees/feature/src/A.java .claude/worktrees/feature/src/B.java; do
  touch -t 200103051200 "$wtRepo/$wtFile"
done
gather() { HOME="$wtHome" WL_CONFIG="$wtConfig" "$BIN/gather-worktime.sh" 2001-03-05 2001-03-05 2>&1; }
check "a worktree's files are not modified files of the repo" "yes" "$(contains "$(gather)" "APP: 1 source files modified")"
check "scanning the worktree itself still counts them" "yes" \
  "$(contains "$(REPO_DIR="$wtRepo/.claude/worktrees/feature" gather)" "feature: 2 source files modified")"
sed 's#~/app#~/app/#' "$wtConfig" > "$tmp/wt-slash.json"
check "a trailing slash in the configured path changes nothing" "yes" \
  "$(contains "$(HOME="$wtHome" WL_CONFIG="$tmp/wt-slash.json" "$BIN/gather-worktime.sh" 2001-03-05 2001-03-05 2>&1)" "APP: 1 source files modified")"
rm -f /tmp/worktime-2001-W10.txt

# The keystroke script of the worktime skill, run as it stands in SKILL.md.
keystrokes() {
  awk "/<<'PY'/ {on=1; next} on && /^  PY\$/ {exit} on" "$BIN/../skills/worktime/SKILL.md" | sed 's/^  //' > "$tmp/keystrokes.py"
  (cd "$1" && TZ=Europe/Vienna HOME="$wtHome" WL_CONFIG="$2" WL_LOG="$tmp/wt.log" python3 "$tmp/keystrokes.py" 2>&1)
}
typed() {  # typed <folder a session ran in> <timestamp>
  local dir
  dir="$wtHome/.claude/projects/$(printf '%s' "$1" | sed 's/[/.]/-/g')"
  mkdir -p "$dir"
  printf '{"type":"user","timestamp":"%s","message":{"content":"hi"}}\n' "$2" >> "$dir/s.jsonl"
}
typed "$wtRepo" 2026-11-02T08:00:00Z
typed "$wtRepo/.claude/worktrees/feature" 2026-11-02T09:00:00Z
typed "$wtRepo/.claude/worktrees/removed-since" 2026-11-02T10:00:00Z   # no such folder any more
typed "$wtHome/app-other" 2026-11-02T15:00:00Z                         # another project, not configured
out=$(keystrokes "$wtHome" "$wtConfig")
check "keystrokes in worktrees count for the configured repo, removed worktrees included" "yes" \
  "$(contains "$out" "2026-11-02 Mon 09:00-11:00    3 inputs")"

printf '{ "repos": [{ "path": "~/app" }, { "path": "~/app/.claude/worktrees/feature" }] }\n' > "$wtConfig"
out=$(keystrokes "$wtHome" "$wtConfig")
check "a worktree listed on its own as well is not counted twice" "yes" "$(contains "$out" "   3 inputs")"

mkdir -p "$wtRepo/.claude/worktrees/feature"
out=$(keystrokes "$wtRepo/.claude/worktrees/feature" "$tmp/none.json")
check "without a configuration the current worktree is read" "yes" "$(contains "$out" "10:00-10:00    1 inputs")"

# Only what the person typed is a keystroke: Claude Code writes its own messages with type "user" as well.
lines="$wtHome/.claude/projects/$(printf '%s' "$wtRepo" | sed 's/[/.]/-/g')/lines.jsonl"
line() {  # line <timestamp> <further fields as JSON> [content]
  printf '{"type":"user","timestamp":"%s",%s,"message":{"content":"%s"}}\n' "$1" "$2" "${3:-hi}" \
    >> "$lines"
}
human='"origin":{"kind":"human"}'
line 2026-11-03T08:00:00Z "$human,\"uuid\":\"u1\""
cp "$lines" "$(dirname "$lines")--claude-worktrees-feature/resumed.jsonl"   # a resumed session copies the lines
line 2026-11-03T09:00:00Z "$human,\"uuid\":\"u2\""
line 2026-11-03T10:00:00Z '"uuid":"u3"' '<command-name>/plugin</command-name>'  # typed, but without an origin
out=$(keystrokes "$wtHome" "$wtConfig")
check "messages with a human origin or none count, a copied one once" "yes" \
  "$(contains "$out" "2026-11-03 Tue 09:00-11:00    3 inputs")"
untyped() {  # untyped <what> <fields> [content]: such a line late in the evening changes nothing
  line 2026-11-03T20:00:00Z "$2" "${3:-hi}"
  check "$1 is not a keystroke" "yes" \
    "$(contains "$(keystrokes "$wtHome" "$wtConfig")" "2026-11-03 Tue 09:00-11:00    3 inputs")"
  sed '$d' "$lines" > "$tmp/lines.jsonl"
  cp "$tmp/lines.jsonl" "$lines"
}
untyped "a task notification" '"origin":{"kind":"task-notification"}'
untyped "a message of a subagent" '"origin":{"kind":"peer"}'
untyped "a meta line without an origin" '"isMeta":true'
untyped "the summary of a compacted conversation" '"isCompactSummary":true'
untyped "the output of a shell command" '"uuid":"o1"' '<bash-stdout>done</bash-stdout>'
untyped "the output of a slash command" '"uuid":"o2"' '<local-command-stdout>done</local-command-stdout>'

# What the person types while the agent is working is an attachment, not a "user" line; so are task notifications.
queued() {  # queued <timestamp> <source uuid> <origin kind>
  printf '{"type":"attachment","timestamp":"%s","uuid":"a-%s","attachment":{"type":"queued_command","prompt":"hi","timestamp":"%s","source_uuid":"%s","origin":{"kind":"%s"}}}\n' \
    "$1" "$RANDOM" "$1" "$2" "$3" >> "$lines"
}
queued 2026-11-04T08:00:00Z q1 human
queued 2026-11-04T08:00:00Z q1 human
queued 2026-11-04T20:00:00Z q2 task-notification
queued 2026-11-04T20:00:00Z q3 peer
printf '%s\n' '{"type":"user","timestamp":"2026-11-04T09:00:00Z","message":{"content":[{"type":"text","text":"[Image #1]"},{"type":"image"}]}}' \
  '{"type":"user","timestamp":"2026-11-04T20:00:00Z","toolUseResult":{},"message":{"content":[{"type":"text","text":"x"}]}}' >> "$lines"
line 2026-11-04T10:00:00Z '"uuid":"b1"' '<bash-input>git status</bash-input>'
printf '1\n{"type":"user","timestamp":"2026-11-04T20:00:00Z","message":{"content":"\303\n' >> "$lines"   # a stray value, a line cut off inside an umlaut
out=$(keystrokes "$wtHome" "$wtConfig")
check "queued messages, images and ! commands count; notifications, tool results and broken lines do not" "yes" \
  "$(contains "$out" "2026-11-04 Wed 09:00-11:00    3 inputs")"

echo
if [ "$fail" -eq 0 ]; then
  echo "Result: $pass passed"
  exit 0
fi
echo "Result: $pass passed, $fail FAILED"
exit 1
