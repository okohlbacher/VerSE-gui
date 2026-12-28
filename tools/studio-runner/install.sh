#!/bin/bash
# GitHub's runner on the Mac Studio for the macOS jobs of okohlbacher/VerSE-gui (native/README.md, "The Mac Studio").
#
#   install.sh [--dry-run]                installs it, or brings an installed one up to date (hooks, settings, service).
#                                         A first installation reads a registration token from its standard input
#   install.sh --stop | --start           pauses it, for example for timing measurements, and starts it again
#   install.sh --uninstall [--dry-run]    removes it; reads a removal token (without one, the entry on GitHub stays)
#
# Run on the Studio, in the account of its desktop. The tokens (valid for an hour) come from the owner's computer:
#   gh api -X POST repos/okohlbacher/VerSE-gui/actions/runners/registration-token --jq .token | ssh <studio> <folder>/install.sh
# (remove-token instead of registration-token for --uninstall).
#
# Everything lies in ~/gh-runners/VerSE-gui.noindex, but the service's file in ~/Library/LaunchAgents and its log in
# ~/Library/Logs. The jobs have a home, a temporary folder and a PATH of their own there, without Homebrew's: of it only zstd,
# which the caches of GitHub's own Macs are packed with. No other runner on the machine is touched.
set -euo pipefail

REPO=okohlbacher/VerSE-gui
NAME=mac-studio-verse
LABEL=studio-verse
# (the runner updates itself; the SHA-256 is the one in the release notes of actions/runner)
VERSION=2.338.2
SHA256=25a065af409ffa317ab4d5a3b614dd15fc9c40f2172bc1b35a1b1258e919a388

HERE=$(cd "$(dirname "$0")" && pwd -P)
BASE=$HOME/gh-runners
R=$BASE/VerSE-gui.noindex
ARCHIVE=$BASE/actions-runner-osx-arm64-$VERSION.tar.gz
SERVICE=actions.runner.${REPO/\//-}.$NAME
PLIST=$HOME/Library/LaunchAgents/$SERVICE.plist
DOMAIN=gui/$(id -u) # (the desktop's session, also from ssh: the start test shows a window)

die() { echo "error: $*" >&2; exit 1; }
what=install
dry=
for arg; do
  case "$arg" in
    --dry-run) dry=1 ;;
    --stop | --start | --uninstall) what=${arg#--} ;;
    *) die "usage: $0 [--stop | --start | --uninstall] [--dry-run]" ;;
  esac
done
run() { echo "+ $*"; [ -n "$dry" ] || "$@"; }
write() { # <file>: from the standard input
  echo "+ write $1"
  if [ -n "$dry" ]; then sed 's/^/    /'; else cat >"$1"; fi
}
token() { # sets token, from the standard input; it goes to config.sh in the environment, never as an argument
  token=
  [ -z "$dry" ] || { echo "(would read the $1 token from the standard input)"; return 0; }
  [ ! -t 0 ] || echo "The $1 token:" >&2
  IFS= read -r token || true
}
loaded() { launchctl print "$DOMAIN/$SERVICE" >/dev/null 2>&1; }
idle() { ! pgrep -f "^$R/bin[^ ]*/Runner.Worker " >/dev/null || die "a job is running on $NAME: try again when it has ended"; }
stop() {
  loaded || return 0
  idle
  run launchctl bootout "$DOMAIN/$SERVICE"
  [ -n "$dry" ] || for _ in $(seq 30); do loaded || return 0; sleep 1; done
  [ -n "$dry" ] || die "the service does not stop"
}
start() {
  loaded || run launchctl bootstrap "$DOMAIN" "$PLIST"
  [ -n "$dry" ] || { sleep 3; launchctl print "$DOMAIN/$SERVICE" | grep -E '^[[:space:]]*(state|pid) ='; }
}

[ "$(uname -s)/$(uname -m)" = Darwin/arm64 ] || die "this is no Mac with Apple silicon"
[ "$(id -u)" -ne 0 ] || die "run it as the account of the desktop, not as root"
launchctl print "$DOMAIN" >/dev/null 2>&1 || die "$(id -un) is not logged in at the Studio's desktop: the service runs there"

case "$what" in
  stop)
    stop
    echo "$NAME is stopped until --start or the next login. Its jobs wait, up to a day: MACOS_RUNNER=github sends new ones to GitHub."
    exit
    ;;
  start)
    [ -f "$PLIST" ] || die "$NAME is not installed"
    start
    exit
    ;;
  uninstall)
    [ -d "$R" ] || die "there is no $R"
    stop
    run rm -f "$PLIST" "$R/.service"
    if [ -f "$R/.runner" ]; then
      token removal
      if [ -n "$dry" ]; then
        echo "+ $R/config.sh remove (with the token in the environment)"
      elif [ -n "$token" ]; then
        ACTIONS_RUNNER_INPUT_TOKEN=$token "$R/config.sh" remove </dev/null
      else
        echo "no token: delete $NAME at https://github.com/$REPO/settings/actions/runners"
      fi
    fi
    run rm -rf "$R" "$HOME/Library/Logs/$SERVICE"
    exit
    ;;
esac

# --- what it needs of the machine
[ -x /usr/bin/jq ] || die "no /usr/bin/jq (macOS 15 or later has it)"
xcode-select -p >/dev/null || die "no Command Line Tools: xcode-select --install"
for tool in zstd zstdmt unzstd; do [ -x "/opt/homebrew/bin/$tool" ] || die "no /opt/homebrew/bin/$tool: brew install zstd"; done
# (codesign takes Apple's intermediate certificate from the account's keychain or the system's, not from a job's, as
# okohlbacher/FASTag's runner found; this is the SHA-1 of native/certs/DeveloperIDG2CA.cer)
security find-certificate -a -Z -c 'Developer ID Certification Authority' "$HOME/Library/Keychains/login.keychain-db" \
  /Library/Keychains/System.keychain 2>/dev/null | grep 5B45F61068B29FCC8FFFF1A7E99B78DA9E9C4635 >/dev/null \
  || die "no keychain has Apple's Developer ID intermediate (G2), without which nothing can be signed: security import DeveloperIDG2CA.cer -k ~/Library/Keychains/login.keychain-db (the file is in native/certs)"
stop

# --- the runner
run mkdir -p "$R"/{hooks,shims,tmp,_diag,_work} "$R/home/Library"/{Preferences,Keychains}
run chmod 700 "$R"
if [ ! -x "$R/bin/Runner.Listener" ]; then
  [ -f "$ARCHIVE" ] || run curl -fL --retry 3 -o "$ARCHIVE" \
    "https://github.com/actions/runner/releases/download/v$VERSION/${ARCHIVE##*/}"
  if [ -f "$ARCHIVE" ]; then
    shasum -a 256 -c - <<<"$SHA256  $ARCHIVE" || die "$ARCHIVE is not the published runner $VERSION: delete it and try again"
  fi
  run tar -xzf "$ARCHIVE" -C "$R"
fi
if [ -f "$R/.runner" ]; then
  [ "$(/usr/bin/jq -r '.agentName + " " + .gitHubUrl' "$R/.runner")" = "$NAME https://github.com/$REPO" ] \
    || die "$R is the runner of something else: $(/usr/bin/jq -r '.agentName + " " + .gitHubUrl' "$R/.runner")"
  echo "registered as $NAME"
else
  token registration
  if [ -n "$dry" ]; then
    echo "+ $R/config.sh --unattended --replace --url https://github.com/$REPO --name $NAME --labels $LABEL --work _work" \
      "(with the token in the environment)"
  else
    [ -n "$token" ] || die "no registration token on the standard input"
    ACTIONS_RUNNER_INPUT_TOKEN=$token "$R/config.sh" --unattended --replace --url "https://github.com/$REPO" \
      --name "$NAME" --labels "$LABEL" --work _work </dev/null
  fi
fi

# --- its hooks and the jobs' environment (after config.sh, which writes both files from the caller's)
for hook in job-started.sh clean.sh; do run install -m 755 "$HERE/$hook" "$R/hooks/$hook"; done
for tool in zstd zstdmt unzstd; do run ln -sfn "/opt/homebrew/bin/$tool" "$R/shims/$tool"; done
write "$R/.env" <<EOF
HOME=$R/home
TMPDIR=$R/tmp
LANG=en_US.UTF-8
ACTIONS_RUNNER_HOOK_JOB_STARTED=$R/hooks/job-started.sh
ACTIONS_RUNNER_HOOK_JOB_COMPLETED=$R/hooks/clean.sh
CARGO_BUILD_JOBS=12
COPYFILE_DISABLE=1
DOTNET_CLI_TELEMETRY_OPTOUT=1
EOF
write "$R/.path" <<<"$R/shims:$R/home/.cargo/bin:/usr/bin:/bin:/usr/sbin:/sbin"

# --- the service: svc.sh writes the LaunchAgent from the template here
run rm -f "$PLIST"
echo "+ $R/svc.sh install (with $HERE/actions.runner.plist.template)"
if [ -z "$dry" ]; then
  (cd "$R" && GITHUB_ACTIONS_RUNNER_SERVICE_TEMPLATE=$HERE/actions.runner.plist.template ./svc.sh install)
  plutil -lint -s "$PLIST"
fi
start
echo "$NAME ${dry:+(dry run: nothing changed)}: https://github.com/$REPO/settings/actions/runners; its log: $R/_diag/hooks.log"
