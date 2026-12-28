#!/bin/bash
# Tests of the scripts beside it, without the runner and the Studio: the choice of the machine and the runner's gate, with
# made-up events (ui.yml runs these on Linux); on a Mac also the clean-up and the installation, in a folder of their own.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd -P)
T=$(cd "$(mktemp -d)" && pwd -P)
trap 'rm -rf "$T"' EXIT
failed=0
check() { # <what> <got> <wanted, a pattern>
  # shellcheck disable=SC2053
  if [[ $2 == $3 ]]; then echo "ok   $1"; else echo "FAIL $1: got '$2', wanted '$3'"; failed=1; fi
}
unset GITHUB_STEP_SUMMARY
me=okohlbacher here=okohlbacher/VerSE-gui

# --- choose.sh: event, input, variable, repository, actor, triggering actor, head repository and author -> machine
choice() {
  local got
  : >"$T/output"
  if EVENT=$1 WANT=$2 VARIABLE=$3 REPO=$4 ACTOR=$5 TRIGGERING=$6 HEAD_REPO=${7:-} AUTHOR=${8:-} GITHUB_OUTPUT=$T/output \
    bash "$HERE/choose.sh" >/dev/null; then
    case "$(cat "$T/output")" in
      'runs-on=["self-hosted", "macOS", "ARM64", "studio-verse"]') got=studio ;;
      'runs-on="macos-15"') got=github ;;
      *) got="? $(cat "$T/output")" ;;
    esac
  else
    got=fails
  fi
  check "choice: $*" "$got" "$want"
}
want=studio
choice push '' '' $here $me $me
choice push '' studio $here $me $me
choice workflow_dispatch default '' $here $me $me
choice workflow_dispatch studio github $here $me $me
choice pull_request '' '' $here $me $me $here $me
want=github
choice push '' github $here $me $me
choice push '' elsewhere $here $me $me
choice workflow_dispatch github studio $here $me $me
choice workflow_dispatch default github $here $me $me
choice push '' '' someone/VerSE-gui someone someone
choice push '' studio someone/VerSE-gui $me $me
choice push '' '' $here someone $me
choice push '' '' $here $me someone
choice push '' '' $here 'github-actions[bot]' 'github-actions[bot]'
choice pull_request '' '' $here $me $me someone/VerSE-gui someone
choice pull_request '' '' $here $me $me someone/VerSE-gui $me
choice pull_request '' '' $here $me $me $here someone
choice pull_request '' '' $here $me $me '' ''
choice pull_request '' studio $here someone someone someone/VerSE-gui someone
choice pull_request_target '' '' $here $me $me $here $me
choice schedule '' '' $here $me $me
want=fails
choice workflow_dispatch studio '' $here someone someone
choice workflow_dispatch studio '' $here $me someone
choice workflow_dispatch studio '' someone/VerSE-gui someone someone

# --- job-started.sh, below a stand-in for the runner's worker, which has to die with a refused job
R=$T/runner
mkdir -p "$R/hooks" # (no _work: clean.sh does nothing here)
cp "$HERE/job-started.sh" "$HERE/clean.sh" "$R/hooks/"
cat >"$T/job" <<'EOF'
bash "$1/hooks/job-started.sh" >"$1/said" 2>&1
echo "hook $?, then the steps" >"$1/result"
EOF
cp /bin/bash "$T/Runner.Worker"
worker() { # (macOS does not run a copy of its bash, but shows the name a program is given)
  if [ "$(uname -s)" = Darwin ]; then (exec -a "$T/Runner.Worker" /bin/bash "$T/job" "$R"); else "$T/Runner.Worker" "$T/job" "$R"; fi
}
event() { # <repository> <sender> [more of the payload]
  echo "{\"repository\": {\"full_name\": \"$1\"}, \"sender\": {\"login\": \"$2\"}${3:+, $3}}" >"$T/event.json"
}
head() { echo "\"pull_request\": {\"user\": {\"login\": \"$2\"}, \"head\": {\"repo\": {\"full_name\": \"$1\"}}}"; }
gate() { # <what> <accepted | words of the refusal> [NAME=value]...: a push to main, with these changes
  local what=$1 wanted=$2 status=0 got
  shift 2
  rm -rf "$R/result" "$R/_diag"
  # (the shell reports the killed stand-in)
  {
    (
      export GITHUB_REPOSITORY=$here GITHUB_ACTOR=$me GITHUB_TRIGGERING_ACTOR=$me GITHUB_EVENT_NAME=push
      export GITHUB_WORKFLOW_REF=$here/.github/workflows/desktop.yml@refs/heads/main GITHUB_EVENT_PATH=$T/event.json
      for change; do export "${change?}"; done
      worker
    )
    status=$?
  } 2>/dev/null
  got="$(cat "$R/result" 2>/dev/null || echo 'no step') / $status / $(cat "$R/_diag/hooks.log")"
  if [ "$wanted" = accepted ]; then
    check "gate: $what" "$got" 'hook 0, then the steps / 0 / * accepted: *'
  else
    check "gate: $what" "$got" "no step / 137 / * REFUSED: *$wanted*"
  fi
}
workflow=$here/.github/workflows
event $here $me
gate 'a push to main' accepted
gate 'another repository' repository GITHUB_REPOSITORY=someone/VerSE-gui
gate "someone's push" actor GITHUB_ACTOR=someone
gate 'started again by someone' 'triggering actor' GITHUB_TRIGGERING_ACTOR=someone
gate 'no actor' actor GITHUB_ACTOR=
gate 'another workflow' workflow "GITHUB_WORKFLOW_REF=$workflow/ui.yml@refs/heads/main"
gate 'the workflow of a fork' workflow GITHUB_WORKFLOW_REF=someone/VerSE-gui/.github/workflows/desktop.yml@refs/heads/main
gate 'a tag' event "GITHUB_WORKFLOW_REF=$workflow/desktop.yml@refs/tags/desktop-native-v1.0.0"
gate 'a push to a branch' event "GITHUB_WORKFLOW_REF=$workflow/desktop.yml@refs/heads/other"
gate 'another event' event GITHUB_EVENT_NAME=schedule
gate 'pull_request_target' event GITHUB_EVENT_NAME=pull_request_target
gate 'no payload' payload GITHUB_EVENT_PATH=/nowhere
event someone/VerSE-gui $me
gate 'the payload of another repository' 'event of the repository'
event $here someone
gate 'another sender' sender
echo 'no JSON' >"$T/event.json"
gate 'an unreadable payload' repository
dispatch=(GITHUB_EVENT_NAME=workflow_dispatch "GITHUB_WORKFLOW_REF=$workflow/desktop.yml@refs/heads/other")
event $here $me '"inputs": {"macos_runner": "default"}'
gate 'a manual run on a branch' accepted "${dispatch[@]}"
event $here $me '"inputs": null'
gate 'a manual run without inputs' accepted "${dispatch[@]}"
event $here $me '"inputs": {"macos_runner": "github"}'
gate "a manual run for GitHub's runners" "GitHub's runners" "${dispatch[@]}"
pull=(GITHUB_EVENT_NAME=pull_request "GITHUB_WORKFLOW_REF=$workflow/desktop.yml@refs/pull/7/merge")
event $here $me "$(head $here $me)"
gate 'an own pull request' accepted "${pull[@]}"
event $here $me "$(head someone/VerSE-gui someone)"
gate "a fork's pull request" 'pull request from' "${pull[@]}"
event $here $me "$(head $here someone)"
gate "someone's pull request from a branch here" 'pull request of' "${pull[@]}"
event $here $me '"pull_request": {"user": {"login": "okohlbacher"}, "head": {"repo": null}}'
gate 'a pull request of a deleted fork' 'pull request from' "${pull[@]}"

[ "$(uname -s)" = Darwin ] || { [ "$failed" = 0 ] && echo passed; exit "$failed"; }

# --- clean.sh
unset -f head
work=$R/_work/VerSE-gui/VerSE-gui
mkdir -p "$work/.git" "$work/a b" "$R"/{tmp/x,_diag,_work/_temp} "$R/_work/_tool/node" \
  "$R"/home/{.npm,.rustup,build-tools,.config,.cargo/{bin,registry,git},Library/{Preferences,Keychains,WebKit}} "$T/outside"
touch "$R"/home/{.zshrc,.npmrc,.cargo/config.toml} "$R/_work/_temp/event.json"
(cd "$work/a b" && exec sleep 300) &
ends=$!
# (takes no notice of SIGTERM)
(cd "$R/tmp/x" && trap '' TERM && exec sleep 300) &
stays=$!
(cd "$T/outside" && exec sleep 300) &
other=$!
for image in "$R/tmp/in" "$T/outside/out"; do
  hdiutil create -quiet -size 2m -fs HFS+ -volname test "$image.dmg"
  mkdir -p "$T/mount-${image##*/}"
  hdiutil attach -quiet -nobrowse -mountpoint "$T/mount-${image##*/}" "$image.dmg"
done
in_home() { HOME=$R/home "$@"; }
keychain=$R/_work/_temp/signing.keychain-db
in_home security create-keychain -p x "$keychain"
in_home security list-keychains -d user -s "$keychain"
touch "$keychain.search-list"
bash "$R/hooks/clean.sh" >/dev/null 2>&1
check 'clean: ends with 0' $? 0
alive() { if kill -0 "$1" 2>/dev/null; then echo yes; else echo no; fi; }
check 'clean: a process in the workspace is stopped' "$(alive $ends)" no
check 'clean: one that ignores SIGTERM too' "$(alive $stays)" no
check 'clean: a process elsewhere goes on' "$(alive $other)" yes
kill $other
wait $other 2>/dev/null
mounted() { mount | grep -c "$T/mount-$1 "; }
check "clean: the job's disk image is detached" "$(mounted in)" 0
check 'clean: an image elsewhere is not' "$(mounted out)" 1
hdiutil detach -quiet "$T/mount-out"
check "clean: the job's keychain is gone" "$(ls "$R/_work/_temp")" event.json
check 'clean: and out of the search list' "$(in_home security list-keychains -d user | grep -c signing)" 0
check 'clean: the workspace is empty' "$(ls -A "$work")" ''
check 'clean: the temporary folder is empty' "$(ls -A "$R/tmp")" ''
check 'clean: what stays of the home' "$(cd "$R/home" && find . -mindepth 1 ! -name '*.plist' | LC_ALL=C sort | tr '\n' ' ')" \
  './.cargo ./.cargo/bin ./.cargo/registry ./.npm ./.rustup ./Library ./Library/Keychains ./Library/Preferences ./build-tools '
check 'clean: the tools stay' "$(ls "$R/_work/_tool")" node
rm -rf "$R/home/Library" "$R/tmp"
bash "$R/hooks/clean.sh" >/dev/null 2>&1
check 'clean: folders a job has removed are back' "$(cd "$R/home/Library" && echo * && cd ../../tmp && echo tmp)" $'Keychains Preferences\ntmp'

# --- install.sh, with stand-ins for GitHub's runner, launchctl and the archive's SHA-256
home=$T/home
bin=$T/bin
log=$T/log
mkdir -p "$home/gh-runners/other" "$home/Library/LaunchAgents" "$bin" "$T/archive/bin"
cat >"$T/archive/config.sh" <<'EOF'
#!/bin/bash
cd "$(dirname "$0")"
echo "config.sh $* [token: $ACTIONS_RUNNER_INPUT_TOKEN]" >>"$LOG"
if [ "$1" = remove ]; then rm .runner; exit; fi
echo "HOME=wrong" >.env
echo "/wrong" >.path
printf '\357\273\277{"agentName": "mac-studio-verse", "gitHubUrl": "https://github.com/okohlbacher/VerSE-gui"}' >.runner
EOF
cat >"$T/archive/svc.sh" <<'EOF'
#!/bin/bash
echo "svc.sh $*" >>"$LOG"
plist=$HOME/Library/LaunchAgents/actions.runner.okohlbacher-VerSE-gui.mac-studio-verse.plist
[ ! -f "$plist" ] || exit 1
sed "s@{{RunnerRoot}}@$PWD@g; s/{{[A-Za-z]*}}/x/g" "$GITHUB_ACTIONS_RUNNER_SERVICE_TEMPLATE" >"$plist"
EOF
echo '#!/bin/bash' >"$T/archive/bin/Runner.Listener"
cat >"$bin/launchctl" <<'EOF'
#!/bin/bash
case "$1 $2" in
  "print "*/*/*) [ -f "$LOG.loaded" ] && echo "	state = running" ;;
  "print "*) ;;
  "bootstrap "*) echo "launchctl $1" >>"$LOG"; touch "$LOG.loaded" ;;
  "bootout "*) echo "launchctl $1" >>"$LOG"; rm "$LOG.loaded" ;;
esac
EOF
cat >"$bin/shasum" <<'EOF'
#!/bin/bash
cat
exit "${SHASUM:-0}"
EOF
cat >"$bin/security" <<'EOF'
#!/bin/bash
echo "SHA-1 hash: ${G2-5B45F61068B29FCC8FFFF1A7E99B78DA9E9C4635}"
EOF
chmod +x "$T/archive"/*.sh "$T/archive/bin/Runner.Listener" "$bin"/*
archive=$home/gh-runners/actions-runner-osx-arm64-$(sed -n 's/^VERSION=//p' "$HERE/install.sh").tar.gz
tar -czf "$archive" -C "$T/archive" .
V=$home/gh-runners/VerSE-gui.noindex
plist=$home/Library/LaunchAgents/actions.runner.okohlbacher-VerSE-gui.mac-studio-verse.plist
installer() { : >"$log"; HOME=$home LOG=$log PATH=$bin:$PATH bash "$HERE/install.sh" "$@" >"$T/said" 2>&1; }
before=$(cd "$home" && find . | sort)
installer --dry-run </dev/null
check 'install: a dry run ends with 0' $? 0
check 'install: and changes nothing' "$(cd "$home" && find . | sort)" "$before"
SHASUM=1 installer <<<SECRET
check 'install: another archive is refused' "$? $(cat "$log") $(tail -n 1 "$T/said")" '1  error: *is not the published runner*'
G2='' installer <<<SECRET
check "install: without Apple's intermediate" "$? $(cat "$log") $(tail -n 1 "$T/said")" "1  error: no keychain has Apple's*"
installer </dev/null
check 'install: no token' "$? $(cat "$log")" '1 '
installer <<<SECRET
check 'install: ends with 0' $? 0
check 'install: its steps' "$(tr '\n' ';' <"$log")" 'config.sh --unattended --replace --url https://github.com/okohlbacher/VerSE-gui --name mac-studio-verse --labels studio-verse --work _work \[token: SECRET\];svc.sh install;launchctl bootstrap;'
check 'install: the home of the jobs' "$(grep ^HOME= "$V/.env")" "HOME=$V/home"
check 'install: the token is not kept or shown' "$(grep -rl SECRET "$V" "$T/said")" ''
check 'install: the PATH of the jobs' "$(cat "$V/.path")" "$V/shims:$V/home/.cargo/bin:/usr/bin:/bin:/usr/sbin:/sbin"
check 'install: the hooks' "$(diff "$HERE/clean.sh" "$V/hooks/clean.sh" && diff "$HERE/job-started.sh" "$V/hooks/job-started.sh" && echo same)" same
check 'install: the service' "$(/usr/libexec/PlistBuddy -c 'Print :Nice' -c 'Print :ProgramArguments:0' "$plist" | tr '\n' ' ')" "10 $V/runsvc.sh "
first=$(cd "$home" && find . | sort)
installer </dev/null
check 'install: again, without a token' "$? $(tr '\n' ';' <"$log")" '0 launchctl bootout;svc.sh install;launchctl bootstrap;'
check 'install: again, the same files' "$(cd "$home" && find . | sort)" "$first"
mkdir -p "$V/bin"
(exec -a "$V/bin/Runner.Worker" /bin/bash -c 'sleep 300; :' spawnclient) &
job=$!
sleep 1
for option in --stop --uninstall ''; do
  # shellcheck disable=SC2086
  installer $option </dev/null
  check "install: '$option' waits for a running job" "$? $(cat "$log") $(tail -n 1 "$T/said")" '1  error: a job is running*'
done
pkill -P $job
kill $job 2>/dev/null
wait $job 2>/dev/null
installer --stop
check 'install: --stop' "$? $(cat "$log")" '0 launchctl bootout'
installer --start
check 'install: --start' "$? $(cat "$log")" '0 launchctl bootstrap'
installer --uninstall --dry-run </dev/null
check 'install: a dry run of --uninstall' "$? $(cat "$log") $(cd "$home" && find . | sort)" "0  $first"
installer --uninstall <<<SECRET
check 'install: --uninstall' "$? $(tr '\n' ';' <"$log")" '0 launchctl bootout;config.sh remove \[token: SECRET\];'
check 'install: nothing is left' "$(cd "$home" && find . | sort)" "$before"

if [ "$failed" = 0 ]; then echo passed; fi
exit "$failed"
