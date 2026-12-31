#!/usr/bin/env bash
# static-libs.sh PREFIX: builds jemalloc and libdeflate as static libraries into PREFIX, for the Linux builds. VerSE
# allocates through jemalloc and libOpenMS unpacks with libdeflate where these are found at configure time; Ubuntu 22.04's
# own packages are older, and its libdeflate.a is not position-independent. Prints the CMake options that name the two.
# Their licences go into the bundle with those of OpenMS (cmake/third_party_licenses.cmake of the pinned VerSE).
set -euo pipefail
[ "$#" -eq 1 ] || { echo "usage: $0 <prefix>" >&2; exit 2; }
mkdir -p "$1"; prefix=$(cd "$1" && pwd -P)
CC=${CC:-gcc}; CXX=${CXX:-g++}; export CC CXX
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT; cd "$work"
fetch() { curl -sSfL --retry 5 --retry-all-errors -o "$1" "$2"; echo "$3  $1" | sha256sum -c - >&2; }
fetch jemalloc.tar.bz2 https://github.com/jemalloc/jemalloc/releases/download/5.3.0/jemalloc-5.3.0.tar.bz2 \
  2db82d1e7119df3e71b7640219b6dfe84789bc0537983c3b7ac4f7189aecfeaa
fetch libdeflate.tar.gz https://github.com/ebiggers/libdeflate/archive/refs/tags/v1.27.tar.gz \
  ba2050017be82bac2b18b0bb0e27f1991fc2365cbe5ad5582e05371c617ab1cb
tar xf jemalloc.tar.bz2; tar xf libdeflate.tar.gz

# (the page size is that of the machine that builds unless it is given; ARM systems have pages of up to 64 KiB)
page=(); [ "$(uname -m)" = aarch64 ] && page=(--with-lg-page=16)
(cd jemalloc-5.3.0 && ./configure --prefix="$prefix" --disable-doc ${page[@]+"${page[@]}"} > "$work/jemalloc.log" \
  && make -j"$(nproc)" build_lib_static >> "$work/jemalloc.log") || { tail -30 jemalloc.log >&2; exit 1; }
mkdir -p "$prefix/lib" "$prefix/include"
cp jemalloc-5.3.0/lib/libjemalloc_pic.a "$prefix/lib/"

(cmake -S libdeflate-1.27 -B ld -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$prefix" -DCMAKE_INSTALL_LIBDIR=lib \
  -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DCMAKE_C_VISIBILITY_PRESET=hidden -DLIBDEFLATE_BUILD_SHARED_LIB=OFF \
  -DLIBDEFLATE_BUILD_GZIP=OFF > ld.log && cmake --build ld -j"$(nproc)" >> ld.log && cmake --install ld >> ld.log) \
  || { tail -30 ld.log >&2; exit 1; }
[ -f "$prefix/lib/libjemalloc_pic.a" ] && [ -f "$prefix/lib/libdeflate.a" ] && [ -f "$prefix/include/libdeflate.h" ]

echo "-DJEMALLOC_STATIC_LIBRARY=$prefix/lib/libjemalloc_pic.a -DOPENMS_LIBDEFLATE_LIBRARY=$prefix/lib/libdeflate.a -DOPENMS_LIBDEFLATE_INCLUDE_DIR=$prefix/include"
