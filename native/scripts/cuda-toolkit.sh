#!/bin/bash
# NVIDIA's CUDA toolkit for the GPU candidate search of ProSE (WITH_CUDA), as far as OpenMS needs it: the compiler
# (nvcc), the runtime (linked statically) and the CCCL headers. No installer, no root, no driver: NVIDIA's own
# redistributable archives, pinned by version and SHA-256.
#
#   cuda-toolkit.sh <out>        Linux x64, or Windows x64 in Git Bash
#
# <out> then holds bin/nvcc, include/, lib/ and licenses/ (the EULA that goes into the bundle). Prints the CMake
# options of the build for OPENMS_CMAKE_ARGS (build-openms.sh). The archives are kept in PROSE_CUDA_CACHE (default
# ~/.cache/prose-gui/cuda). The versions are those of CUDA 12.8.1, the toolkit ProSE's GPU search is tested with:
# https://developer.download.nvidia.com/compute/cuda/redist/redistrib_12.8.1.json
set -euo pipefail

if [ "$#" -ne 1 ]; then
  echo "usage: $0 <out>" >&2
  exit 2
fi
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64)
    platform=linux-x86_64 ext=tar.xz nvcc=nvcc
    archives="cuda_nvcc 12.8.93 9961b3484b6b71314063709a4f9529654f96782ad39e72bf1e00f070db8210d3
cuda_cudart 12.8.90 8d566b5fe745c46842dc16945cf36686227536decd2302c372be86da37faca68
cuda_cccl 12.8.90 0740e9e01e4f15e17c5ab8d68bba4f8ec0eb6b84edccba4ac45112d2d2174e4b" ;;
  MINGW*-x86_64 | MSYS*-x86_64)
    platform=windows-x86_64 ext=zip nvcc=nvcc.exe
    archives="cuda_nvcc 12.8.93 9fdc70b4271ed9aad4d64cd7076a7d96ec36512d074b9995fe638de669197391
cuda_cudart 12.8.90 4a39058fd8519444a81cfc7ae055d136f48d1a31ffa41ae255b35b2edd61e13b
cuda_cccl 12.8.90 bd8548fa1ae82f92910bebc3079e14bd58c5a92aa64596d46bd610a478cb39d7" ;;
  *) echo "error: no CUDA build of ProSE for $(uname -s) $(uname -m)" >&2; exit 1 ;;
esac

mkdir -p "$1/licenses"
OUT=$(cd "$1" && pwd -P)
CACHE=${PROSE_CUDA_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/prose-gui/cuda}
mkdir -p "$CACHE"

while read -r part version sha; do
  name=$part-$platform-$version-archive
  file=$CACHE/$name.$ext
  if ! echo "$sha  $file" | sha256sum -c - >/dev/null 2>&1; then
    curl -fsSL --retry 3 -o "$file" "https://developer.download.nvidia.com/compute/cuda/redist/$part/$platform/$name.$ext"
    echo "$sha  $file" | sha256sum -c - >&2
  fi
  unpacked=$(mktemp -d)
  if [ "$ext" = zip ]; then
    # (Git Bash of the Windows runners has no unzip)
    python -I -c 'import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])' "$(cygpath -w "$file")" "$(cygpath -w "$unpacked")"
  else
    tar -xJf "$file" -C "$unpacked"
  fi
  mv "$unpacked/$name/LICENSE" "$OUT/licenses/$part-LICENSE.txt"
  cp -R "$unpacked/$name/." "$OUT/"
  rm -rf "$unpacked"
done <<<"$archives"
# (nvcc.profile names the libraries' folder as the installer has it)
[ "$ext" = zip ] || ln -sfn lib "$OUT/lib64"

"$OUT/bin/$nvcc" --version | tail -n 2 >&2
root=$OUT
command -v cygpath >/dev/null && root=$(cygpath -m "$OUT")
echo "-DWITH_CUDA=ON -DCMAKE_CUDA_COMPILER=$root/bin/$nvcc -DCUDAToolkit_ROOT=$root"
