#!/usr/bin/env bash
# Tests for ask-agy — run directly: plugins/ask-agy/tests/ask-agy.tests.sh
#
# A stub agy on PATH replays stream-json and records its arguments, so no real agy runs and no
# quota is spent. The focus: agy is always called read-only (plan mode, headless, never with
# --dangerously-skip-permissions), the conversation carries over per project, and a denied or
# missing result is reported instead of passed off as an answer.
set -uo pipefail

ASK="$(cd "$(dirname "${BASH_SOURCE[0]}")/../bin" && pwd)/ask-agy"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export ASK_AGY_STATE="$tmp/state"
unset ASK_AGY_TIMEOUT
mkdir -p "$tmp/bin" "$tmp/proj" "$tmp/other"

# Stub: writes its arguments to $tmp/args (one per line) and prints $tmp/reply; when resuming a
# conversation and $tmp/reply-resume exists, prints that instead. Every call is counted in $tmp/calls.
# With $tmp/hold present it stops after the first 3 lines until that file is gone.
cat >"$tmp/bin/agy" <<STUB
#!/usr/bin/env bash
printf '%s\n' "\$@" > "$tmp/args"
echo x >> "$tmp/calls"
if printf '%s\n' "\$@" | grep -qx -- --conversation && [ -f "$tmp/reply-resume" ]; then
  cat "$tmp/reply-resume"
elif [ -f "$tmp/hold" ]; then
  head -3 "$tmp/reply"
  n=0
  while [ -f "$tmp/hold" ] && [ \$n -lt 100 ]; do sleep 0.1; n=\$((n + 1)); done
  tail -n +4 "$tmp/reply"
else
  cat "$tmp/reply"
fi
STUB
chmod +x "$tmp/bin/agy"
export PATH="$tmp/bin:$PATH"

reply() { # conversation id, response, optional denied_actions JSON
  printf '%s\n' '{"event":"init","conversation_id":"'"$1"'"}' \
    "$(jq -cn --arg c "$1" --arg r "$2" --argjson d "${3:-[]}" \
      '{event:"result",result:{conversation_id:$c,status:"SUCCESS",response:$r,denied_actions:$d}}')" \
    >"$tmp/reply"
}

pass=0
fail=0
check() {
  local name="$1" expected="$2" actual="$3"
  if [ "$expected" = "$actual" ]; then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    printf 'FAIL %s\n  expected: %s\n  actual:   %s\n' "$name" "$expected" "$actual"
  fi
}
has() { grep -qxF -- "$1" "$tmp/args" && echo yes || echo no; }

# 1. First question: read-only flags, no --conversation, answer on stdout.
reply conv-1 "Looks fine."
out=$(cd "$tmp/proj" && "$ASK" "Is this ok?")
check "exit 0" 0 $?
check "answer printed" "Looks fine." "$(head -1 <<<"$out")"
check "plan mode" yes "$(grep -A1 -xF -- --mode "$tmp/args" | tail -1 | grep -qx plan && echo yes || echo no)"
check "headless" yes "$(has -p)"
check "stream-json" yes "$(has stream-json)"
check "never skips permissions" no "$(has --dangerously-skip-permissions)"
check "first call starts fresh" no "$(has --conversation)"
check "preamble forbids changes" yes "$(grep -q 'Change NOTHING' "$tmp/args" && echo yes || echo no)"
check "question passed" yes "$(grep -qxF 'Is this ok?' "$tmp/args" && echo yes || echo no)"

# 2. Follow-up in the same project continues the conversation.
reply conv-1 "Still fine."
(cd "$tmp/proj" && "$ASK" "And now?") >/dev/null
check "follow-up resumes" conv-1 "$(grep -A1 -xF -- --conversation "$tmp/args" | tail -1)"

# 3. Another project has its own conversation.
reply conv-2 "Other."
(cd "$tmp/other" && "$ASK" "Hi") >/dev/null
check "other project starts fresh" no "$(has --conversation)"

# 4. --new starts fresh and remembers the new id.
reply conv-3 "Fresh."
(cd "$tmp/proj" && "$ASK" --new "Start over") >/dev/null
check "--new starts fresh" no "$(has --conversation)"
check "--new not passed as question" no "$(has --new)"
reply conv-3 "Next."
(cd "$tmp/proj" && "$ASK" "Next") >/dev/null
check "--new id remembered" conv-3 "$(grep -A1 -xF -- --conversation "$tmp/args" | tail -1)"

# 5. Denied actions are flagged, and logged in the transcript.
reply conv-3 "I'll inspect" '[{"action":"command","display_name":"Bash"},{"action":"command","display_name":"Bash"}]'
out=$(cd "$tmp/proj" && "$ASK" "Run tests")
check "denial flagged" yes "$(grep -qF 'was denied (Bash)' <<<"$out" && echo yes || echo no)"
check "denial in transcript" yes "$(grep -qF '_Denied actions: Bash_' "$ASK_AGY_STATE"/*.md && echo yes || echo no)"

# 6. Transcript has question and answer.
check "transcript keeps question" yes "$(grep -qxF 'Is this ok?' "$ASK_AGY_STATE"/*.md && echo yes || echo no)"

# 7. No result event: exit 1, agy's output on stderr, nothing on stdout.
printf 'jetski: not signed in\n' >"$tmp/reply"
out=$(cd "$tmp/proj" && "$ASK" "Hello" 2>"$tmp/err")
check "no result exits 1" 1 $?
check "no result: no stdout" "" "$out"
check "no result: agy output on stderr" yes "$(grep -qF 'not signed in' "$tmp/err" && echo yes || echo no)"

# 8. Usage.
(cd "$tmp/proj" && "$ASK" 2>/dev/null)
check "no question exits 2" 2 $?
(cd "$tmp/proj" && "$ASK" --add-dir "$tmp/nope" "Hi" 2>/dev/null)
check "missing --add-dir exits 2" 2 $?
(cd "$tmp/proj" && "$ASK" --topic "a/b" "Hi" 2>/dev/null)
check "bad --topic exits 2" 2 $?

# 9. --add-dir is passed through to agy.
reply conv-3 "Read it."
(cd "$tmp/proj" && "$ASK" --add-dir "$tmp/other" "Read the diff") >/dev/null
check "--add-dir passed" "$tmp/other" "$(grep -A1 -xF -- --add-dir "$tmp/args" | tail -1)"

# 10. A topic has its own conversation and leaves the default one alone.
reply conv-review "Review."
(cd "$tmp/proj" && "$ASK" --topic review "Review this") >/dev/null
check "new topic starts fresh" no "$(has --conversation)"
reply conv-review "Again."
(cd "$tmp/proj" && "$ASK" --topic review "More") >/dev/null
check "topic resumes its own" conv-review "$(grep -A1 -xF -- --conversation "$tmp/args" | tail -1)"
reply conv-3 "Default."
(cd "$tmp/proj" && "$ASK" "Back to default") >/dev/null
check "default conversation kept" conv-3 "$(grep -A1 -xF -- --conversation "$tmp/args" | tail -1)"

# 11. agy ends with an error status: exit 1, its error on stderr.
printf '%s\n' '{"event":"result","result":{"conversation_id":"conv-9","status":"ERROR","response":"","error":"quota exhausted"}}' >"$tmp/reply"
out=$(cd "$tmp/other" && "$ASK" --new "Hello" 2>"$tmp/err")
check "error status exits 1" 1 $?
check "error status: message on stderr" yes "$(grep -qF 'quota exhausted' "$tmp/err" && echo yes || echo no)"

# 12. A saved conversation agy no longer knows is dropped and the question asked fresh, once.
printf '%s\n' '{"event":"result","result":{"conversation_id":"conv-3","status":"ERROR","response":"","error":"conversation \"conv-3\" not found"}}' >"$tmp/reply-resume"
reply conv-4 "Fresh answer."
rm -f "$tmp/calls"
out=$(cd "$tmp/proj" && "$ASK" "Still there?")
check "stale conversation: exit 0" 0 $?
check "stale conversation: retried once" 2 "$(wc -l <"$tmp/calls" | tr -d ' ')"
check "stale conversation: fresh answer" yes "$(grep -qxF 'Fresh answer.' <<<"$out" && echo yes || echo no)"
check "stale conversation: noted" yes "$(grep -qF 'no longer knows conversation conv-3' <<<"$out" && echo yes || echo no)"
rm -f "$tmp/reply-resume"
reply conv-4 "Next."
(cd "$tmp/proj" && "$ASK" "Next") >/dev/null
check "stale conversation: new id saved" conv-4 "$(grep -A1 -xF -- --conversation "$tmp/args" | tail -1)"

# 13. Log lines, even ones starting with "{", and stderr noise do not hide the result.
{ printf '%s\n' '{"event":"init","conversation_id":"conv-5"}' '{warning: retrying}' 'jetski: note'
  jq -cn '{event:"result",result:{conversation_id:"conv-5",status:"SUCCESS",response:"Survived."}}'; } >"$tmp/reply"
out=$(cd "$tmp/other" && "$ASK" --new "Hi")
check "junk lines skipped" "Survived." "$(head -1 <<<"$out")"

# 14. A denied action without display_name still raises the warning.
reply conv-5 "I'll inspect" '[{"action":"run_command"},{"action":"x","display_name":null}]'
out=$(cd "$tmp/other" && "$ASK" "Run it")
check "denial without display_name" yes "$(grep -qF 'was denied (run_command, x)' <<<"$out" && echo yes || echo no)"

# 15. Options: unknown ones are refused, --opt=value works, -- ends options, --add-dir repeats.
(cd "$tmp/proj" && "$ASK" --adddir "$tmp/other" "Hi" 2>/dev/null)
check "unknown option exits 2" 2 $?
reply conv-6 "Ok."
(cd "$tmp/other" && "$ASK" --add-dir="$tmp/proj" --add-dir "$tmp/bin" --topic=t2 "Hi") >/dev/null
check "--add-dir= and repeated" "$tmp/proj $tmp/bin" "$(grep -A1 -xF -- --add-dir "$tmp/args" | grep -vxF -- --add-dir | grep -v '^--$' | paste -sd ' ' -)"
check "--topic= keeps its own file" yes "$(ls "$ASK_AGY_STATE" | grep -q '\.t2\.conv$' && echo yes || echo no)"
out=$(cd "$tmp/other" && "$ASK" --new -- "--looks-like-an-option")
check "-- passes a dash question" yes "$(grep -qxF -- '--looks-like-an-option' "$tmp/args" && echo yes || echo no)"

# 16. An unrelated "not found" error keeps the saved conversation and does not retry.
printf '%s\n' '{"event":"result","result":{"conversation_id":"conv-4","status":"ERROR","response":"","error":"model gemini-x not found"}}' >"$tmp/reply-resume"
rm -f "$tmp/calls"
out=$(cd "$tmp/proj" && "$ASK" "Hi" 2>"$tmp/err")
check "other not found: exit 1" 1 $?
check "other not found: no retry" 1 "$(wc -l <"$tmp/calls" | tr -d ' ')"
check "other not found: conversation kept" yes "$(grep -qx conv-4 "$ASK_AGY_STATE"/*.default.conv && echo yes || echo no)"

# 17. Stale conversation and the fresh retry fails too: exit 1, nothing on stdout.
printf '%s\n' '{"event":"result","result":{"conversation_id":"conv-4","status":"ERROR","response":"","error":"conversation \"conv-4\" not found"}}' >"$tmp/reply-resume"
printf '%s\n' '{"event":"result","result":{"conversation_id":"conv-7","status":"ERROR","response":"","error":"quota exhausted"}}' >"$tmp/reply"
out=$(cd "$tmp/proj" && "$ASK" "Hi" 2>"$tmp/err")
check "failed retry: exit 1" 1 $?
check "failed retry: no stdout" "" "$out"
check "failed retry: error on stderr" yes "$(grep -qF 'quota exhausted' "$tmp/err" && echo yes || echo no)"
rm -f "$tmp/reply-resume"

# 18. The state directory is private, the transcript names topic and conversation.
check "state dir private" 700 "$(stat -f %Lp "$ASK_AGY_STATE" 2>/dev/null || stat -c %a "$ASK_AGY_STATE")"
check "transcript heading" yes "$(grep -qE '^## .* · review · conv-review$' "$ASK_AGY_STATE"/*.md && echo yes || echo no)"

# 19. Time limit: 600s by default, the variable changes it, the option wins over the variable.
limit() { grep -A1 -xF -- --print-timeout "$tmp/args" | tail -1; }
yesno() { "$@" && echo yes || echo no; }
reply conv-6 "Ok."
(cd "$tmp/proj" && "$ASK" "Hi") >/dev/null
check "default time limit" 600s "$(limit)"
(cd "$tmp/proj" && ASK_AGY_TIMEOUT=20m "$ASK" "Hi") >/dev/null
check "ASK_AGY_TIMEOUT" 20m "$(limit)"
(cd "$tmp/proj" && ASK_AGY_TIMEOUT=20m "$ASK" --timeout 1h "Hi") >/dev/null
check "--timeout wins" 1h "$(limit)"
(cd "$tmp/proj" && ASK_AGY_TIMEOUT=bad "$ASK" --timeout=90s "Hi") >/dev/null
check "--timeout= wins over a bad variable" 90s "$(limit)"
rm -f "$tmp/calls"
for bad in "" 0 0s 10 1h30m 1.5h -5s 5d abc "5 m" 999999999h; do
  (cd "$tmp/proj" && "$ASK" --timeout "$bad" "Hi" >/dev/null 2>"$tmp/err")
  check "timeout '$bad' exits 2" 2 $?
  check "timeout '$bad' named" yes "$(yesno grep -qF "invalid timeout \"$bad\"" "$tmp/err")"
done
(cd "$tmp/proj" && ASK_AGY_TIMEOUT=soon "$ASK" "Hi" >/dev/null 2>&1)
check "bad ASK_AGY_TIMEOUT exits 2" 2 $?
check "bad timeout: agy not called" no "$(yesno test -e "$tmp/calls")"

# 20. --progress: the file grows while agy works, is private, and ends with the outcome. The event
# shapes are those of agy 1.6.7.
step() { jq -cn --argjson u "$1" '{event:"step_update",step_update:$u}'; }
prog="$tmp/progress.log"
{
  printf '%s\n' '{"event":"init","conversation_id":"conv-p","init":{"tools":[]}}'
  step '{"step_type":"tool","state":"ACTIVE","tool_name":"read_file","tool_info":{"parameters":{"Path":"/x/calc.py"}}}'
  step '{"step_type":"agent_response","state":"ACTIVE","text_delta":"First part"}'
  echo '{not json'
  step '{"step_type":"tool","state":"ERROR","tool_name":"run_command","tool_info":{"error":{"message":"denied\nhere"}}}'
  step '{"step_type":"agent_response","state":"ACTIVE","text_delta":"Second part"}'
  jq -cn '{event:"result",result:{conversation_id:"conv-p",status:"SUCCESS",response:"Whole answer."}}'
} >"$tmp/reply"
echo "old content" >"$prog"
chmod 644 "$prog"
touch "$tmp/hold"
(cd "$tmp/proj" && "$ASK" --new --progress "$prog" "Hi" >"$tmp/out" 2>"$tmp/err") &
pid=$!
n=0
while ! grep -q 'First part' "$prog" && [ $n -lt 80 ]; do sleep 0.1; n=$((n + 1)); done
check "progress: text there during the run" yes "$(yesno grep -qx 'First part' "$prog")"
check "progress: tool call there during the run" yes "$(yesno grep -qE '^\[[0-9:]{8}\] read_file /x/calc.py$' "$prog")"
check "progress: still running" yes "$(yesno kill -0 "$pid")"
check "progress: no outcome yet" no "$(yesno grep -qF '===' "$prog")"
rm -f "$tmp/hold"
wait "$pid"
check "progress: exit 0" 0 $?
check "progress: answer on stdout as usual" "Whole answer." "$(head -1 "$tmp/out")"
check "progress: tool error on one line" yes "$(yesno grep -qE '^\[[0-9:]{8}\] run_command error: denied here$' "$prog")"
check "progress: ends with success" yes "$(tail -1 "$prog" | grep -qE '^\[[0-9:]{8}\] === ask-agy: SUCCESS$' && echo yes || echo no)"
check "progress: old content gone" no "$(yesno grep -q 'old content' "$prog")"
check "progress: private" 600 "$(stat -f %Lp "$prog" 2>/dev/null || stat -c %a "$prog")"
check "progress: still plan mode" plan "$(grep -A1 -xF -- --mode "$tmp/args" | tail -1)"

# 21. A progress path that cannot be written stops before agy is called.
rm -f "$tmp/calls"
for bad in "$tmp/nope/p.log" "$tmp/proj" /dev/null; do
  (cd "$tmp/proj" && "$ASK" --progress "$bad" "Hi" >/dev/null 2>&1)
  check "progress path $bad exits 2" 2 $?
done
check "bad progress path: agy not called" no "$(yesno test -e "$tmp/calls")"

# 22. The retry after a stale conversation works with --progress, with one outcome at the end.
printf '%s\n' '{"event":"result","result":{"conversation_id":"conv-p","status":"ERROR","response":"","error":"conversation \"conv-p\" not found"}}' >"$tmp/reply-resume"
reply conv-q "Fresh again."
out=$(cd "$tmp/proj" && "$ASK" --progress="$prog" "Hi")
check "progress retry: exit 0" 0 $?
check "progress retry: answer" yes "$(grep -qxF 'Fresh again.' <<<"$out" && echo yes || echo no)"
check "progress retry: noted" yes "$(yesno grep -qF 'no longer knows conversation conv-p' "$prog")"
check "progress retry: one outcome" 1 "$(grep -cF '===' "$prog")"
rm -f "$tmp/reply-resume"

# 23. Time limit reached: the partial answer is kept, marked, and the conversation continues.
timed_out='{"event":"result","result":{"conversation_id":"conv-t","status":"ERROR","response":"Half an ans","error":"print timeout after 1s with the turn still in progress; the response is partial"}}'
printf '%s\n' '{"event":"init","conversation_id":"conv-t"}' "$timed_out" >"$tmp/reply"
out=$(cd "$tmp/proj" && "$ASK" --new --progress "$prog" "Long job" 2>"$tmp/err")
check "timeout: exit 1" 1 $?
check "timeout: marked on the first line" yes "$(head -1 <<<"$out" | grep -qF 'INCOMPLETE ANSWER' && echo yes || echo no)"
check "timeout: partial answer on stdout" yes "$(grep -qxF 'Half an ans' <<<"$out" && echo yes || echo no)"
check "timeout: error on stderr" yes "$(yesno grep -qF 'ended with status ERROR: print timeout' "$tmp/err")"
check "timeout: in the transcript, marked" yes "$(grep -A2 -F '**agy (INCOMPLETE' "$ASK_AGY_STATE"/*.md | grep -qF 'Half an ans' && echo yes || echo no)"
check "timeout: progress ends with failure" yes "$(tail -1 "$prog" | grep -qF '=== ask-agy: FAILED: agy ended with status ERROR: print timeout' && echo yes || echo no)"
reply conv-t "The rest."
(cd "$tmp/proj" && "$ASK" "Go on") >/dev/null
check "timeout: follow-up continues" conv-t "$(grep -A1 -xF -- --conversation "$tmp/args" | tail -1)"

# 24. agy dies without a result event: text and conversation come from the events.
{
  printf '%s\n' '{"event":"init","conversation_id":"conv-k"}'
  step '{"step_type":"agent_response","state":"ACTIVE","text_delta":"Cut "}'
  step '{"step_type":"agent_response","state":"ACTIVE","text_delta":"off"}'
} >"$tmp/reply"
out=$(cd "$tmp/proj" && "$ASK" --new "Long job" 2>"$tmp/err")
check "died: exit 1" 1 $?
check "died: text rescued" yes "$(grep -qxF 'Cut off' <<<"$out" && echo yes || echo no)"
check "died: conversation kept" yes "$(yesno grep -qx conv-k "$ASK_AGY_STATE"/*.default.conv)"

# 25. ask-agy itself is terminated: the progress file still gets its last line.
touch "$tmp/hold"
(cd "$tmp/proj" && exec "$ASK" --new --progress "$prog" "Hi" >/dev/null 2>&1) &
pid=$!
n=0
while ! grep -q 'Cut off' "$prog" && [ $n -lt 80 ]; do sleep 0.1; n=$((n + 1)); done
kill "$pid"
rm -f "$tmp/hold"
wait "$pid" 2>/dev/null
check "terminated: outcome written" yes "$(yesno grep -qF '=== ask-agy: FAILED: interrupted' "$prog")"

printf '%d passed, %d failed\n' "$pass" "$fail"
[ "$fail" -eq 0 ]
