# Picokoi Notify

*Formerly "Picokoi Heartbeat Ping". `uses: AbelNavarro/picokoi-ping-action@v1` is unchanged.*

Get told when a GitHub Actions workflow fails, by email, Slack, Discord, Microsoft Teams, Telegram or a signed webhook, through [Picokoi](https://picokoi.com). Pick the mode by **how the workflow is triggered**:

| Your workflow runs on | Input | Picokoi object | You hear about |
|---|---|---|---|
| `push`, `pull_request`, `release`, `workflow_dispatch`: most CI | `event-url` | **event source** | each failed build, with the branch, commit and a link to the run (or every build, with `notify-on: always`) |
| `schedule` (nightly jobs, syncs, backups) | `ping-url` | **heartbeat check** | a failed run, **and** a run that never happened (workflow broken, disabled, or never started by GitHub) |

A heartbeat check expects a ping on a schedule, so don't use `ping-url` in a workflow that only runs on push: every quiet week would look like an outage.

- Composite action: plain `bash` + `curl`, no Node.js runtime, starts instantly on `ubuntu-latest` and `macos-latest`.
- URLs never appear in your logs: they are masked before anything else runs, passed through `env` only, and scrubbed from curl's error messages.
- A network blip to Picokoi does not fail your job unless you set `fail-on-error: true`.

## Quickstart: builds on push and pull requests (`event-url`)

### 1. Get an event URL

With an account: sign in at [picokoi.com](https://picokoi.com), open **Events**, create an event source (for example `github-ci`) and copy its event URL. An agent with the Picokoi MCP server uses `create_event_source`.

Without an account, from a terminal:

```bash
curl -sS https://picokoi.com/v1/trial/event-sources -d '{"name":"github-ci"}'
```

The answer holds `event_url` (shown only once) and `claim_url`. Trial sources store events but notify no one until you open `claim_url` and sign in with Google or GitHub; the event URL stays the same.

### 2. Store it as a secret and add the step

```bash
gh secret set PICOKOI_EVENT_URL   # paste the event URL when asked
```

Put the action last in the job, with `if: always()` so it also runs after a failed step:

```yaml
name: CI

on:
  push:
  pull_request:

jobs:
  test:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v5
      - run: make test

      - uses: AbelNavarro/picokoi-ping-action@v1
        if: always()
        with:
          event-url: ${{ secrets.PICOKOI_EVENT_URL }}
```

A failed build sends one event titled `<workflow> failed: owner/repo (branch)` (here `CI failed: …`) with level `error`, the commit, trigger and job, and a link to the run. Successful builds send nothing; add `notify-on: always` to hear about every build.

To check the setup without breaking a build, let manual runs always send: add `workflow_dispatch:` to `on:`, set `notify-on: ${{ github.event_name == 'workflow_dispatch' && 'always' || 'failure' }}`, and run `gh workflow run <workflow file>` once. Each job sends at most one event per run attempt (Picokoi drops repeats of the same retry key), so matrix legs of one job share it; pass `dedup-key: run-${{ github.run_id }}-${{ strategy.job-index }}` for one per leg. Pull requests from forks get no secrets: there the step skips with a warning instead of failing your build.

## Quickstart: scheduled workflows (`ping-url`)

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

## More examples (heartbeat checks)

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

The same `event-url` mode reports deploys: `notify-on: always` in the deploy job sends `Deploy passed: owner/repo (main)` or `Deploy failed: ...`, with your own `title` and `message` if you prefer. See the [deploy notification recipe](https://picokoi.com/recipes/deploy-notification) and [picokoi.com/notifications](https://picokoi.com/notifications).

## Inputs

Set exactly one of `ping-url` and `event-url`.

| Input | Default | Description |
|---|---|---|
| `event-url` | | Push, pull request and other triggered workflows: an event source's URL, `https://ping.picokoi.com/e/pke_<token>`. Pass it from a secret. |
| `ping-url` | | Scheduled workflows: a heartbeat check's ping URL, `https://ping.picokoi.com/<token>`. Pass it from a secret. |
| `status` | `auto` | The job's result. `auto` reads `job.status`. `success` or `fail` force one; `failure` and `cancelled` are accepted too, so `${{ job.status }}` works. With `ping-url`, anything but success sends `/fail`. |
| `notify-on` | `failure` | `event-url` only: `failure` sends an event only when the job failed (not when it succeeded or was cancelled); `always` sends one after every run, with level `success`, `error` or `warning` (cancelled). |
| `title` | | `event-url` only: the event title, up to 200 characters. Default `<workflow> failed: <owner/repo> (<branch>)`; on pull requests `(<branch>, PR #<number>)`. |
| `message` | | `event-url` only: the event message, up to 4,000 characters. Default: repository, branch, commit, trigger and job. |
| `dedup-key` | | `event-url` only: retry key (1-128 of `A-Z a-z 0-9 . _ : @ / -`); repeats within 24 hours are dropped. Default `gha-<run id>-<attempt>-<job>`. |
| `timeout` | `10` | Seconds allowed for each attempt, 1 to 300. |
| `retries` | `5` | Retries on transient errors (timeouts, refused connections, HTTP 429 and 5xx), 0 to 20. |
| `fail-on-error` | `false` | `true` fails the step when Picokoi can't be reached. Invalid inputs always fail the step. |

`http://` URLs are accepted only for `127.0.0.1` and `localhost` (tests). A ping URL in `event-url`, or an event URL in `ping-url`, fails the step with a message saying which input it belongs in.

## Outputs

| Output | Description |
|---|---|
| `kind` | `ping-url`: the ping that was attempted, `success` or `fail`. `event-url`: the job's result, `success`, `failure` or `cancelled`. |
| `sent` | `true` if Picokoi accepted the ping or event, `false` otherwise (also when `notify-on: failure` skipped a successful job). |

Events also carry `data` for webhooks: `repository`, `ref`, `sha`, `workflow`, `job`, `event`, `actor`, `run_id`, `run_attempt` and `status`.

## How Picokoi decides (heartbeat checks)

| State | Meaning |
|---|---|
| **Up** | The last ping arrived on time. |
| **Late** | The expected time passed; the check is inside its grace window. |
| **Down** | The deadline passed with no ping, or a `/fail` ping arrived. You get an alert, and another on recovery. |
| **Unknown** | Picokoi itself was degraded while your ping was due. Instead of firing a false **Down** alert for a ping it may have missed, Picokoi marks the window **Unknown** and resumes on the next clean period. Its outages are listed at [picokoi.com/status](https://picokoi.com/status). |

Free accounts get up to 20 checks and 20 event sources. Docs: [picokoi.com/help](https://picokoi.com/help).

## Security

- The ping or event URL reaches the script only through an environment variable, never through text interpolated into `run:`.
- The URL, its `/fail` variant and the token are registered with `::add-mask::` before any other output.
- Event titles, messages and `data` are built as escaped JSON; workflow, branch and commit names can't break out of their strings.
- `timeout` and `retries` must be whole numbers, and the URL must be `https://`, so no input can inject shell code or downgrade to plain HTTP.
- curl's own output is discarded; its error message is scrubbed of the URL before it is printed.

## Development

```bash
bash tests/run.sh   # needs bash, curl and python3; runs ping.sh (both modes) against a local listener
```

CI (`.github/workflows/test.yml`) runs the same tests on Ubuntu and macOS and exercises the action itself with `uses: ./`.

## License

MIT. The action is open source; the Picokoi service is operated by Picokoi.
