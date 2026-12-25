#!/usr/bin/env bash
# Tests for session-title-hook — run directly: plugins/session-title/tests/session-title.tests.sh
#
# Runs against throwaway repositories, with a stub date on PATH so the time is fixed.
set -uo pipefail

HOOK="$(cd "$(dirname "${BASH_SOURCE[0]}")/../bin" && pwd)/session-title-hook"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/plain"
printf '#!/bin/sh\necho "12-25 07:49"\n' >"$tmp/bin/date"
chmod +x "$tmp/bin/date"
export PATH="$tmp/bin:$PATH"

git init -q -b main "$tmp/my repo"
git -C "$tmp/my repo" -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false \
  commit -q --allow-empty -m init
git -C "$tmp/my repo" worktree add -q "$tmp/feature-x" -b some/branch
mkdir "$tmp/feature-x/sub"

pass=0
fail=0
check() {
  if [ "$2" = "$3" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$1" "$2" "$3"
  fi
}
hook() { # cwd, current title, event, source
  jq -n --arg c "$1" --arg t "${2:-}" --arg e "${3:-UserPromptSubmit}" --arg s "${4:-}" \
    '{cwd: $c, hook_event_name: $e} + (if $t == "" then {} else {session_title: $t} end)
     + (if $s == "" then {} else {source: $s} end)' | "$HOOK"
}
title() { hook "$@" | jq -r '.hookSpecificOutput.sessionTitle'; }

check "worktree" "feature-x · 12-25 07:49" "$(title "$tmp/feature-x")"
check "worktree subdirectory" "feature-x · 12-25 07:49" "$(title "$tmp/feature-x/sub")"
check "checkout: repo and branch" "my repo main · 12-25 07:49" "$(title "$tmp/my repo")"
check "event is echoed" "SessionStart" \
  "$(hook "$tmp/feature-x" "" SessionStart startup | jq -r .hookSpecificOutput.hookEventName)"

check "same place keeps its time" "" "$(hook "$tmp/feature-x" "feature-x · 12-24 18:00")"
check "resume keeps its time" "" "$(hook "$tmp/feature-x" "feature-x · 12-24 18:00" SessionStart resume)"
check "fork gets its own time" "feature-x · 12-25 07:49" \
  "$(title "$tmp/feature-x" "feature-x · 12-24 18:00" SessionStart fork)"
check "moved into a worktree" "feature-x · 12-25 07:49" "$(title "$tmp/feature-x" "my repo main · 12-24 18:00")"
check "user's own name stays" "" "$(hook "$tmp/feature-x" "billing fix")"
check "user's own name stays on fork" "" "$(hook "$tmp/feature-x" "billing fix" SessionStart fork)"

git -C "$tmp/my repo" switch -q -c next
check "branch switched" "my repo next · 12-25 07:49" "$(title "$tmp/my repo" "my repo main · 12-24 18:00")"
git -C "$tmp/my repo" switch -q --detach
sha=$(git -C "$tmp/my repo" rev-parse --short HEAD)
check "detached HEAD" "my repo $sha · 12-25 07:49" "$(title "$tmp/my repo")"

check "no repository: silent" "" "$(hook "$tmp/plain")"
hook "$tmp/plain" >/dev/null
check "no repository: exit 0" 0 $?
echo garbage | "$HOOK" >/dev/null 2>&1
check "garbage input: exit 0" 0 $?

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
