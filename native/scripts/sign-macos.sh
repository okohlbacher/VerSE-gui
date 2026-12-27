#!/bin/bash
# Signs the macOS packages with a Developer ID and has Apple notarize them (CI, the job macos of desktop.yml):
#
#   sign-macos.sh sign <bundle>     signs every Mach-O file of a bundled VerSE (src-tauri/resources/verse) in place, with
#                                   the hardened runtime; package-macos.sh runs it before Tauri signs the app and the .dmg
#   sign-macos.sh notarize <dmg>    has Apple notarize the .dmg and what is in it, and staples the tickets to VerSE.app in
#                                   the image and to the image
#   sign-macos.sh verify <dmg>      checks the image, the app in it and every Mach-O file of the app as Gatekeeper does,
#                                   then writes <dmg>.notarized (the .dmg's SHA-256): the release job takes no .dmg without it
#
# Variables: MACOS_SIGN_IDENTITY, a "Developer ID Application: ..." in the keychain (sign, notarize); MACOS_APPLE_ID and
# MACOS_NOTARY_PASSWORD, an app-specific password (notarize); MACOS_TEAM_ID (notarize, verify).
#
# Entitlements: VerSE alone has one, allow-jit (native/verse.entitlements): .NET, which reads Thermo .raw files, runs in
# VerSE's process and compiles there. Library validation stays on: every library has the Team ID of VerSE. Metal compiles
# the GPU kernels in a process of its own, WebKit runs the app's page in one, and nothing needs a DYLD_* variable.
#
# To test the hardened runtime without a certificate: MACOS_SIGN_IDENTITY=- signs ad hoc. An ad-hoc signature has no Team
# ID, so VerSE then also needs com.apple.security.cs.disable-library-validation; MACOS_ENTITLEMENTS names a file with both.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
die() { echo "::error::$*" >&2; exit 1; }
[ "$#" -eq 2 ] && [ -e "$2" ] || die "usage: $0 sign <bundle> | notarize <dmg> | verify <dmg>"
target=$2
# (checked here: with the trap below, bash 3.2 ends with 0 at an unset variable)
need() { local name; for name; do [ -n "${!name:-}" ] || die "$name is not set"; done; }
case "$1" in
  sign) need MACOS_SIGN_IDENTITY ;;
  notarize) need MACOS_SIGN_IDENTITY MACOS_APPLE_ID MACOS_TEAM_ID MACOS_NOTARY_PASSWORD ;;
  verify) need MACOS_TEAM_ID ;;
  *) die "unknown command $1" ;;
esac

work=$(mktemp -d)
mnt=$work/mnt
unmount() { hdiutil detach "$mnt" >/dev/null || { sleep 10; hdiutil detach -force "$mnt" >/dev/null; }; }
cleanup() {
  if mount | grep -qF "$mnt "; then unmount || true; fi
  rm -rf "$work"
}
trap cleanup EXIT

# Apple's services (timestamps, tickets) drop connections, at times for minutes: 8 attempts within about 16 minutes
retry() {
  local pause
  for pause in 15 30 60 120 240 240 240 0; do
    "$@" && return
    [ "$pause" -gt 0 ] || break
    echo "::warning::$1 $2 failed; again in $pause s"
    sleep "$pause"
  done
  die "$1 $2 failed 8 times"
}

# sets files: the Mach-O files below a folder, by their content (programs and libraries of any name)
find_macho() {
  local f
  files=()
  while IFS= read -r f; do files+=("$f"); done < <(
    # shellcheck disable=SC2016
    find "$1" -type f -exec sh -c 'for f; do case $(file -b "$f") in Mach-O*) printf "%s\n" "$f" ;; esac; done' sh {} +)
  [ "${#files[@]}" -gt 0 ] || die "no Mach-O file below $1"
}

sign() {
  local f others=() options=(--force --options runtime --timestamp --sign "$MACOS_SIGN_IDENTITY")
  find_macho "$target"
  for f in "${files[@]}"; do [ "$f" = "$target/bin/VerSE" ] || others+=("$f"); done
  # inside out: the libraries and .NET's programs, then VerSE, which loads them
  retry codesign "${options[@]}" "${others[@]}"
  retry codesign "${options[@]}" --entitlements "${MACOS_ENTITLEMENTS:-$ROOT/native/verse.entitlements}" "$target/bin/VerSE"
  echo "signed ${#files[@]} Mach-O files"
}

# Uploads the .dmg and waits for Apple's decision, minutes as a rule; the first submission of a new app can take hours. At
# most 2 hours, so that both submissions stay below the job's limit of 6 hours.
submit() {
  local id status='' end=$((SECONDS + 7200))
  local credentials=(--apple-id "$MACOS_APPLE_ID" --team-id "$MACOS_TEAM_ID" --password "$MACOS_NOTARY_PASSWORD")
  xcrun notarytool submit "$target" "${credentials[@]}" | tee "$work/submission"
  id=$(awk '$1 == "id:" { print $2; exit }' "$work/submission")
  [ -n "$id" ] || die "Apple gave the submission no id"
  while [ "$SECONDS" -lt "$end" ]; do
    # (a lost connection gives no status: asked again)
    status=$(xcrun notarytool info "$id" "${credentials[@]}" | sed -n 's/^ *status: *//p') || true
    case "$status" in '' | 'In Progress') sleep 30 ;; *) break ;; esac
  done
  echo "submission $id: ${status:-no answer}"
  case "$status" in
    Accepted) ;;
    '' | 'In Progress')
      die "Apple has not decided on submission $id within 2 hours. Look it up with 'xcrun notarytool info $id'; once it is accepted, re-run this job (OpenMS is not built again: the bundled VerSE is in the cache)." ;;
    *)
      xcrun notarytool log "$id" "${credentials[@]}" || true
      die "Apple did not accept submission $id: the issues are listed above" ;;
  esac
}

notarize() {
  # the first submission gives a ticket to every program in the image; the app's goes into a writable copy of the image,
  # which makes another image, with a ticket of its own
  submit
  hdiutil convert "$target" -format UDRW -o "$work/writable.dmg" >/dev/null
  hdiutil attach "$work/writable.dmg" -nobrowse -noautoopen -mountpoint "$mnt" >/dev/null
  retry xcrun stapler staple "$mnt/VerSE.app"
  rm -rf "$mnt/.fseventsd"
  unmount
  hdiutil convert "$work/writable.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$target" >/dev/null
  retry codesign --force --timestamp --sign "$MACOS_SIGN_IDENTITY" "$target"
  submit
  retry xcrun stapler staple "$target"
}

gatekeeper() { # <file> <spctl's options>
  local answer
  answer=$(spctl --assess -vv "${@:2}" "$1" 2>&1) || die "Gatekeeper refuses $1: $answer"
  echo "$answer"
  grep -qx 'source=Notarized Developer ID' <<<"$answer" || die "Gatekeeper does not take $1 as notarized"
}

verify() {
  local app=$mnt/VerSE.app f signature want
  codesign --verify --strict "$target"
  retry xcrun stapler validate "$target"
  gatekeeper "$target" --type open --context context:primary-signature
  hdiutil attach "$target" -readonly -nobrowse -noautoopen -mountpoint "$mnt" >/dev/null
  codesign --verify --strict --deep "$app"
  retry xcrun stapler validate "$app"
  gatekeeper "$app" --type execute
  find_macho "$app"
  for f in "${files[@]}"; do
    signature=$(codesign --display -vv "$f" 2>&1)
    for want in 'CodeDirectory .*flags=[^ ]*[(,]runtime[,)]' 'Authority=Developer ID Application: ' 'Timestamp=' \
      "TeamIdentifier=$MACOS_TEAM_ID\$"; do
      grep -q "^$want" <<<"$signature" || die "$f is not signed as it should be (no '$want'): $signature"
    done
  done
  # (each with a ticket of its own at Apple: they are the files of the command-line package too, which has no app to
  # carry a ticket)
  retry codesign --verify --strict --check-notarization -R=notarized "${files[@]}"
  unmount
  (cd "$(dirname "$target")" && shasum -a 256 "$(basename "$target")" >"$(basename "$target").notarized")
  echo "signed and notarized: $target, VerSE.app and its ${#files[@]} Mach-O files"
}

"$1"
