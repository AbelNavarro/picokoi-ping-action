#!/usr/bin/env bash
# Picokoi GitHub Action. Two modes, chosen by which URL is set:
#   ping-url  (heartbeat check, for scheduled workflows): one success ping, or
#             one /fail ping, so Picokoi also alerts when a run never happens.
#   event-url (event source, for push, pull request and other triggered
#             workflows): one event with the repository, branch, commit and a
#             link to the run, when the job fails (notify-on: failure, the
#             default) or after every run (notify-on: always).
# Both URLs are secrets: this script never prints them, masks them in GitHub
# Actions logs before doing anything else, and scrubs them from curl's errors.
#
# Inputs come only from the environment (action.yml passes them via `env:`),
# never from text interpolated into the script:
#   PICOKOI_PING_URL       https://ping.picokoi.com/<token>
#   PICOKOI_EVENT_URL      https://ping.picokoi.com/e/pke_<token>
#   PICOKOI_STATUS         auto | success | fail (also: failure, cancelled)
#   PICOKOI_JOB_STATUS     the calling job's status, used when status is auto
#   PICOKOI_NOTIFY_ON      event mode: failure (default) | always
#   PICOKOI_TITLE          event mode: optional title (up to 200 characters)
#   PICOKOI_MESSAGE        event mode: optional message (up to 4,000 characters)
#   PICOKOI_DEDUP_KEY      event mode: optional retry key
#   PICOKOI_TIMEOUT        seconds per attempt, 1-300
#   PICOKOI_RETRIES        retries on transient errors, 0-20
#   PICOKOI_FAIL_ON_ERROR  true | false: fail the step when Picokoi can't be reached
#   GITHUB_*               the runner's default variables (event mode)
#
# Exit codes: 0 sent, skipped, or not sent with fail-on-error false; 1 not sent
# with fail-on-error true; 2 invalid input (always fails the step).
# Written for bash 3.2+ (macOS) and bash 5 (Linux, Git Bash on Windows).
set -uo pipefail

ping_url="${PICOKOI_PING_URL:-}"
event_url="${PICOKOI_EVENT_URL:-}"
status="${PICOKOI_STATUS:-auto}"
job_status="${PICOKOI_JOB_STATUS:-}"
timeout="${PICOKOI_TIMEOUT:-10}"
retries="${PICOKOI_RETRIES:-5}"
fail_on_error="${PICOKOI_FAIL_ON_ERROR:-false}"
notify_on="${PICOKOI_NOTIFY_ON:-failure}"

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

# 1. Pick the mode, and refuse values that would break line-based log
#    masking, before masking. Nothing below ever echoes a URL, so refusing it
#    here leaks nothing.
if [ -n "$ping_url" ] && [ -n "$event_url" ]; then
  invalid "Set ping-url (a heartbeat check, for scheduled workflows) or event-url (an event source, for push and pull request builds), not both."
fi
if [ -n "$event_url" ]; then
  mode=event
  input=event-url
  url="$event_url"
else
  mode=ping
  input=ping-url
  url="$ping_url"
fi
case "$url" in
  *[[:space:]]* | *[[:cntrl:]]*) invalid "$input contains whitespace or control characters. Store only the URL in the secret." ;;
esac
if [ -z "$url" ]; then
  case "${GITHUB_EVENT_NAME:-}" in
    pull_request | pull_request_review | pull_request_review_comment)
      # Pull requests from forks get no secrets: skip instead of failing the build.
      warn "No ping-url or event-url: secrets are not passed to pull requests from forks, so nothing was sent."
      set_output sent false
      exit 0
      ;;
  esac
  invalid "Set ping-url or event-url. Scheduled workflow: ping-url: \${{ secrets.PICOKOI_PING_URL }} (a heartbeat check's ping URL). Workflow that runs on push or pull_request: event-url: \${{ secrets.PICOKOI_EVENT_URL }} (an event source's URL)."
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
if [ "$mode" = ping ]; then example="https://ping.picokoi.com/<token>"; else example="https://ping.picokoi.com/e/pke_<token>"; fi
if ! [[ "$url" =~ $https_re ]] && ! [[ "$url" =~ $local_re ]]; then
  invalid "$input must be an https:// URL with a path, such as $example (http:// is allowed only for 127.0.0.1 and localhost)."
fi
# Event URLs end in pke_<token>; check ping URLs never do. A URL in the wrong
# input would ping a check from a push build, or post events to a check.
case "$mode:$token" in
  ping:pke_*) invalid "ping-url holds an event source URL (pke_...). Pass it as event-url, or put a heartbeat check's ping URL in ping-url." ;;
  event:pke_*) ;;
  event:*) invalid "event-url must be an event source URL, $example. A heartbeat check's ping URL goes in ping-url." ;;
esac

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

# The job's result: success, failure or cancelled.
case "$status" in
  auto)
    case "$job_status" in
      success | failure | cancelled) result="$job_status" ;;
      *) invalid "status is auto, but the job status is unknown. Pass status: success, status: fail or status: \${{ job.status }}." ;;
    esac
    ;;
  success) result=success ;;
  fail | failure) result=failure ;;
  cancelled) result=cancelled ;;
  *) invalid "status must be auto, success or fail (failure and cancelled also mean fail)." ;;
esac

report_failure() {
  set_output sent false
  local msg
  msg="Picokoi: could not send the $1 (curl exit $2): $(scrub "$3")"
  if [ "$fail_on_error" = true ]; then
    error "$msg"
    exit 1
  fi
  warn "$msg. The step still passes because fail-on-error is false."
  exit 0
}

if [ "$mode" = event ]; then
  # shellcheck source=event.sh
  . "$(dirname "$0")/event.sh"
  exit 0
fi

if [ "$result" = success ]; then kind=success; else kind=fail; fi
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
report_failure "$kind ping" "$rc" "$err"
