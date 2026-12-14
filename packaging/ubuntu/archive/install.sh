#!/bin/sh
# Install Squeeze on Ubuntu 24.04. Running this again upgrades the package.
# This never starts the web server or edits /etc/squeeze/server.nut.
set -eu

install_squeeze() {
    if [ ! -r /etc/os-release ]; then
        echo "This installer supports Ubuntu 24.04 (Noble)." >&2
        exit 1
    fi
    . /etc/os-release
    if [ "${ID:-}" != ubuntu ] || [ "${VERSION_CODENAME:-}" != noble ]; then
        echo "This installer supports Ubuntu 24.04 (Noble)." >&2
        exit 1
    fi
    arch=$(dpkg --print-architecture)
    case "$arch" in
        amd64|arm64) ;;
        *) echo "Squeeze requires amd64 or arm64." >&2; exit 1 ;;
    esac
    as_root() {
        if [ "$(id -u)" = 0 ]; then "$@"; else sudo "$@"; fi
    }

    repo=https://squeeze.ooblerg.xyz/apt
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    curl -fsS "$repo/squeeze-archive-keyring.gpg" -o "$tmp/key.gpg"
    # RSA signing key 4C4D 907E 620B 8E74 6E9B 3847 7777 8DC9 45CD 8297
    sha=65f1cef68efa3236b73998639ba0c6fd2d06da2820971fc5d14d68da7833b8c3
    (cd "$tmp" && printf '%s  key.gpg\n' "$sha" | sha256sum -c -)

    keyring=/etc/apt/keyrings/squeeze.gpg
    list=/etc/apt/sources.list.d/squeeze.list
    printf 'deb [arch=%s signed-by=%s] %s noble main\n' "$arch" "$keyring" "$repo" >"$tmp/squeeze.list"
    as_root install -d -m 0755 /etc/apt/keyrings
    as_root install -m 0644 "$tmp/key.gpg" "$keyring"
    as_root install -m 0644 "$tmp/squeeze.list" "$list"
    # A failure in an unrelated repository must not block installation.
    # Keep the other indexes, especially Ubuntu's dependency lists.
    refresh() {
        as_root apt-get -o Dir::Etc::sourcelist="$1" -o Dir::Etc::sourceparts=- \
            -o APT::Get::List-Cleanup=false -o APT::Update::Error-Mode=any update
    }
    echo 'Checking the signed Squeeze repository...'
    refresh "$list"
    ubuntu=/etc/apt/sources.list.d/ubuntu.sources
    if [ -s "$ubuntu" ]; then
        refresh "$ubuntu"
    elif ! apt-get -s install squeeze >/dev/null 2>&1; then
        # Custom mirror layouts may need their initial dependency indexes.
        as_root apt-get update || echo 'Some sources failed. Trying available indexes.' >&2
    fi
    echo 'Installing Squeeze...'
    as_root apt-get install -y squeeze
    /usr/bin/squeeze version
    echo 'Installed /usr/bin/squeeze. Try squeeze new my-blog to create an app.'
    if [ ! -f /etc/squeeze/server.nut ]; then
        echo 'To use the server, run sudo squeeze init and then sudo squeeze enable.'
    else
        echo 'Existing configuration retained. Review it before running sudo squeeze restart.'
    fi
}

# Keep the invocation last so a partial download cannot start installation.
install_squeeze
