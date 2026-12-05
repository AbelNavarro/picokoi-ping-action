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
  elif [ "$got_hit" != "GET $want_hit" ]; then
    bad "$name: server saw '$got_hit', want 'GET $want_hit'"
    return
  fi
  case "$out" in
    *"$TOKEN"*) bad "$name: token leaked in output: $out"; return ;;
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

[ ! -e /tmp/pwned ] || bad "shell injection created /tmp/pwned"

echo
echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
