#!/usr/bin/env bash
# Build the libraries bundled in the Mac app for the oldest macOS it supports.
# Homebrew's copies need the macOS version of the Mac that installs them.
set -euo pipefail

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
libs="$repo_root/vendor/build/mac-libs"
work="$repo_root/vendor/src/mac-libs"
MACOSX_DEPLOYMENT_TARGET=$(plutil -extract LSMinimumSystemVersion raw "$repo_root/app/Info.plist")
export MACOSX_DEPLOYMENT_TARGET
jobs=${SHEPRDR_BUILD_JOBS:-$(sysctl -n hw.ncpu)}

# Download one pinned release and enter its source directory.
unpack() {
    local name=$1 url=$2 sha256=$3
    rm -rf "${work:?}/$name" "${libs:?}/$name"
    mkdir -p "$work/$name" "$libs/$name"
    curl -fsSL --retry 3 -o "$work/$name.tar" "$url"
    printf '%s  %s\n' "$sha256" "$work/$name.tar" | shasum -a 256 -c -
    tar -xf "$work/$name.tar" -C "$work/$name" --strip-components 1
    cd "$work/$name"
}

unpack openssl https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz \
    809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03
./Configure "darwin64-$(uname -m)-cc" shared no-tests --prefix="$libs/openssl" --libdir=lib --openssldir=/private/etc/ssl
make -j "$jobs" build_sw >/dev/null
make install_dev >/dev/null
cp LICENSE.txt "$libs/openssl/"

unpack opus https://ftp.osuosl.org/pub/xiph/releases/opus/opus-1.6.1.tar.gz \
    6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1
./configure --quiet --prefix="$libs/opus" --disable-doc --disable-extra-programs
make -j "$jobs" install >/dev/null
cp COPYING "$libs/opus/"

unpack libusb https://github.com/libusb/libusb/releases/download/v1.0.30/libusb-1.0.30.tar.bz2 \
    fea36f34f9156400209595e300840767ab1a385ede1dc7ee893015aea9c6dbaf
./configure --quiet --prefix="$libs/libusb"
make -j "$jobs" install >/dev/null
cp COPYING "$libs/libusb/"

unpack json-c https://s3.amazonaws.com/json-c_releases/releases/json-c-0.19.tar.gz \
    37ad0249902e301bd9052bf712e511fcc6acff4ecaad4b5900aad9ce564e26de
cmake -S . -B build -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$libs/json-c" \
    -DCMAKE_INSTALL_NAME_DIR="$libs/json-c/lib" -DBUILD_TESTING=OFF -DBUILD_APPS=OFF >/dev/null
cmake --build build --parallel "$jobs" --target install >/dev/null
cp COPYING "$libs/json-c/"
