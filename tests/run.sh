#!/usr/bin/env bash
# Local and CI tests for ping.sh against a throwaway HTTP listener on
# 127.0.0.1. Needs bash, curl and python3. Run from anywhere:
#   bash distribution/github-action/tests/run.sh
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
ping="$here/../ping.sh"
work="$(mktemp -d)"
hits="$work/hits.log"
TOKEN="pk_dummy"
ETOKEN="pke_dummy"

python3 "$here/server.py" "$hits" "$work/port" &
server_pid=$!
trap 'kill "$server_pid" 2>/dev/null; rm -rf "$work"' EXIT
for _ in $(seq 1 50); do [ -s "$work/port" ] && break; sleep 0.1; done
[ -s "$work/port" ] || { echo "FAIL: test server did not start"; exit 1; }
BASE="http://127.0.0.1:$(cat "$work/port")"
CLOSED="http://127.0.0.1:1"   # nothing listens on port 1: connection refused

passed=0
failed=0
ok() { passed=$((passed + 1)); echo "ok   - $1"; }
bad() { failed=$((failed + 1)); echo "FAIL - $1"; }

# run NAME EXPECTED_EXIT EXPECTED_HIT_OR_- VAR=VALUE...
# Runs ping.sh with a clean environment plus the given variables, then checks
# the exit code, the single request the server saw (or none for "-"), and that
# the token appears nowhere in stdout or stderr.
run() {
  local name="$1" want_rc="$2" want_hit="$3"
  shift 3
  : >"$hits"
  local out rc
  out="$(env -i PATH="$PATH" HOME="${HOME:-/tmp}" "$@" bash "$ping" 2>&1)"
  rc=$?
  local got_hit
  got_hit="$(cat "$hits")"
  if [ "$rc" != "$want_rc" ]; then
    bad "$name: exit $rc, want $want_rc; output: $out"
    return
  fi
  if [ "$want_hit" = "-" ]; then
    if [ -n "$got_hit" ]; then bad "$name: unexpected request: $got_hit"; return; fi
  else
    case "$want_hit" in "POST "*) ;; *) want_hit="GET $want_hit" ;; esac
    if [ "$got_hit" != "$want_hit" ]; then
      bad "$name: server saw '$got_hit', want '$want_hit'"
      return
    fi
  fi
  case "$out" in
    *"$TOKEN"* | *"$ETOKEN"*) bad "$name: token leaked in output: $out"; return ;;
  esac
  ok "$name"
}

U="PICOKOI_PING_URL=$BASE/$TOKEN"

# Which ping is sent.
run "status=success hits /pk_dummy"                0 "/$TOKEN"       "$U" PICOKOI_STATUS=success
run "status=fail hits /pk_dummy/fail"              0 "/$TOKEN/fail"  "$U" PICOKOI_STATUS=fail
run "status=auto, job success hits /pk_dummy"      0 "/$TOKEN"       "$U" PICOKOI_STATUS=auto PICOKOI_JOB_STATUS=success
run "status=auto, job failure hits /fail"          0 "/$TOKEN/fail"  "$U" PICOKOI_STATUS=auto PICOKOI_JOB_STATUS=failure
run "status=auto, job cancelled hits /fail"        0 "/$TOKEN/fail"  "$U" PICOKOI_STATUS=auto PICOKOI_JOB_STATUS=cancelled
run "status defaults to auto"                      0 "/$TOKEN/fail"  "$U" PICOKOI_JOB_STATUS=failure
run "status=failure (job.status value) is fail"    0 "/$TOKEN/fail"  "$U" PICOKOI_STATUS=failure
run "status=success (job.status value)"            0 "/$TOKEN"       "$U" PICOKOI_STATUS=success
run "trailing slash + fail: no //fail"             0 "/$TOKEN/fail"  "PICOKOI_PING_URL=$BASE/$TOKEN/" PICOKOI_STATUS=fail
run "trailing slashes + success stripped"          0 "/$TOKEN"       "PICOKOI_PING_URL=$BASE/$TOKEN//" PICOKOI_STATUS=success
run "localhost is allowed over http"               0 "/$TOKEN"       "PICOKOI_PING_URL=http://localhost:$(cat "$work/port")/$TOKEN" PICOKOI_STATUS=success

# Invalid input: exit 2, no request, nothing leaked.
run "missing ping-url"                             2 - PICOKOI_STATUS=success
run "plain http to a public host rejected"         2 - "PICOKOI_PING_URL=http://example.com/$TOKEN" PICOKOI_STATUS=success
run "non-http scheme rejected"                     2 - "PICOKOI_PING_URL=file:///etc/$TOKEN" PICOKOI_STATUS=success
run "URL without a path rejected"                  2 - "PICOKOI_PING_URL=https://ping.picokoi.com/" PICOKOI_STATUS=success
run "URL with a newline rejected"                  2 - "PICOKOI_PING_URL=$BASE/$TOKEN
x" PICOKOI_STATUS=success
run "timeout=abc rejected"                         2 - "$U" PICOKOI_STATUS=success PICOKOI_TIMEOUT=abc
run "timeout with shell code rejected"             2 - "$U" PICOKOI_STATUS=success 'PICOKOI_TIMEOUT=5;touch /tmp/pwned'
run "timeout=0 rejected"                           2 - "$U" PICOKOI_STATUS=success PICOKOI_TIMEOUT=0
run "retries=-1 rejected"                          2 - "$U" PICOKOI_STATUS=success PICOKOI_RETRIES=-1
run "retries=99 rejected"                          2 - "$U" PICOKOI_STATUS=success PICOKOI_RETRIES=99
run "fail-on-error=maybe rejected"                 2 - "$U" PICOKOI_STATUS=success PICOKOI_FAIL_ON_ERROR=maybe
run "status=bogus rejected"                        2 - "$U" PICOKOI_STATUS=bogus
run "status=auto without job status rejected"      2 - "$U" PICOKOI_STATUS=auto

# Server errors and unreachable endpoints never print the token.
run "HTTP 500, fail-on-error=false passes"         0 "/500/$TOKEN"   "PICOKOI_PING_URL=$BASE/500/$TOKEN" PICOKOI_STATUS=success PICOKOI_RETRIES=0
run "HTTP 500, fail-on-error=true fails"           1 "/500/$TOKEN/fail" "PICOKOI_PING_URL=$BASE/500/$TOKEN" PICOKOI_STATUS=fail PICOKOI_RETRIES=0 PICOKOI_FAIL_ON_ERROR=true
run "refused, fail-on-error=false passes"          0 - "PICOKOI_PING_URL=$CLOSED/$TOKEN" PICOKOI_STATUS=success PICOKOI_RETRIES=1
run "refused, fail-on-error=true fails"            1 - "PICOKOI_PING_URL=$CLOSED/$TOKEN" PICOKOI_STATUS=success PICOKOI_RETRIES=0 PICOKOI_FAIL_ON_ERROR=true

# Inside GitHub Actions: the token appears only in ::add-mask:: lines, which
# the runner consumes, and the step outputs are written.
: >"$hits"
gh_out="$work/github_output"
: >"$gh_out"
out="$(env -i PATH="$PATH" GITHUB_ACTIONS=true GITHUB_OUTPUT="$gh_out" "$U" PICOKOI_STATUS=fail bash "$ping" 2>&1)"
rc=$?
leaks="$(printf '%s\n' "$out" | grep -F "$TOKEN" | grep -v '^::add-mask::' || true)"
if [ "$rc" = 0 ] && [ -z "$leaks" ] && printf '%s\n' "$out" | grep -qx "::add-mask::$TOKEN" \
  && grep -qx "kind=fail" "$gh_out" && grep -qx "sent=true" "$gh_out" && [ "$(cat "$hits")" = "GET /$TOKEN/fail" ]; then
  ok "GitHub Actions mode: masks first, writes outputs, no leaks"
else
  bad "GitHub Actions mode: rc=$rc leaks='$leaks' outputs='$(cat "$gh_out")' output: $out"
fi

# The first line of output must be a mask, before anything else is printed.
first="$(printf '%s\n' "$out" | head -n 1)"
case "$first" in
  "::add-mask::"*) ok "GitHub Actions mode: first output line is ::add-mask::" ;;
  *) bad "GitHub Actions mode: first line is '$first'" ;;
esac

# Failure inside Actions: warning annotation, scrubbed, no token.
: >"$gh_out"
out="$(env -i PATH="$PATH" GITHUB_ACTIONS=true GITHUB_OUTPUT="$gh_out" "PICOKOI_PING_URL=$BASE/500/$TOKEN" PICOKOI_STATUS=success PICOKOI_RETRIES=0 bash "$ping" 2>&1)"
leaks="$(printf '%s\n' "$out" | grep -F "$TOKEN" | grep -v '^::add-mask::' || true)"
if [ -z "$leaks" ] && printf '%s\n' "$out" | grep -q '^::warning title=Picokoi ping::' && grep -qx "sent=false" "$gh_out"; then
  ok "GitHub Actions mode: HTTP 500 gives a warning annotation and sent=false"
else
  bad "GitHub Actions mode, HTTP 500: leaks='$leaks' output: $out"
fi

# ---------------------------------------------------------------- event mode
E="PICOKOI_EVENT_URL=$BASE/e/$ETOKEN"
GH=(GITHUB_REPOSITORY=octo/app GITHUB_REF_NAME=main GITHUB_SHA=0123456789abcdef0123 GITHUB_WORKFLOW=CI GITHUB_JOB=build GITHUB_EVENT_NAME=push GITHUB_ACTOR=octocat GITHUB_RUN_ID=42 GITHUB_RUN_ATTEMPT=1 GITHUB_SERVER_URL=https://github.com)

# body_is NAME PYTHON_EXPR: the last POST body parses as JSON and the
# expression (over b, the parsed body, and k, the Idempotency-Key) is true.
body_is() {
  if python3 - "$hits.body" "$hits.key" "$2" <<'PY'
import json, sys
b = json.load(open(sys.argv[1], encoding="utf-8"))
k = open(sys.argv[2]).read()
sys.exit(0 if eval(sys.argv[3]) else 1)
PY
  then ok "$1: body"; else bad "$1: body $(cat "$hits.body") key=$(cat "$hits.key")"; fi
}

# shellcheck disable=SC2086 # "${GH[@]}" is a list of VAR=VALUE words on purpose
run "event: failure sends one POST"                0 "POST /e/$ETOKEN" "$E" PICOKOI_JOB_STATUS=failure "${GH[@]}"
body_is "event: failure" 'b["title"] == "CI failed: octo/app (main)" and b["level"] == "error" and b["url"] == "https://github.com/octo/app/actions/runs/42" and k == "gha-42-1-build" and "Commit: 0123456789ab" in b["message"] and "Trigger: push by octocat" in b["message"] and b["tags"] == ["github-actions"] and b["data"]["status"] == "failure" and b["data"]["sha"] == "0123456789abcdef0123"'
run "event: success skipped by default"            0 -                 "$E" PICOKOI_JOB_STATUS=success "${GH[@]}"
run "event: cancelled skipped by default"          0 -                 "$E" PICOKOI_JOB_STATUS=cancelled "${GH[@]}"
run "event: status=fail sends"                     0 "POST /e/$ETOKEN" "$E" PICOKOI_STATUS=fail "${GH[@]}"
run "event: notify-on=always, success"             0 "POST /e/$ETOKEN" "$E" PICOKOI_NOTIFY_ON=always PICOKOI_JOB_STATUS=success "${GH[@]}"
body_is "event: success" 'b["title"] == "CI passed: octo/app (main)" and b["level"] == "success"'
run "event: notify-on=always, cancelled"           0 "POST /e/$ETOKEN" "$E" PICOKOI_NOTIFY_ON=always PICOKOI_JOB_STATUS=cancelled "${GH[@]}"
body_is "event: cancelled" 'b["title"] == "CI was cancelled: octo/app (main)" and b["level"] == "warning"'
run "event: pull request shows branch and number" 0 "POST /e/$ETOKEN" "$E" PICOKOI_JOB_STATUS=failure "${GH[@]}" GITHUB_REF_NAME=4/merge GITHUB_HEAD_REF=fix-parser GITHUB_EVENT_NAME=pull_request
body_is "event: pull request" 'b["title"] == "CI failed: octo/app (fix-parser, PR #4)" and "Branch: fix-parser, PR #4" in b["message"] and b["data"]["ref"] == "4/merge"'
run "event: re-run attempt"                        0 "POST /e/$ETOKEN" "$E" PICOKOI_JOB_STATUS=failure "${GH[@]}" GITHUB_RUN_ATTEMPT=2
body_is "event: re-run attempt" 'b["url"].endswith("/runs/42/attempts/2") and k == "gha-42-2-build"'
run "event: custom title, message, dedup-key"      0 "POST /e/$ETOKEN" "$E" PICOKOI_JOB_STATUS=failure "${GH[@]}" 'PICOKOI_TITLE=Say "hi" \ now' "PICOKOI_MESSAGE=line1
line2	tab" PICOKOI_DEDUP_KEY=deploy-abc
body_is "event: escaping" 'b["title"] == "Say \"hi\" \\ now" and b["message"] == "line1\nline2\ttab" and k == "deploy-abc"'
run "event: long title cut to 200 bytes"           0 "POST /e/$ETOKEN" "$E" PICOKOI_JOB_STATUS=failure "PICOKOI_TITLE=$(printf 'a%.0s' $(seq 1 199))é and more"
body_is "event: long title" 'len(b["title"].encode()) <= 200 and b["title"] == "a" * 199'
run "event: outside GitHub, no link or key"        0 "POST /e/$ETOKEN" "$E" PICOKOI_JOB_STATUS=failure
body_is "event: outside GitHub" 'b["title"] == "Workflow failed" and "url" not in b and k == ""'
run "event: trailing slash stripped"               0 "POST /e/$ETOKEN" "PICOKOI_EVENT_URL=$BASE/e/$ETOKEN/" PICOKOI_JOB_STATUS=failure

run "no URL on a pull request (fork) skips"        0 - PICOKOI_JOB_STATUS=failure GITHUB_EVENT_NAME=pull_request
run "no URL on push still fails"                   2 - PICOKOI_JOB_STATUS=failure GITHUB_EVENT_NAME=push
run "event: both URLs rejected"                    2 - "$E" "$U" PICOKOI_JOB_STATUS=failure
run "event: ping URL in event-url rejected"        2 - "PICOKOI_EVENT_URL=$BASE/$TOKEN" PICOKOI_JOB_STATUS=failure
run "event: event URL in ping-url rejected"        2 - "PICOKOI_PING_URL=$BASE/e/$ETOKEN" PICOKOI_JOB_STATUS=failure
run "event: plain http to a public host rejected"  2 - "PICOKOI_EVENT_URL=http://example.com/e/$ETOKEN" PICOKOI_JOB_STATUS=failure
run "event: notify-on=sometimes rejected"          2 - "$E" PICOKOI_JOB_STATUS=failure PICOKOI_NOTIFY_ON=sometimes
run "event: bad dedup-key rejected"                2 - "$E" PICOKOI_JOB_STATUS=failure 'PICOKOI_DEDUP_KEY=a b'
run "event: HTTP 500, fail-on-error=false passes"  0 "POST /500/e/$ETOKEN" "PICOKOI_EVENT_URL=$BASE/500/e/$ETOKEN" PICOKOI_JOB_STATUS=failure PICOKOI_RETRIES=0
run "event: HTTP 500, fail-on-error=true fails"    1 "POST /500/e/$ETOKEN" "PICOKOI_EVENT_URL=$BASE/500/e/$ETOKEN" PICOKOI_JOB_STATUS=failure PICOKOI_RETRIES=0 PICOKOI_FAIL_ON_ERROR=true

: >"$gh_out"
out="$(env -i PATH="$PATH" GITHUB_ACTIONS=true GITHUB_OUTPUT="$gh_out" "$E" PICOKOI_JOB_STATUS=failure "${GH[@]}" bash "$ping" 2>&1)"
leaks="$(printf '%s\n' "$out" | grep -F "$ETOKEN" | grep -v '^::add-mask::' || true)"
first="$(printf '%s\n' "$out" | head -n 1)"
if [ -z "$leaks" ] && [ "${first#::add-mask::}" != "$first" ] && grep -qx "kind=failure" "$gh_out" && grep -qx "sent=true" "$gh_out"; then
  ok "event, GitHub Actions mode: masks first, writes outputs, no leaks"
else
  bad "event, GitHub Actions mode: leaks='$leaks' outputs='$(cat "$gh_out")' output: $out"
fi
: >"$gh_out"
env -i PATH="$PATH" GITHUB_ACTIONS=true GITHUB_OUTPUT="$gh_out" "$E" PICOKOI_JOB_STATUS=success "${GH[@]}" bash "$ping" >/dev/null 2>&1
if grep -qx "kind=success" "$gh_out" && grep -qx "sent=false" "$gh_out"; then
  ok "event, GitHub Actions mode: skipped success writes sent=false"
else
  bad "event, skipped success outputs: $(cat "$gh_out")"
fi

[ ! -e /tmp/pwned ] || bad "shell injection created /tmp/pwned"

echo
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
