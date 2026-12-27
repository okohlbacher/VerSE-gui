#!/bin/bash
# Where the macOS jobs of a run go (desktop.yml, job macos-runner): to the owner's Mac Studio, a self-hosted runner, or to
# GitHub's macos-15. Writes the jobs' runs-on, as JSON, to $GITHUB_OUTPUT.
#
# The input macos_runner of a manual run decides (github or studio), else the repository variable MACOS_RUNNER, else it is
# the Studio. The Studio takes only runs of this repository that its owner started, and re-started: a push, a manual run, or
# a pull request the owner opened from a branch of the repository. All others go to GitHub's runners; a manual run that asks
# for the Studio and may not have it fails. The runner checks the same itself (job-started.sh), whatever a branch says here.
#
# Variables: EVENT, WANT (the input), VARIABLE, REPO, ACTOR, TRIGGERING; HEAD_REPO and AUTHOR of a pull request.
set -euo pipefail

OWNER=okohlbacher
REPOSITORY=$OWNER/VerSE-gui

case "${WANT:-default}" in
  github | studio) want=$WANT why="the input macos_runner" ;;
  *) want=${VARIABLE:-studio} why="the variable MACOS_RUNNER (${VARIABLE:-not set})" ;;
esac
case "$want" in
  github | studio) ;;
  *)
    echo "::warning::MACOS_RUNNER is '$want', neither github nor studio: GitHub's runner"
    want=github
    ;;
esac

refused=
if [ "$want" = studio ]; then
  if [ "$REPO" != "$REPOSITORY" ]; then
    refused="$REPO has no Studio"
  elif [ "$ACTOR" != "$OWNER" ] || [ "$TRIGGERING" != "$OWNER" ]; then
    refused="started by $ACTOR, triggered by $TRIGGERING"
  else
    case "$EVENT" in
      push | workflow_dispatch) ;;
      pull_request)
        [ "${HEAD_REPO:-}" = "$REPOSITORY" ] && [ "${AUTHOR:-}" = "$OWNER" ] \
          || refused="a pull request of ${AUTHOR:-?} from ${HEAD_REPO:-?}"
        ;;
      *) refused="the event $EVENT" ;;
    esac
  fi
fi
if [ -n "$refused" ]; then
  [ "${WANT:-}" != studio ] || { echo "::error::Not on the Studio: $refused"; exit 1; }
  want=github why=$refused
fi

case "$want" in
  studio) labels='["self-hosted", "macOS", "ARM64", "studio-verse"]' ;;
  github) labels='"macos-15"' ;;
esac
echo "runs-on=$labels" >>"$GITHUB_OUTPUT"
echo "macOS jobs: $want ($why)" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
