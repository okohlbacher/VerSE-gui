#!/bin/bash
# Signs the macOS packages with a Developer ID and has Apple notarize them (CI, the job macos of desktop.yml):
#
#   sign-macos.sh keychain <file>   makes a keychain for the job: the certificate, Apple's intermediate and notarytool's
#                                   credentials, checked with a trial signature; first of all, whether Apple can be reached
#   sign-macos.sh remove-keychain <file>    deletes it and puts the account's keychain search list back, both checked
#   sign-macos.sh sign <bundle>     signs every Mach-O file of a bundled VerSE (src-tauri/resources/verse) in place, with
#                                   the hardened runtime; package-macos.sh runs it before Tauri signs the app and the .dmg
#   sign-macos.sh notarize <dmg>    has Apple notarize the .dmg and what is in it, and staples the tickets to VerSE.app in
#                                   the image and to the image
#   sign-macos.sh verify <dmg>      checks the image, the app in it and every Mach-O file of the app as Gatekeeper does,
#                                   then writes <dmg>.notarized (the .dmg's SHA-256): the release job takes no .dmg without it
#
# Variables: MACOS_CERTIFICATE_BASE64 (a .p12), MACOS_CERTIFICATE_PASSWORD, MACOS_SIGN_IDENTITY (its "Developer ID
# Application: ..."), MACOS_APPLE_ID, MACOS_TEAM_ID and MACOS_NOTARY_PASSWORD, an app-specific password (keychain);
# MACOS_SIGN_IDENTITY (sign); MACOS_SIGN_IDENTITY and MACOS_KEYCHAIN, the keychain's file (notarize); MACOS_TEAM_ID (verify).
#
# The job may run on a Mac that stays, in an account that is also used otherwise (tools/studio-runner). So no password goes
# on a command line, where every process of the machine can read it; the keychain's own password is random and kept
# nowhere; the account's default keychain is left alone.
#
# Entitlements: VerSE alone has two (native/verse.entitlements), for the .NET that reads Thermo .raw files in its process:
# allow-jit, as .NET compiles there, and disable-library-validation, as VerSE on the command line takes a .NET of the
# system when DOTNET_ROOT does not name the bundled one, and that has not VerSE's Team ID. Metal compiles the GPU kernels
# in a process of its own, WebKit runs the app's page in one, and nothing needs a DYLD_* variable.
#
# To test the hardened runtime without a certificate: MACOS_SIGN_IDENTITY=- signs ad hoc.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
die() { echo "::error::$*" >&2; exit 1; }
[ "$#" -eq 2 ] || die "usage: $0 keychain <file> | sign <bundle> | notarize <dmg> | verify <dmg> | remove-keychain <file>"
target=$2
# (checked here: with the trap below, bash 3.2 ends with 0 at an unset variable)
need() { local name; for name; do [ -n "${!name:-}" ] || die "$name is not set"; done; }
case "$1" in
  keychain)
    need MACOS_CERTIFICATE_BASE64 MACOS_CERTIFICATE_PASSWORD MACOS_SIGN_IDENTITY MACOS_APPLE_ID MACOS_TEAM_ID MACOS_NOTARY_PASSWORD
    ;;
  sign) need MACOS_SIGN_IDENTITY ;;
  notarize) need MACOS_SIGN_IDENTITY MACOS_KEYCHAIN ;;
  verify) need MACOS_TEAM_ID ;;
  remove-keychain) ;;
  *) die "unknown command $1" ;;
esac
case "$1" in *keychain) ;; *) [ -e "$target" ] || die "there is no $target" ;; esac

# (a template, as macOS's mktemp takes no notice of TMPDIR without one)
work=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/sign.XXXXXX")" && pwd -P)
mnt=$work/mnt
# A command that ends (by SIGALRM) after so many seconds at the latest. (hdiutil has been seen to hang for good.)
bounded() { /usr/bin/perl -e 'alarm shift; exec @ARGV' "$@"; }
unmount() { bounded 120 hdiutil detach "$mnt" >/dev/null || { sleep 10; bounded 120 hdiutil detach -force "$mnt" >/dev/null; }; }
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

# One command of security(1), read from its standard input: no password in the list of processes. (It takes one command per
# line, words in quotes.)
sec() {
  local line='' word
  for word; do
    case "$word" in *[$'\n\r']*) die "a line break in an argument of security $1" ;; esac
    word=${word//\\/\\\\}
    line="$line \"${word//\"/\\\"}\""
  done
  printf '%s\n' "$line" | security -i
}

user_keychains() { security list-keychains -d user | sed -e 's/^ *"//' -e 's/"$//'; }

# codesign's timestamps and notarytool use NSURLSession, which can be out of order on a Mac where curl works (okohlbacher/
# FASTag's builds found out after long time-outs). Made-up credentials reach Apple when it answers with a 401.
apple_reachable() {
  local out
  # (nscurl ends with 0 also when it failed)
  out=$(bounded 40 /usr/bin/nscurl -m 30 -I -o /dev/null https://www.apple.com 2>&1) || out="Load failed"
  ! grep -q 'Load failed' <<<"$out" \
    || die "This Mac does not reach https://www.apple.com (nscurl): no signature or notarization now. Re-run the job later."
  out=$(bounded 60 xcrun notarytool history --apple-id probe@example.invalid --team-id 0000000000 --password made-up 2>&1) || true
  grep -qE 'status code: 401|Invalid credentials|Unable to authenticate' <<<"$out" \
    || die "Apple's notary service does not answer: $(tail -n 2 <<<"$out"). Re-run the job later."
}

# notarytool asks for the password when it is not on its command line; expect(1) answers, from the environment. Apple checks
# the credentials: 3 attempts, but one only when it refuses them, as repeated refusals lock the Apple ID. (expect ends with 0
# also when its script fails: 10 is success here.)
notary_profile() {
  local attempt status
  for attempt in 1 2 3; do
    status=0
    # shellcheck disable=SC2016
    KEYCHAIN=$target bounded 300 /usr/bin/expect -c '
      log_user 0
      set timeout 120
      proc stop {why} { puts "notarytool: $why"; catch {exec kill -9 [exp_pid]}; exit 1 }
      spawn xcrun notarytool store-credentials verse-notary --apple-id $env(MACOS_APPLE_ID) --team-id $env(MACOS_TEAM_ID) --keychain $env(KEYCHAIN)
      expect {
        -nocase -re "password for .*: $" { send -- "$env(MACOS_NOTARY_PASSWORD)\r" }
        timeout { stop "no question for the password" }
        eof { stop "ended before the password: $expect_out(buffer)" }
      }
      # (the line of the password is not printed)
      expect {
        -re "\n" {}
        timeout { stop "no answer" }
        eof { stop "ended at the password" }
      }
      expect {
        timeout { stop "no answer" }
        eof { puts $expect_out(buffer) }
      }
      if {[lindex [wait] 3] == 0} { exit 10 }
      if {[string match "*code: 401*" $expect_out(buffer)]} { exit 11 }
      exit 1' || status=$?
    case "$status" in 10) return ;; 11) break ;; esac
    [ "$attempt" = 3 ] || sleep $((attempt * 20))
  done
  die "notarytool did not take the credentials (MACOS_APPLE_ID, MACOS_TEAM_ID, MACOS_NOTARY_PASSWORD)"
}

keychain() {
  local password identity k out lists=("$target")
  umask 077
  apple_reachable
  user_keychains >"$target.search-list"
  password=$(openssl rand -hex 32)
  sec create-keychain -p "$password" "$target"
  security set-keychain-settings -lut 21600 "$target"
  sec unlock-keychain -p "$password" "$target"
  printf '%s' "$MACOS_CERTIFICATE_BASE64" | base64 --decode >"$work/certificate.p12"
  sec import "$work/certificate.p12" -k "$target" -P "$MACOS_CERTIFICATE_PASSWORD" -t cert -f pkcs12 -T /usr/bin/codesign
  rm "$work/certificate.p12"
  # Apple's intermediate (https://www.apple.com/certificateauthority/DeveloperIDG2CA.cer), for security's own checks. For the
  # chain in a signature codesign takes it from the account's or the system's keychain only: GitHub's images have it there,
  # on a Mac of one's own tools/studio-runner/install.sh asks for it
  k=$ROOT/native/certs/DeveloperIDG2CA.cer
  echo "f16cd3c54c7f83cea4bf1a3e6a0819c8aaa8e4a1528fd144715f350643d2df3a  $k" | shasum -a 256 -c - >/dev/null
  out=$(security import "$k" -k "$target" 2>&1) || grep -q 'already exists' <<<"$out" || die "$out"
  # codesign may use the key without asking, and finds the keychain in the search list
  sec set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$target" >/dev/null
  while IFS= read -r k; do [ -z "$k" ] || lists+=("$k"); done <"$target.search-list"
  for k in /Library/Keychains/System.keychain /System/Library/Keychains/SystemRootCertificates.keychain; do
    grep -qxF "$k" "$target.search-list" || lists+=("$k")
  done
  security list-keychains -d user -s "${lists[@]}"
  # Apple notarizes only what a "Developer ID Application" certificate signs (not "Apple Development" or "Apple Distribution")
  identity=$(security find-identity -v -p codesigning "$target" \
    | sed -n 's/.*"\(Developer ID Application: .*\)"$/\1/p' | head -n 1)
  [ -n "$identity" ] || die "MACOS_CERTIFICATE_BASE64 holds no valid 'Developer ID Application' identity"
  [ "$identity" = "$MACOS_SIGN_IDENTITY" ] || die "MACOS_SIGNING_IDENTITY is not the identity of the certificate ($identity)"
  cp /usr/bin/true "$work/trial"
  codesign --force --sign "$identity" "$work/trial" \
    || die "codesign cannot sign with the certificate: does the account's login keychain have Apple's intermediate (native/certs)?"
  out=$(codesign --display -vv "$work/trial" 2>&1)
  grep -qx 'Authority=Apple Root CA' <<<"$out" || die "the certificate's chain does not end at Apple's root"
  notary_profile
}

# The search list is compared without the system's keychains: security puts System.keychain into an empty one.
remove_keychain() {
  local k list=() system='^/Library/Keychains/System.keychain$|^/System/Library/Keychains/'
  security delete-keychain "$target" 2>/dev/null || true
  rm -f "$target"
  if [ -f "$target.search-list" ]; then
    while IFS= read -r k; do [ -z "$k" ] || list+=("$k"); done <"$target.search-list"
    security list-keychains -d user -s ${list[@]+"${list[@]}"}
    diff <(grep -vE "$system" "$target.search-list") <(user_keychains | grep -vE "$system") \
      || die "the keychain search list is not as it was before the job"
    rm "$target.search-list"
  fi
  if { user_keychains; security default-keychain -d user 2>/dev/null; } | grep -F "$target"; then
    die "the job's keychain is still in use"
  fi
  echo "the job's keychain is deleted"
}

sign() {
  local f others=() options=(--force --options runtime --timestamp --sign "$MACOS_SIGN_IDENTITY")
  find_macho "$target"
  for f in "${files[@]}"; do [ "$f" = "$target/bin/VerSE" ] || others+=("$f"); done
  # inside out: the libraries and .NET's programs, then VerSE, which loads them
  retry codesign "${options[@]}" "${others[@]}"
  retry codesign "${options[@]}" --entitlements "$ROOT/native/verse.entitlements" "$target/bin/VerSE"
  echo "signed ${#files[@]} Mach-O files"
}

# Uploads the .dmg and waits for Apple's decision, minutes as a rule; the first submission of a new app can take hours. At
# most 2 hours, so that both submissions stay below the job's limit of 6 hours.
submit() {
  local id status='' end=$((SECONDS + 7200))
  local credentials=(--keychain-profile verse-notary --keychain "$MACOS_KEYCHAIN")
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
  bounded 600 hdiutil convert "$target" -format UDRW -o "$work/writable.dmg" >/dev/null
  bounded 600 hdiutil attach "$work/writable.dmg" -nobrowse -noautoopen -mountpoint "$mnt" >/dev/null
  retry xcrun stapler staple "$mnt/VerSE.app"
  rm -rf "$mnt/.fseventsd"
  unmount
  bounded 600 hdiutil convert "$work/writable.dmg" -format UDZO -imagekey zlib-level=9 -ov -o "$target" >/dev/null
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
  bounded 600 hdiutil attach "$target" -readonly -nobrowse -noautoopen -mountpoint "$mnt" >/dev/null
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

"${1//-/_}"
