#!/bin/bash
# Removes what a job left on the Mac Studio: ACTIONS_RUNNER_HOOK_JOB_COMPLETED (install.sh), after a job's last step, and
# from job-started.sh before the next one, for a job that was cut short with its runner. Never fails a job.
#
# In the runner's folder stay the toolchains and downloads that the next job takes again: node, Rust, crates, npm packages,
# the build tools of OpenMS; all of them go when they outgrow 25 GB. Nothing outside that folder is touched, but processes
# the job started from it and disk images that lie in it.
set +eu +o pipefail # (the runner starts hooks with -e)
R=$(cd "$(dirname "$0")/.." && pwd -P) # the runner's folder: this is <runner>/hooks/clean.sh
[ -d "$R/_work" ] && [ -d "$R/home" ] || exit 0
cd / || exit 0 # (below, a process with its working folder in the job's folders is one the job left)
# security(1) keeps the jobs' keychain search list below HOME, and without a word nowhere when Library/Preferences is missing
export HOME=$R/home
mkdir -p "$R/tmp" "$HOME/Library"/{Preferences,Keychains}
log() { echo "$(date -u +%FT%TZ) run ${GITHUB_RUN_ID:-?} job ${GITHUB_JOB:-?}: $*" >>"$R/_diag/hooks.log"; }
workspace=$R/_work/VerSE-gui/VerSE-gui # (fixed: a step can change GITHUB_WORKSPACE)

# Processes of this account whose program or working folder is in the job's folders, but for this hook and what runs it
spare=$$ p=$$
while p=$(ps -o ppid= -p "$p" | tr -d ' ') && [ "${p:-0}" -gt 1 ]; do spare="$spare $p"; done
leftovers() {
  /usr/sbin/lsof -w -n -P -a -u "$(id -u)" -d cwd,txt -F pcn 2>/dev/null \
    | SPARE=$spare FOLDERS="$workspace:$R/home:$R/tmp" /usr/bin/awk '
      BEGIN {
        n = split(ENVIRON["SPARE"], pids, " "); for (i = 1; i <= n; i++) skip[pids[i]] = 1
        folders = split(ENVIRON["FOLDERS"], folder, ":")
      }
      { value = substr($0, 2) }
      /^p/ { pid = value }
      /^c/ { name = value }
      /^n/ && !(pid in skip) { for (i = 1; i <= folders; i++) if (index(value "/", folder[i] "/") == 1) found[pid] = name }
      END { for (pid in found) print pid, found[pid] }'
}
for signal in TERM KILL; do
  left=$(leftovers)
  [ -n "$left" ] || break
  log "SIG$signal to leftover processes: $(tr '\n' ' ' <<<"$left")"
  while read -r pid _; do kill "-$signal" "$pid" 2>/dev/null; done <<<"$left"
  for _ in 1 2 3 4 5; do
    [ -n "$(leftovers)" ] || break
    sleep 1
  done
done

# Disk images that lie in the runner's folder, wherever they are mounted (Tauri mounts its own below /private/tmp). With a
# time limit: hdiutil has been seen to hang for good, and a hook has no limit of its own
bounded() { /usr/bin/perl -e 'alarm shift; exec @ARGV' "$@"; }
bounded 60 hdiutil info | FOLDER="$R/" /usr/bin/awk '
  /^image-path/ { inside = index(substr($0, index($0, ": ") + 2), ENVIRON["FOLDER"]) == 1 }
  inside && /^\/dev\/disk[0-9]+[ \t]/ { print $1; inside = 0 }' | while read -r disk; do
  bounded 60 hdiutil detach "$disk" -force >/dev/null 2>&1
  log "detached a disk image: $disk, $?"
done

# The job's keychains (sign-macos.sh), of which the search list and the default are in the runner's own home
lists=()
found=
while IFS= read -r k; do
  case "$k" in '') ;; "$R"/*) found=1 ;; *) lists+=("$k") ;; esac
done < <(security list-keychains -d user | sed -e 's/^ *"//' -e 's/"$//')
[ -z "$found" ] || { security list-keychains -d user -s ${lists[@]+"${lists[@]}"}; log "a job's keychain was in the search list"; }
for k in "$R"/_work/_temp/*.keychain-db; do
  [ -e "$k" ] || continue
  security delete-keychain "$k"
  rm -f "$k"
  log "a job's keychain was left: ${k##*/}"
done
rm -f "$R"/_work/_temp/*.search-list

# Files: the workspace, the temporary folder, and of the home all but the toolchains and downloads (no shell's, npm's,
# cargo's or git's settings pass from one job to the next)
empty() { # <folder> <name to keep>...: deletes what else is in the folder
  local folder=$1 keep=()
  shift
  [ -d "$folder" ] || return
  for name; do keep+=(! -name "$name"); done
  find "$folder" -mindepth 1 -maxdepth 1 ${keep[@]+"${keep[@]}"} -exec rm -rf {} +
}
empty "$workspace"
empty "$R/tmp"
empty "$R/home" .cargo .rustup .npm build-tools Library
empty "$R/home/.cargo" bin registry
empty "$R/home/Library" Preferences Keychains
kept=$(du -sk "$R/home" "$R/_work/_tool" 2>/dev/null | awk '{ sum += $1 } END { print int(sum / 1024) }')
if [ "$kept" -gt 25600 ]; then
  rm -rf "$R"/home/{.cargo,.rustup,.npm,build-tools} "$R/_work/_tool"
  log "toolchains and downloads outgrew 25 GB: deleted"
fi
log "cleaned; toolchains and downloads: $kept MB; free: $(df -h "$R" | awk 'NR == 2 { print $4 }')"
exit 0
