#!/bin/bash
# The gate of the Mac Studio's runner: ACTIONS_RUNNER_HOOK_JOB_STARTED (install.sh), before the first step of every job.
#
# The repository is public, and any branch, also a fork's, can name this runner's labels in its workflow. So the runner
# itself takes only jobs of okohlbacher/VerSE-gui's desktop.yml in runs that okohlbacher started, re-started and sent: a push
# to main, okohlbacher's own pull request from a branch of the repository, or a manual run on a branch. (Tags build nothing.)
#
# A refused job loses its worker (SIGKILL), so that none of its steps runs: a hook that only fails lets the job's
# `if: always()` and `if: failure()` steps run, and so does SIGTERM, which counts as a cancellation (found with
# okohlbacher/FASTag's runner, from which this gate is).
set -u
R=$(cd "$(dirname "$0")/.." && pwd -P) # the runner's folder: this is <runner>/hooks/job-started.sh
mkdir -p "$R/_diag"
log() { echo "$(date -u +%FT%TZ) run ${GITHUB_RUN_ID:-?} job ${GITHUB_JOB:-?}: $*" >>"$R/_diag/hooks.log"; }
deny() {
  log "REFUSED: $*"
  echo "::error title=Refused by the runner::$*. It takes only the owner's own runs of okohlbacher/VerSE-gui (native/README.md)."
  local p=$$ command
  while [ "${p:-0}" -gt 1 ]; do
    command=$(ps -o comm= -p "$p") || break
    case "$command" in
      *Runner.Worker)
        kill -KILL "$p"
        sleep 2
        exit 1
        ;;
    esac
    p=$(ps -o ppid= -p "$p" | tr -d ' ') || break
  done
  log "no Runner.Worker found to stop: always() steps of the refused job may run"
  exit 1
}

OWNER=okohlbacher
REPO=$OWNER/VerSE-gui
event=${GITHUB_EVENT_NAME:-}
workflow=${GITHUB_WORKFLOW_REF:-}
payload=${GITHUB_EVENT_PATH:-}
# (/usr/bin/jq is part of macOS since 15; a value that cannot be read is empty, and refused)
value() { /usr/bin/jq -r "$1 // \"\"" "$payload" 2>/dev/null; }

[ "${GITHUB_REPOSITORY:-}" = "$REPO" ] || deny "repository '${GITHUB_REPOSITORY:-}'"
[ "${GITHUB_ACTOR:-}" = "$OWNER" ] || deny "actor '${GITHUB_ACTOR:-}'"
[ "${GITHUB_TRIGGERING_ACTOR:-}" = "$OWNER" ] || deny "triggering actor '${GITHUB_TRIGGERING_ACTOR:-}'"
[ "${workflow%%@*}" = "$REPO/.github/workflows/desktop.yml" ] || deny "workflow '$workflow'"
case "$event:${workflow#*@}" in
  push:refs/heads/main | pull_request:refs/pull/*/merge | workflow_dispatch:refs/heads/*) ;;
  *) deny "event '$event' on '${workflow#*@}'" ;;
esac
[ -r "$payload" ] || deny "no event payload"
[ "$(value .repository.full_name)" = "$REPO" ] || deny "event of the repository '$(value .repository.full_name)'"
[ "$(value .sender.login)" = "$OWNER" ] || deny "event sender '$(value .sender.login)'"
case "$event" in
  pull_request)
    [ "$(value .pull_request.head.repo.full_name)" = "$REPO" ] \
      || deny "pull request from '$(value .pull_request.head.repo.full_name)'"
    # (a label or a reopening by the owner does not bring someone else's code here)
    [ "$(value .pull_request.user.login)" = "$OWNER" ] || deny "pull request of '$(value .pull_request.user.login)'"
    ;;
  workflow_dispatch) [ "$(value .inputs.macos_runner)" != github ] || deny "a run for GitHub's runners" ;;
esac
log "accepted: $event, $workflow, attempt ${GITHUB_RUN_ATTEMPT:-?}"

# what a job that was cut short left
exec /bin/bash "$R/hooks/clean.sh"
