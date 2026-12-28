#!/bin/bash
# Checks that what is built on a Mac of a newer macOS runs on the oldest macOS that the app names (minimumSystemVersion in
# src-tauri/tauri.macos.conf.json, 15.0):
#
#   macos-floor.sh <folder>        every Mach-O file below it: a bundled VerSE, or VerSE.app
#
# - No file asks for a newer macOS: one library that does, and VerSE does not start there.
# - No file imports from the system what that macOS may not have. A library that finds a function in the newer SDK and
#   calls it without asking gets a weak import (for example strchrnul, new in macOS 15.4), and an older macOS ends the
#   program at the call. ALLOWED are functions that every supported macOS has, or whose callers ask first. Microsoft's .NET
#   runtime (dotnet/) is not built here.
set -euo pipefail

[ "$#" -eq 1 ] && [ -d "$1" ] || { echo "usage: $0 <folder>" >&2; exit 2; }
CONFIG=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)/src-tauri/tauri.macos.conf.json
MACOS=$(plutil -extract bundle.macOS.minimumSystemVersion raw "$CONFIG")
# (libomp's; the last two are how __builtin_available asks)
ALLOWED='^(_pthread_mutexattr_settype|__availability_version_check|_dispatch_once_f)$'

count=0
bad=0
while IFS= read -r f; do
  count=$((count + 1))
  needs=$(otool -l "$f" | awk '
    $1 == "cmd" { command = $2 }
    command == "LC_BUILD_VERSION" && $1 == "minos" || command == "LC_VERSION_MIN_MACOSX" && $1 == "version" { print $2 }')
  if [ -z "$needs" ] || [ "$(printf '%s\n' "$MACOS" "$needs" | sort -V | tail -n 1)" != "$MACOS" ]; then
    echo "error: $f needs macOS ${needs:-?}, not $MACOS" >&2
    bad=1
  fi
  case "$f" in */dotnet/*) continue ;; esac
  newer=$(nm -m -u "$f" | sed -n 's/.*weak external \([^ ]*\) (from .*/\1/p' | grep -Ev "$ALLOWED" | sort -u | tr '\n' ' ') || true
  if [ -n "$newer" ]; then
    echo "error: $f may use what macOS $MACOS does not have: $newer" >&2
    bad=1
  fi
done < <(
  # shellcheck disable=SC2016
  find "$1" -type f -exec sh -c 'for f; do case $(file -b "$f") in Mach-O*) printf "%s\n" "$f" ;; esac; done' sh {} +)
[ "$count" -gt 0 ] || { echo "error: no Mach-O file below $1" >&2; exit 1; }
[ "$bad" -eq 0 ] || exit 1
echo "$count Mach-O files run on macOS $MACOS"
