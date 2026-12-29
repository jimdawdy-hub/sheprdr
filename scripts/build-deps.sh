#!/usr/bin/env bash
set -euo pipefail

repo_root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
source_dir="$repo_root/vendor/src"
build_dir="$repo_root/vendor/build"
jobs=${SHEPRDR_BUILD_JOBS:-4}

# FreeRDP 3.33.1 and the common library used by Moonlight Qt 6.2.0.
freerdp_revision=65bcca1913a28cbdd7eb913599f692bd2b707991
moonlight_revision=f900dd4767759c7b9d0e93bcea666b55c69ea62f
enet_revision=aca87840b57f045a1f7f9299e4b1b9b8e2a5e2f1
nanors_revision=b1e3c22ca0cdc0bb83e3cd6ed1a2fc77869ed99a

checkout_revision() {
    local project_dir=$1 url=$2 revision=$3 head
    if [[ ! -d "$project_dir/.git" ]]; then
        git init -q "$project_dir"
    fi
    if head=$(git -C "$project_dir" rev-parse --verify HEAD 2>/dev/null); then
        if [[ "$head" != "$revision" ]] || [[ -n $(git -C "$project_dir" status --porcelain) ]]; then
            printf 'Dependency checkout differs from its pin at %s\n' "$project_dir" >&2
            return 1
        fi
    else
        git -C "$project_dir" fetch --depth 1 "$url" "$revision"
        git -C "$project_dir" checkout --detach FETCH_HEAD
    fi
}

mkdir -p "$source_dir" "$build_dir"
checkout_revision "$source_dir/freerdp" https://github.com/FreeRDP/FreeRDP.git "$freerdp_revision"
checkout_revision "$source_dir/moonlight-common-c" \
    https://github.com/moonlight-stream/moonlight-common-c.git "$moonlight_revision"
git -C "$source_dir/moonlight-common-c" submodule update --init --recursive --depth 1
test "$(git -C "$source_dir/moonlight-common-c/enet" rev-parse HEAD)" = "$enet_revision"
test "$(git -C "$source_dir/moonlight-common-c/nanors" rev-parse HEAD)" = "$nanors_revision"

platform_flags=(-DCMAKE_POSITION_INDEPENDENT_CODE=ON)
freerdp_codec_flags=(-DWITH_FFMPEG=ON -DWITH_DSP_FFMPEG=OFF -DWITH_VIDEO_FFMPEG=ON)
openssl_root=${OPENSSL_ROOT_DIR:-}
c_flags=${CFLAGS:-}
cxx_flags=${CXXFLAGS:-}
if [[ $(uname -s) == Darwin ]]; then
    platform_flags+=("-DCMAKE_OSX_ARCHITECTURES=$(uname -m)" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0)
    # Use WinPR's built-in NLA support on Macs without Homebrew's legacy provider.
    platform_flags+=(-DWITH_INTERNAL_MD4=ON -DWITH_INTERNAL_RC4=ON)
    # FreeRDP uses the system VideoToolbox decoder on the Mac.
    # Only the app's shared audio engine may play remote sound.
    freerdp_codec_flags=(-DWITH_FFMPEG=OFF -DWITH_APPLE_VIDEOTOOLBOX=ON -DWITH_MACAUDIO=OFF)
    if [[ -z "$openssl_root" ]] && command -v brew >/dev/null 2>&1; then
        openssl_root=$(brew --prefix openssl@3)
    fi
    # Clang does not search Homebrew's Apple Silicon prefix by default.
    c_flags+=" -I\"$(pkg-config --variable=includedir opus)\""
fi
if [[ -n "$openssl_root" ]]; then
    platform_flags+=("-DOPENSSL_ROOT_DIR=$openssl_root")
    export PKG_CONFIG_PATH="$openssl_root/lib/pkgconfig${PKG_CONFIG_PATH:+:$PKG_CONFIG_PATH}"
    # FreeRDP marks its OpenSSL include as SYSTEM. Apple Clang can find a
    # different OpenSSL at /usr/local/include first. Use a distinct -I root.
    openssl_include="$build_dir/openssl-include"
    mkdir -p "$openssl_include"
    if [[ -L "$openssl_include/openssl" ]]; then
        test "$(readlink "$openssl_include/openssl")" = "$openssl_root/include/openssl"
    else
        test -d "$openssl_root/include/openssl"
        ln -s "$openssl_root/include/openssl" "$openssl_include/openssl"
    fi
    c_flags+=" -I\"$openssl_include\""
    cxx_flags+=" -I\"$openssl_include\""
fi

# Keep the runtime paths of the Arch package independent of its staging directory.
runtime_prefix="$build_dir/freerdp-prefix"
if [[ $(uname -s) == Linux && ${SHEPRDR_ARCH_PACKAGE:-} == 1 ]]; then
    runtime_prefix=/usr/lib/sheprdr
    # The bridge provides its own audio device. Avoid picking up a local
    # sndio ABI that may be missing on the machine running the package.
    freerdp_codec_flags+=(-DWITH_SNDIO=OFF)
fi
cmake -U '*OPENSSL*' -S "$source_dir/freerdp" -B "$build_dir/freerdp" \
    -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX="$runtime_prefix" \
    "-DCMAKE_C_FLAGS=$c_flags" "-DCMAKE_CXX_FLAGS=$cxx_flags" \
    -DWITH_CLIENT_COMMON=ON -DWITH_CLIENT=OFF -DWITH_SERVER=OFF \
    -DWITH_SAMPLE=OFF -DBUILD_TESTING=OFF -DWITH_MANPAGES=OFF \
    -DWITH_X11=OFF -DWITH_WAYLAND=OFF -DWITH_SWSCALE=OFF \
    -DCHANNEL_CLIPRDR=ON -DCHANNEL_DISP=ON -DCHANNEL_RDPGFX=ON -DCHANNEL_DRDYNVC=ON \
    -DCHANNEL_RDPSND=ON -DCHANNEL_RDPSND_CLIENT=ON -DCHANNEL_RDPECAM_CLIENT=OFF \
    "${platform_flags[@]}" "${freerdp_codec_flags[@]}"
cmake --build "$build_dir/freerdp" --parallel "$jobs"
cmake --install "$build_dir/freerdp" --prefix "$build_dir/freerdp-prefix"

moonlight_flags=(-DBUILD_SHARED_LIBS=OFF)
moonlight_c_flags=$c_flags
# New Clang versions flag debug-only counters in the pinned release build.
if printf '\n' | "${CC:-cc}" -x c -fsyntax-only -Werror=unknown-warning-option \
    -Wno-error=unused-but-set-global - >/dev/null 2>&1; then
    moonlight_c_flags+=" -Wno-error=unused-but-set-global"
fi
cmake -U '*OPENSSL*' -S "$source_dir/moonlight-common-c" -B "$build_dir/moonlight-common-c" \
    -DCMAKE_BUILD_TYPE=Release "-DCMAKE_C_FLAGS=$moonlight_c_flags" \
    "${platform_flags[@]}" "${moonlight_flags[@]}"
cmake --build "$build_dir/moonlight-common-c" --parallel "$jobs"
