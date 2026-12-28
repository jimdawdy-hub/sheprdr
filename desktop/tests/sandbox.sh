#!/usr/bin/env bash
# Run from the repo root on an Arch-style host. No host sockets, devices,
# session bus, desktop, writable mounts or routes outside the sandbox.
set -euo pipefail
build=$(realpath "$1")
shift
prefix=$(realpath vendor/build/freerdp-prefix)
exec bwrap --unshare-all --die-with-parent --new-session --clearenv \
    --setenv PATH /usr/bin --setenv HOME /data/guest --setenv XDG_RUNTIME_DIR /data/session \
    --setenv LANG C.UTF-8 --setenv QT_QPA_PLATFORM xcb --setenv LIBGL_ALWAYS_SOFTWARE 1 \
    --setenv __EGL_VENDOR_LIBRARY_FILENAMES /usr/share/glvnd/egl_vendor.d/50_mesa.json \
    --ro-bind /usr /usr --symlink usr/lib /lib --symlink usr/lib /lib64 --symlink usr/bin /bin \
    --ro-bind "$(dirname "$0")/relay.sh" /usr/bin/ssh \
    --ro-bind /etc/ssl/openssl.cnf /etc/ssl/openssl.cnf --ro-bind /etc/fonts /etc/fonts --ro-bind /etc/ssl/certs /etc/ssl/certs \
    --ro-bind /etc/ld.so.cache /etc/ld.so.cache --ro-bind /etc/localtime /etc/localtime \
    --proc /proc --dev /dev --tmpfs /dev/shm --tmpfs /data --symlink data /tmp --setenv TMPDIR /data --dir /run --dir /var \
    --dir /data/guest --dir /data/session --ro-bind "$prefix" "$prefix" \
    --ro-bind "$(dirname "$0")/nested.sh" /nested.sh --ro-bind "$build" /client --chdir /data/guest -- /bin/bash -eu -c '
        ulimit -c 0
        chmod 700 /data/session
        test ! -e /dev/uinput
        test "$(ip -o link show | cut -d: -f2)" = " lo"
        echo "127.0.0.1 localhost" > /etc/hosts
        echo "guest:x:$(id -u):$(id -g):guest:/data/guest:/bin/bash" > /etc/passwd
        mkdir -p /var/lib/xkb /tmp/.X11-unix
        chmod 1777 /tmp/.X11-unix
        touch /run/sheprdr-test
        if [[ $1 == wayland ]]; then
            dbus-uuidgen --ensure=/etc/machine-id
            export DISPLAY=:71
            Xvfb :71 -ac -screen 0 1600x900x24 -nolisten tcp >/dev/null 2>&1 &
            for n in {1..100}; do xdpyinfo >/dev/null 2>&1 && break; sleep .05; done
            xdpyinfo >/dev/null
            exec timeout 240s dbus-run-session -- bash /nested.sh "$2"
        fi
        shift
        Xvfb :72 -ac -extension GLX -screen 0 1280x720x24 -nolisten tcp >/dev/null 2>&1 &
        Xvfb :71 -ac -extension GLX -screen 0 1600x900x24 -nolisten tcp >/dev/null 2>&1 &
        for n in {1..100}; do
            if [ -S /tmp/.X11-unix/X72 ] && [ -S /tmp/.X11-unix/X71 ]; then break; fi
            sleep 0.05
        done
        for display in :71 :72; do DISPLAY=$display xdpyinfo >/dev/null; done
        DISPLAY=:72 /client/pattern >/dev/null 2>&1 &
        export DISPLAY=:71
        if (( $# == 0 )); then set -- wrongPin pairAndResume bothTiles; fi
        exec timeout 240s /client/live_test "$@"
    ' sandbox "$@"
