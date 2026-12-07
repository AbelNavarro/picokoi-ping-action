# shellcheck shell=bash
# shellcheck disable=SC2154 # url, result, notify_on, timeout, retries, fail_on_error come from ping.sh
# Event mode of the Picokoi GitHub Action, sourced by ping.sh after it has
# validated and masked the event URL ($url) and resolved the job's $result
# (success, failure or cancelled). Uses ping.sh's helpers and inputs.
#
# Sends one event to the event source: on failure only (notify-on: failure,
# the default) or after every run (notify-on: always). The title, message,
# level, link to the run and a retry key come from the runner's GITHUB_*
# variables, unless title, message or dedup-key are given.

# Byte-wise string handling, the same on every runner and locale.
export LC_ALL=C

case "$notify_on" in
  failure | always) ;;
  *) invalid "notify-on must be failure or always." ;;
esac

set_output kind "$result"
if [ "$notify_on" = failure ] && [ "$result" != failure ]; then
  set_output sent false
  notice "Picokoi: the job's status is $result, so no event was sent (notify-on: failure)."
  return 0
fi

# cut S N: S shortened to at most N bytes, without leaving half a UTF-8
# character at the end.
cut_bytes() {
  local s="$1"
  if [ "${#s}" -le "$2" ]; then printf '%s' "$s"; return; fi
  s="${s:0:$2}"
  local partial='[^[:print:][:space:]]$'
  while [ -n "$s" ] && [[ "$s" =~ $partial ]]; do s="${s%?}"; done
  printf '%s' "$s"
}

# json_str S: S as a JSON string. Quotes, backslashes, newlines, carriage
# returns and tabs are escaped; other control characters are dropped.
json_str() {
  local s="$1"
  s="${s//\\/\\\\}"
  s="${s//\"/\\\"}"
  s="${s//$'\n'/\\n}"
  s="${s//$'\r'/\\r}"
  s="${s//$'\t'/\\t}"
  s="$(printf '%s' "$s" | tr -d '\000-\010\013\014\016-\037')"
  printf '"%s"' "$s"
}

repo="${GITHUB_REPOSITORY:-}"
ref="${GITHUB_REF_NAME:-}"
# Pull requests: GITHUB_REF_NAME is "<number>/merge"; show the PR's own branch
# and number instead ("my-branch, PR #4").
shown_ref="$ref"
if [ -n "${GITHUB_HEAD_REF:-}" ]; then
  shown_ref="$GITHUB_HEAD_REF"
  pr="${ref%/merge}"
  case "$pr" in
    '' | *[!0-9]*) ;;
    *) shown_ref="$shown_ref, PR #$pr" ;;
  esac
fi
sha="${GITHUB_SHA:-}"
workflow="$(cut_bytes "${GITHUB_WORKFLOW:-Workflow}" 100)"
job="$(cut_bytes "${GITHUB_JOB:-}" 100)"
trigger="${GITHUB_EVENT_NAME:-}"
actor="${GITHUB_ACTOR:-}"
run_id="${GITHUB_RUN_ID:-}"
attempt="${GITHUB_RUN_ATTEMPT:-1}"

case "$result" in
  failure) verb=failed; level=error ;;
  success) verb=passed; level=success ;;
  *) verb="was cancelled"; level=warning ;;
esac

title="${PICOKOI_TITLE:-}"
if [ -z "$title" ]; then
  title="$workflow $verb"
  if [ -n "$repo" ]; then title="$title: $repo"; fi
  if [ -n "$shown_ref" ]; then title="$title ($shown_ref)"; fi
fi
title="$(cut_bytes "$title" 200)"

message="${PICOKOI_MESSAGE:-}"
if [ -z "$message" ]; then
  line() { if [ -n "$2" ]; then message="${message:+$message
}$1: $2"; fi; }
  line Repository "$repo"
  line Branch "$shown_ref"
  line Commit "${sha:0:12}"
  by=""
  if [ -n "$trigger" ]; then by="$trigger"; fi
  if [ -n "$actor" ]; then by="${by:+$by by }$actor"; fi
  line Trigger "$by"
  line Job "$job"
fi
message="$(cut_bytes "$message" 4000)"

run_url=""
if [ -n "${GITHUB_SERVER_URL:-}" ] && [ -n "$repo" ] && [ -n "$run_id" ]; then
  run_url="$GITHUB_SERVER_URL/$repo/actions/runs/$run_id"
  if [ "$attempt" != 1 ]; then run_url="$run_url/attempts/$attempt"; fi
fi

# One event per job and run attempt: a retried request, or a second matrix leg
# of the same job, is dropped by Picokoi as a duplicate within 24 hours.
dedup_key="${PICOKOI_DEDUP_KEY:-}"
if [ -z "$dedup_key" ] && [ -n "$run_id" ]; then
  dedup_key="gha-$run_id-$attempt${job:+-$job}"
fi
key_re='^[A-Za-z0-9._:@/-]{1,128}$'
if [ -n "$dedup_key" ] && ! [[ "$dedup_key" =~ $key_re ]]; then
  if [ -n "${PICOKOI_DEDUP_KEY:-}" ]; then
    invalid "dedup-key must be 1-128 characters from A-Z a-z 0-9 . _ : @ / -."
  fi
  dedup_key=""
fi

body="{\"title\":$(json_str "$title"),\"message\":$(json_str "$message"),\"level\":\"$level\""
if [ -n "$run_url" ]; then body="$body,\"url\":$(json_str "$run_url")"; fi
body="$body,\"tags\":[\"github-actions\"]"
body="$body,\"data\":{\"repository\":$(json_str "$repo"),\"ref\":$(json_str "$ref"),\"sha\":$(json_str "$sha"),\"workflow\":$(json_str "$workflow"),\"job\":$(json_str "$job"),\"event\":$(json_str "$trigger"),\"actor\":$(json_str "$actor"),\"run_id\":$(json_str "$run_id"),\"run_attempt\":$(json_str "$attempt"),\"status\":\"$result\"}}"

headers=(-H "Content-Type: application/json")
if [ -n "$dedup_key" ]; then headers+=(-H "Idempotency-Key: $dedup_key"); fi

# Send the event. Retries are safe: the Idempotency-Key makes a repeat a no-op.
err="$(curl -fsS --max-time "$timeout" --retry "$retries" --retry-connrefused \
  -A "picokoi-ping-action/1" "${headers[@]}" --data-binary "$body" \
  -o /dev/null "$url" 2>&1)"
rc=$?

if [ "$rc" -eq 0 ]; then
  set_output sent true
  notice "Picokoi: sent a $level event ($result)."
  return 0
fi
report_failure "$level event" "$rc" "$err"
