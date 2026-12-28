#!/bin/bash
# Builds the app's macOS packages, VerSE.app and the .dmg (arm64), with the bundled VerSE in them.
#
#   package-macos.sh [build | bundle]      (src-tauri/resources/verse has to be filled first: bundle-verse.sh)
#
# build makes the app's program (npm's and cargo's code runs here), bundle the packages from it; without an argument,
# both. CI imports the signing certificate between the two.
#
# Tauri copies resources/verse into VerSE.app/Contents/Resources/resources/verse as it is. Signatures:
# - with MACOS_SIGN_IDENTITY, a "Developer ID Application: ..." in the keychain: sign-macos.sh signs the files of
#   resources/verse in place, Tauri the app (hardened runtime) and the .dmg. sign-macos.sh notarize and verify follow in CI.
# - without it, ad hoc (tauri.macos.conf.json: signingIdentity "-", no hardened runtime; bundle-verse.sh has signed
#   resources/verse so): arm64 Macs run no unsigned code. macOS opens such an app from a download only after the user's
#   consent (System Settings > Privacy & Security > Open Anyway).
#
# The app gets the third-party notices (scripts/third-party-notices.mjs, Resources/resources/notices) and the
# font licences (dist/assets); the .dmg no licence agreement (tauri.macos.conf.json: an agreement would stop
# every mount of it for a BSD licence).
#
# Checks: the bundle's minimum macOS (build.json, minimumMacos) is not newer than the app's
# (minimumSystemVersion); the bundle inside the app is the same files, still relocatable and validly
# signed (bundle_closure.py macho-verify); every program and library runs on that macOS, whichever Mac built it
# (macos-floor.sh).
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
VERSE=$ROOT/src-tauri/resources/verse
BUNDLE_DIR=$ROOT/src-tauri/target/release/bundle
die() { echo "error: $*" >&2; exit 1; }
what=${1:-all}
case "$what" in build | bundle | all) ;; *) die "usage: $0 [build | bundle]" ;; esac
[ -x "$VERSE/bin/VerSE" ] && [ -f "$VERSE/build.json" ] \
  || die "src-tauri/resources/verse holds no bundled VerSE: run native/scripts/bundle-verse.sh <openms-build> src-tauri/resources/verse"

python3 -I - "$VERSE/build.json" "$ROOT/src-tauri/tauri.macos.conf.json" <<'PY'
import json, sys
need = json.load(open(sys.argv[1])).get("minimumMacos")
have = json.load(open(sys.argv[2]))["bundle"]["macOS"]["minimumSystemVersion"]
if not need:
    sys.exit("the bundle's build.json names no minimumMacos")
key = lambda v: tuple(int(x) for x in v.split("."))
if key(need) > key(have):
    sys.exit(f"the bundled VerSE needs macOS {need}, the app says {have} (tauri.macos.conf.json)")
print(f"minimum macOS: bundle {need}, app {have}")
PY

# Programs and libraries name the folder they were built in. Built on GitHub's Mac that is /Users/runner/..., on one of
# our own it has the name of the account, which does not belong into a public package: it becomes GitHub's, cut or
# repeated to the same length, so that nothing moves in the files.
account=$(id -un)
neutral=$(python3 -I -c 'import sys; n = len(sys.argv[1]); print(("runner" * n)[:n])' "$account")

cd "$ROOT"
if [ "$what" != bundle ]; then
  node scripts/third-party-notices.mjs
  npx tauri build --no-bundle
fi
[ "$what" != build ] || exit 0

rm -rf "$BUNDLE_DIR/macos" "$BUNDLE_DIR/dmg"
set -- --bundles app,dmg
if [ -n "${MACOS_SIGN_IDENTITY:-}" ]; then
  # (before the signatures; the ad-hoc ones of a bundle that is not signed here stay valid, with the name in it)
  python3 -I - "$VERSE" src-tauri/target/release/verse-desktop "/Users/$account/" "/Users/$neutral/" <<'PY'
import pathlib, sys
old, new = (x.encode() for x in sys.argv[3:])
assert len(old) == len(new)
for f in [pathlib.Path(sys.argv[2]), *pathlib.Path(sys.argv[1]).rglob("*")]:
    if f.is_file() and not f.is_symlink() and old != new and old in (data := f.read_bytes()):
        f.write_bytes(data.replace(old, new))
PY
  native/scripts/sign-macos.sh sign "$VERSE"
  # (Tauri takes a variable that is set but empty for an identity)
  export APPLE_SIGNING_IDENTITY=$MACOS_SIGN_IDENTITY
  set -- "$@" --config '{"bundle":{"macOS":{"hardenedRuntime":true}}}'
fi
# (Tauri hides why its .dmg script failed, at times a busy volume: once more, with its output)
npx tauri bundle "$@" || { sleep 30; npx tauri bundle --verbose "$@"; }
for font in Inter Inconsolata LiberationMono; do
  [ -f "dist/assets/$font-LICENSE.txt" ] || die "dist/assets/$font-LICENSE.txt is missing (vite.config.ts, fontLicences)"
done

app=$(find "$BUNDLE_DIR/macos" -maxdepth 1 -name '*.app' | head -n 1)
[ -n "$app" ] || die "no .app in $BUNDLE_DIR/macos"
inside=$app/Contents/Resources/resources/verse
[ -x "$inside/bin/VerSE" ] || die "$inside/bin/VerSE is missing"
diff -r "$VERSE" "$inside" || die "the app's resources/verse is not the bundle"
python3 -I "$ROOT/native/scripts/bundle_closure.py" macho-verify "$inside"
"$ROOT/native/scripts/macos-floor.sh" "$app"
[ -s "$app/Contents/Resources/resources/notices/THIRD-PARTY-NOTICES.txt" ] || die "the app has no third-party notices"
if [ -n "${MACOS_SIGN_IDENTITY:-}" ] && [ "$account" != "$neutral" ] && grep -rlF "/Users/$account/" "$app"; then
  die "these files of the app name the account of this Mac"
fi
codesign --verify --verbose=1 "$app"
codesign --display --verbose=2 "$app" 2>&1 | grep -E '^(Identifier|Signature|Format|CodeDirectory|Authority)' || true

dmg=$(find "$BUNDLE_DIR/dmg" -maxdepth 1 -name '*.dmg' | head -n 1)
[ -n "$dmg" ] || die "no .dmg in $BUNDLE_DIR/dmg"
echo "packages:"
du -sh "$app" "$dmg"
