#!/usr/bin/env bash
# Copyright (C) 2023-2026 Swissmakers GmbH
# Author: Michael André Reber
# License: AGPL-3.0-or-later
# https://github.com/getmatinee/matinee
#
# Builds the patched Matinee FFmpeg for Enterprise Linux inside the build container

set -euo pipefail

. "$(dirname "$0")/versions.env"
. "$(dirname "$0")/common.sh"

PREFIX="${PREFIX:-/usr/lib/matinee/ffmpeg}"
PATCHDIR="${PATCHDIR:?set PATCHDIR to the exported ffmpeg patch series}"
OUT="${OUT:?set OUT to the output tarball path}"
JOBS="${JOBS:-$(nproc)}"

workdir="$(mktemp -d)"
depprefix="$workdir/deps"
stage="$workdir/stage"
trap 'rm -rf "$workdir"' EXIT

export PKG_CONFIG_PATH="$depprefix/lib/pkgconfig:$depprefix/lib64/pkgconfig"

cd "$workdir"

git init --quiet x264
git -C x264 fetch --quiet --depth 1 https://code.videolan.org/videolan/x264.git "$X264_REF"
git -C x264 checkout --quiet --detach FETCH_HEAD
(cd x264 && ./configure --prefix="$depprefix" --enable-static --disable-cli \
    && make -j"$JOBS" && make install)

curl -fsSL -o x265.tar.gz \
    "https://bitbucket.org/multicoreware/x265_git/downloads/x265_${X265_VERSION}.tar.gz"
mkdir x265 && tar -xf x265.tar.gz -C x265 --strip-components=1
x265_sve2=ON
if [ "$(uname -m)" = aarch64 ] && ! echo 'int main(void) { return 0; }' | gcc -march=armv9-a -x c -fsyntax-only - 2>/dev/null; then
    x265_sve2=OFF
fi
(cd x265 && cmake -S source -B build \
    -DCMAKE_INSTALL_PREFIX="$depprefix" -DCMAKE_BUILD_TYPE=Release \
    -DENABLE_SHARED=OFF -DENABLE_CLI=OFF -DENABLE_SVE2="$x265_sve2" \
    && cmake --build build -j "$JOBS" && cmake --install build)

curl -fsSL -o svtav1.tar.gz \
    "https://gitlab.com/AOMediaCodec/SVT-AV1/-/archive/${SVTAV1_VERSION}/SVT-AV1-${SVTAV1_VERSION}.tar.gz"
mkdir svtav1 && tar -xf svtav1.tar.gz -C svtav1 --strip-components=1
(cd svtav1 && cmake -S . -B build \
    -DCMAKE_INSTALL_PREFIX="$depprefix" -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF -DBUILD_APPS=OFF \
    && cmake --build build -j "$JOBS" && cmake --install build)

# Quick Sync is x86_64 only, and a static libvpl keeps the tarball free of the EPEL shared library
case "$(uname -m)" in
x86_64)
    curl -fsSL -o libvpl.tar.gz \
        "https://github.com/intel/libvpl/archive/refs/tags/${VPL_VERSION}.tar.gz"
    mkdir libvpl && tar -xf libvpl.tar.gz -C libvpl --strip-components=1
    (cd libvpl && cmake -S . -B build \
        -DCMAKE_INSTALL_PREFIX="$depprefix" -DCMAKE_BUILD_TYPE=Release \
        -DBUILD_SHARED_LIBS=OFF -DBUILD_TESTS=OFF \
        && cmake --build build -j "$JOBS" && cmake --install build)
    ;;
esac

curl -fsSL -o zimg.tar.gz \
    "https://github.com/sekrit-twc/zimg/archive/refs/tags/${ZIMG_VERSION}.tar.gz"
mkdir zimg && tar -xf zimg.tar.gz -C zimg --strip-components=1
(cd zimg && ./autogen.sh && ./configure --prefix="$depprefix" \
    --enable-static --disable-shared \
    && make -j"$JOBS" && make install)

curl -fsSL -o chromaprint.tar.gz \
    "https://github.com/acoustid/chromaprint/archive/refs/tags/${CHROMAPRINT_VERSION}.tar.gz"
mkdir chromaprint && tar -xf chromaprint.tar.gz -C chromaprint --strip-components=1
(cd chromaprint && cmake -S . -B build \
    -DCMAKE_INSTALL_PREFIX="$depprefix" -DCMAKE_BUILD_TYPE=Release \
    -DBUILD_SHARED_LIBS=OFF -DBUILD_TOOLS=OFF -DBUILD_TESTS=OFF \
    -DFFT_LIB=kissfft \
    && cmake --build build -j "$JOBS" && cmake --install build)

install_nvcodec_headers "$depprefix"

add_qsv_flag

fetch_ffmpeg
cd ffmpeg
apply_patch_series "$PATCHDIR"

./configure \
    --prefix="$PREFIX" \
    --pkg-config-flags="--static" \
    --extra-libs="-lstdc++ -lm" \
    "${FFMPEG_COMMON_FLAGS[@]}"

make -j"$JOBS"
make DESTDIR="$stage" install

mkdir -p "$(dirname "$OUT")"
tar --zstd -cf "$OUT" -C "$stage$PREFIX" bin
echo "ffmpeg tarball: $OUT"
