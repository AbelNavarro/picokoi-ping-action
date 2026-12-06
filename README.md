# Picokoi Heartbeat Ping

Get alerted when a scheduled GitHub Actions workflow fails, or stops running at all.

This action pings your [Picokoi](https://picokoi.com) check at the end of a job: a success ping when the job succeeded, a `/fail` ping when it failed or was cancelled. If a ping reports failure, or no ping arrives on schedule (the workflow broke, was disabled, or GitHub never started it), Picokoi alerts you by email (your own sign-in address, no SMTP setup), Slack, Discord, Microsoft Teams, Telegram or a signed webhook.

- Composite action: plain `bash` + `curl`, no Node.js runtime, starts instantly on `ubuntu-latest` and `macos-latest`.
- The ping URL never appears in your logs: it is masked before anything else runs, passed through `env` only, and scrubbed from curl's error messages.
- A network blip to Picokoi does not fail your job unless you set `fail-on-error: true`.

## Quickstart

### 1. Get a ping URL

With an account: sign in at [picokoi.com](https://picokoi.com), create a check, and copy its ping URL.

Without an account, from a terminal (one request, no token):

```bash
curl -sS https://picokoi.com/v1/trial/checks -d '{"name":"nightly-sync","cron":"0 3 * * *"}'
```

The answer holds `ping_url` (shown only once) and `claim_url`. Trial checks send no alerts and expire after 24 hours if no ping arrived, 72 hours otherwise: open `claim_url` and sign in with Google or GitHub to keep the check with the same ping URL; new accounts get email alerts to their sign-in address right away, and you can add Slack, Discord, Teams, Telegram or a webhook. You can also create one in a browser at [picokoi.com/try](https://picokoi.com/try).

Schedules are `"every":"1h"` (or `"15m"`, `"7d"`) or a 5-field UTC `"cron"`. GitHub may start scheduled workflows late when it is busy, so give the check a grace window that covers that, for example `"grace":"1h"`.

### 2. Store it as a secret

The ping URL is a secret: anyone who has it can ping your check. Add it as a repository secret named `PICOKOI_PING_URL`:

```bash
gh secret set PICOKOI_PING_URL   # paste the URL when asked
```

or in the repository's **Settings → Secrets and variables → Actions → New repository secret**.

### 3. Add the step

Put the action last in the job, with `if: always()` so it also runs after a failed step:

```yaml
name: nightly-sync

on:
  schedule:
    - cron: "0 3 * * *"
  workflow_dispatch:

jobs:
  sync:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v5
      - run: ./scripts/sync.sh

      - uses: AbelNavarro/picokoi-ping-action@v1
        if: always()
        with:
          ping-url: ${{ secrets.PICOKOI_PING_URL }}
```

Run the workflow once (`workflow_dispatch`) to send the first ping and see the check turn **Up**.

## More examples

**Success only** (a failed run sends nothing, so Picokoi alerts when the deadline passes):

```yaml
      - uses: AbelNavarro/picokoi-ping-action@v1
        with:
          ping-url: ${{ secrets.PICOKOI_PING_URL }}
          status: success
```

Without `if:`, a step runs only when every earlier step succeeded.

**Report failure right away** (alert now instead of at the deadline):

```yaml
      - uses: AbelNavarro/picokoi-ping-action@v1
        if: failure()
        with:
          ping-url: ${{ secrets.PICOKOI_PING_URL }}
          status: fail
```

**Explicit job status** (same as `status: auto`):

```yaml
      - uses: AbelNavarro/picokoi-ping-action@v1
        if: always()
        with:
          ping-url: ${{ secrets.PICOKOI_PING_URL }}
          status: ${{ job.status }}
```

**Fail the job if Picokoi can't be reached:**

```yaml
      - uses: AbelNavarro/picokoi-ping-action@v1
        if: always()
        with:
          ping-url: ${{ secrets.PICOKOI_PING_URL }}
          fail-on-error: true
```

A step that fails under `continue-on-error: true` does not make the job fail, so `status: auto` still sends a success ping after it.

## Deploy notifications

This action answers "did my scheduled workflow run?". To be told *every time* something happens, for example each deploy that succeeds or fails, send a Picokoi event from the workflow instead: one `curl` to a secret event URL (`https://ping.picokoi.com/e/pke_...`) notifies the channels you chose, with the commit and a link. See the [deploy notification recipe](https://picokoi.com/recipes/deploy-notification) and [picokoi.com/notifications](https://picokoi.com/notifications).

## Inputs

| Input | Required | Default | Description |
|---|---|---|---|
| `ping-url` | yes | | The check's full ping URL, `https://ping.picokoi.com/<token>`. Pass it from a secret. `http://` is accepted only for `127.0.0.1` and `localhost` (tests). |
| `status` | no | `auto` | `auto`: success ping if the job is succeeding, `/fail` ping if it failed or was cancelled. `success` or `fail` force one; `failure` and `cancelled` also mean `fail`, so `${{ job.status }}` works. |
| `timeout` | no | `10` | Seconds allowed for each attempt, 1 to 300. |
| `retries` | no | `5` | Retries on transient errors (timeouts, refused connections, HTTP 429 and 5xx), 0 to 20. |
| `fail-on-error` | no | `false` | `true` fails the step when the ping can't be sent. Invalid inputs always fail the step. |

## Outputs

| Output | Description |
|---|---|
| `kind` | The ping that was attempted: `success` or `fail`. |
| `sent` | `true` if Picokoi accepted the ping, `false` otherwise. |

## How Picokoi decides

| State | Meaning |
|---|---|
| **Up** | The last ping arrived on time. |
| **Late** | The expected time passed; the check is inside its grace window. |
| **Down** | The deadline passed with no ping, or a `/fail` ping arrived. You get an alert, and another on recovery. |
| **Unknown** | Picokoi itself was degraded while your ping was due. Instead of firing a false **Down** alert for a ping it may have missed, Picokoi marks the window **Unknown** and resumes on the next clean period. Its outages are listed at [picokoi.com/status](https://picokoi.com/status). |

Free accounts get up to 20 checks and 20 event sources. Docs: [picokoi.com/help](https://picokoi.com/help).

## Security

- The ping URL reaches the script only through an environment variable, never through text interpolated into `run:`.
- The URL, its `/fail` variant and the token are registered with `::add-mask::` before any other output.
- `timeout` and `retries` must be whole numbers, and the URL must be `https://`, so no input can inject shell code or downgrade to plain HTTP.
- curl's own output is discarded; its error message is scrubbed of the URL before it is printed.

## Development

```bash
bash tests/run.sh   # needs bash, curl and python3; runs ping.sh against a local listener
```

CI (`.github/workflows/test.yml`) runs the same tests on Ubuntu and macOS and exercises the action itself with `uses: ./`.

## License

MIT. The action is open source; the Picokoi service is operated by Picokoi.
