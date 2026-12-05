#!/usr/bin/env bash
# Picokoi Heartbeat Ping: sends one success ping, or one /fail ping, to a
# Picokoi check. The ping URL is a secret: this script never prints it, masks
# it in GitHub Actions logs before doing anything else, and scrubs it from
# curl's error messages.
#
# Inputs come only from the environment (action.yml passes them via `env:`),
# never from text interpolated into the script:
#   PICOKOI_PING_URL       https://ping.picokoi.com/<token> (required)
#   PICOKOI_STATUS         auto | success | fail (also: failure, cancelled)
#   PICOKOI_JOB_STATUS     the calling job's status, used when status is auto
#   PICOKOI_TIMEOUT        seconds per attempt, 1-300
#   PICOKOI_RETRIES        retries on transient errors, 0-20
#   PICOKOI_FAIL_ON_ERROR  true | false: fail the step when the ping can't be sent
#
# Exit codes: 0 sent (or not sent with fail-on-error false), 1 not sent with
# fail-on-error true, 2 invalid input (always fails the step).
# Written for bash 3.2+ (macOS) and bash 5 (Linux, Git Bash on Windows).
set -uo pipefail

url="${PICOKOI_PING_URL:-}"
status="${PICOKOI_STATUS:-auto}"
job_status="${PICOKOI_JOB_STATUS:-}"
timeout="${PICOKOI_TIMEOUT:-10}"
retries="${PICOKOI_RETRIES:-5}"
fail_on_error="${PICOKOI_FAIL_ON_ERROR:-false}"

in_actions() { [ "${GITHUB_ACTIONS:-}" = "true" ]; }

notice() { echo "$1"; }
warn() {
  if in_actions; then echo "::warning title=Picokoi ping::$1"; else echo "warning: $1" >&2; fi
}
error() {
  if in_actions; then echo "::error title=Picokoi ping::$1"; else echo "error: $1" >&2; fi
}
set_output() {
  if [ -n "${GITHUB_OUTPUT:-}" ]; then echo "$1=$2" >>"$GITHUB_OUTPUT"; fi
}
invalid() {
  error "$1"
  set_output sent false
  exit 2
}

# 1. Refuse values that would break line-based log masking, before masking.
#    Nothing below ever echoes the URL, so refusing it here leaks nothing.
case "$url" in
  *[[:space:]]* | *[[:cntrl:]]*) invalid "ping-url contains whitespace or control characters. Store only the URL in the secret." ;;
esac
if [ -z "$url" ]; then
  invalid "ping-url is empty. Set it to your check's ping URL, e.g. ping-url: \${{ secrets.PICOKOI_PING_URL }}"
fi

# 2. Normalise and mask: the URL as given, without trailing slashes, the /fail
#    variant and the bare token (the secret part of the path).
mask() { if in_actions && [ -n "$1" ]; then echo "::add-mask::$1"; fi; }
mask "$url"
while [ "${url%/}" != "$url" ]; do url="${url%/}"; done
token="${url##*/}"
fail_url="$url/fail"
mask "$url"
mask "$fail_url"
mask "$token"

scrub() {
  local s="$1"
  s="${s//"$fail_url"/***}"
  s="${s//"$url"/***}"
  if [ -n "$token" ]; then s="${s//"$token"/***}"; fi
  printf '%s' "$s"
}

# 3. Validate every input before any network call.
https_re='^https://[^/]+/.+'
local_re='^http://(127\.0\.0\.1|localhost)(:[0-9]+)?/.+'
if ! [[ "$url" =~ $https_re ]] && ! [[ "$url" =~ $local_re ]]; then
  invalid "ping-url must be an https:// URL with a path, such as https://ping.picokoi.com/<token> (http:// is allowed only for 127.0.0.1 and localhost)."
fi

int_re='^[0-9]{1,4}$'
if ! [[ "$timeout" =~ $int_re ]] || [ "$((10#$timeout))" -lt 1 ] || [ "$((10#$timeout))" -gt 300 ]; then
  invalid "timeout must be a whole number of seconds from 1 to 300."
fi
if ! [[ "$retries" =~ $int_re ]] || [ "$((10#$retries))" -gt 20 ]; then
  invalid "retries must be a whole number from 0 to 20."
fi
timeout="$((10#$timeout))"
retries="$((10#$retries))"

case "$fail_on_error" in
  true | false) ;;
  *) invalid "fail-on-error must be true or false." ;;
esac

case "$status" in
  auto)
    case "$job_status" in
      success) kind=success ;;
      failure | cancelled) kind=fail ;;
      *) invalid "status is auto, but the job status is unknown. Pass status: success, status: fail or status: \${{ job.status }}." ;;
    esac
    ;;
  success) kind=success ;;
  fail | failure | cancelled) kind=fail ;;
  *) invalid "status must be auto, success or fail (failure and cancelled also mean fail)." ;;
esac

target="$url"
if [ "$kind" = fail ]; then target="$fail_url"; fi
set_output kind "$kind"

# 4. Send the ping. stdout goes to /dev/null and stderr is captured, so curl
#    prints nothing on its own; its message is scrubbed before it is shown.
err="$(curl -fsS --max-time "$timeout" --retry "$retries" --retry-connrefused \
  -A "picokoi-ping-action/1" -o /dev/null "$target" 2>&1)"
rc=$?

if [ "$rc" -eq 0 ]; then
  set_output sent true
  notice "Picokoi: sent a $kind ping."
  exit 0
fi

set_output sent false
msg="Picokoi: could not send the $kind ping (curl exit $rc): $(scrub "$err")"
if [ "$fail_on_error" = true ]; then
  error "$msg"
  exit 1
fi
warn "$msg. The step still passes because fail-on-error is false."
exit 0
