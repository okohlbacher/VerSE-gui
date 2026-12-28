#!/bin/bash
# The build tools of OpenMS on a Mac where nothing may be installed: the self-hosted runner (tools/studio-runner). On
# GitHub's runners Homebrew has them.
#
#   macos-tools.sh <folder>
#
# <folder> then holds
#   bin/      autoconf, automake, libtoolize, bison, m4, flex, ninja, ccache, pkg-config, cmake and dotnet, and nothing else
#             (libtool stays Apple's, and pkg-config does not find the libraries that the tools themselves use)
#   libomp/   the OpenMP runtime, built for macOS 11 or later (Homebrew's is built for the macOS it is installed on);
#             its licence is where bundle-verse.sh looks for it
# Everything is pinned by SHA-256 or SHA-512: conda-forge's packages (native/toolchain/macos-tools.lock), Kitware's CMake
# and Microsoft's .NET SDK (for the Thermo RAW reader; of the runtime's version that bundle-verse.sh takes). A folder that
# is complete is left as it is; after a change of the lock or of this script it is made anew.
set -euo pipefail

[ "$#" -eq 1 ] || { echo "usage: $0 <folder>" >&2; exit 2; }
[ "$(uname -s)-$(uname -m)" = Darwin-arm64 ] || { echo "error: these tools are for macOS on Apple silicon" >&2; exit 1; }
LOCK=$(cd "$(dirname "${BASH_SOURCE[0]}")/../toolchain" && pwd)/macos-tools.lock
MICROMAMBA=https://github.com/mamba-org/micromamba-releases/releases/download/2.10.0-1/micromamba-osx-arm64
MICROMAMBA_SHA256=488515013ecdeb3756bb81439a58d612866abecd0b3f3bbbc69de5e31a04efff
CMAKE=https://github.com/Kitware/CMake/releases/download/v4.5.2/cmake-4.5.2-macos-universal.tar.gz
CMAKE_SHA256=55d0cc30ab949dfa074a84cce5b90b45554ed035e032cd6470bc8dae09e86778
DOTNET=https://builds.dotnet.microsoft.com/dotnet/Sdk/10.0.114/dotnet-sdk-10.0.114-osx-arm64.tar.gz
DOTNET_SHA512=0f69e32e55107f5e823d38103e24da7fa4279eeda7b94851c88b16de02c0ad4cb2d9a8b8c5560709a0316d18ecc5c6183049acca77cddf5a3498f28d8806e563

state=$(cat "$LOCK" "${BASH_SOURCE[0]}" | shasum -a 256 | cut -d' ' -f1)
mkdir -p "$1"
OUT=$(cd "$1" && pwd -P)
if [ "$(cat "$OUT/complete" 2>/dev/null)" = "$state" ]; then
  echo "build tools: $OUT"
  exit 0
fi
rm -rf "$OUT"
mkdir -p "$OUT/bin" "$OUT/cmake" "$OUT/dotnet" "$OUT/libomp/lib" "$OUT/libomp/include" "$OUT/download"

fetch() { # <url> <checksum> <file>
  curl -fsSL --retry 3 -o "$3" "$1"
  echo "$2  $3" | shasum -a "$(( ${#2} * 4 ))" -c - >/dev/null || { echo "error: $1 has not the pinned checksum" >&2; exit 1; }
}

fetch "$MICROMAMBA" "$MICROMAMBA_SHA256" "$OUT/download/micromamba"
chmod +x "$OUT/download/micromamba"
"$OUT/download/micromamba" create --no-rc -q -y -r "$OUT/download/root" -p "$OUT/env" --file "$LOCK"
cp "$OUT"/env/include/omp*.h "$OUT/libomp/include/"
cp "$OUT/env/lib/libomp.dylib" "$OUT/libomp/lib/"
find "$OUT/download/root/pkgs" -path '*/llvm-openmp-*/info/licenses/*' -name LICENSE.TXT -exec cp {} "$OUT/libomp/" \;
[ -s "$OUT/libomp/LICENSE.TXT" ] || { echo "error: the package of libomp has no LICENSE.TXT" >&2; exit 1; }

fetch "$CMAKE" "$CMAKE_SHA256" "$OUT/download/cmake.tar.gz"
tar -xzf "$OUT/download/cmake.tar.gz" -C "$OUT/cmake" --strip-components 1
fetch "$DOTNET" "$DOTNET_SHA512" "$OUT/download/dotnet.tar.gz"
tar -xzf "$OUT/download/dotnet.tar.gz" -C "$OUT/dotnet"
rm -rf "$OUT/download"

for tool in autoconf autoheader autom4te autoreconf aclocal automake libtoolize bison m4 flex ninja ccache; do
  ln -s "../env/bin/$tool" "$OUT/bin/$tool"
done
# shellcheck disable=SC2016 # expanded by the script that is written here
printf '#!/bin/sh\nPKG_CONFIG_LIBDIR=${PKG_CONFIG_LIBDIR:-/nonexistent} exec "%s/env/bin/pkg-config.bin" "$@"\n' "$OUT" >"$OUT/bin/pkg-config"
chmod +x "$OUT/bin/pkg-config"
ln -s ../cmake/CMake.app/Contents/bin/cmake "$OUT/bin/cmake"
ln -s ../dotnet/dotnet "$OUT/bin/dotnet"
for tool in autoreconf automake bison flex ninja ccache pkg-config cmake dotnet; do
  "$OUT/bin/$tool" --version >/dev/null || { echo "error: $tool does not run" >&2; exit 1; }
done
# (bison takes the m4 of the PATH, and Apple's is too old for it)
printf '%%%%\ns: ;\n%%%%\n' >"$OUT/test.y"
PATH="$OUT/bin:$PATH" bison -o "$OUT/test.c" "$OUT/test.y"
[ -s "$OUT/test.c" ] || { echo "error: bison writes no parser" >&2; exit 1; }
rm "$OUT/test.y" "$OUT/test.c"
echo "$state" >"$OUT/complete"
echo "build tools: $OUT ($(du -sh "$OUT" | cut -f1))"
