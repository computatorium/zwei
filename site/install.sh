#!/bin/sh
set -eu

repo='computatorium/zwei'
fail() { printf '%s\n' "$*" >&2; exit 1; }
at_least() {
    awk -v version="$1" -v major="$2" -v minor="$3" 'BEGIN {
        split(version, v, ".")
        exit !(v[1]+0 > major || (v[1]+0 == major && v[2]+0 >= minor))
    }'
}
confirm() {
    [ "$interactive" = yes ] && ( : </dev/tty ) 2>/dev/null || return 1
    {
        printf '%s [y/N] ' "$1"
        IFS= read -r answer || return 1
        case "$answer" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
    } </dev/tty >/dev/tty
}
check_apple_tools() {
    if ! xcode-select -p >/dev/null 2>&1; then
        if confirm "Install Apple's Command Line Tools?"; then xcode-select --install || true; fi
        fail "Install Command Line Tools with xcode-select --install, finish Apple's installer, then run this script again."
    fi
    sdk=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null) || sdk=''
    swiftc=$(xcrun --find swiftc 2>/dev/null) || swiftc=''
    swift_version=''
    if [ -n "$swiftc" ]; then
        swift_version=$("$swiftc" --version 2>&1 | sed -n 's/.*Swift version \([0-9][0-9.]*\).*/\1/p' | head -1)
    fi
    if ! at_least "$sdk" 26 0 || ! at_least "$swift_version" 6 2; then
        fail "Update Command Line Tools or select Xcode 26 or later. The build needs the macOS 26 SDK and Swift 6.2 or later."
    fi
    PATH="$(dirname "$swiftc"):$PATH"
    SDKROOT=$(xcrun --sdk macosx --show-sdk-path) || fail "Could not find the macOS SDK. Run xcode-select --install, then rerun this script."
    CC=/usr/bin/clang CXX=/usr/bin/clang++
    CFLAGS="-isysroot $SDKROOT" CPPFLAGS="-isysroot $SDKROOT" CXXFLAGS="-isysroot $SDKROOT"
    export PATH SDKROOT CC CXX CFLAGS CPPFLAGS CXXFLAGS
}
rust_ready() {
    command -v cargo >/dev/null 2>&1 && command -v rustc >/dev/null 2>&1 || return 1
    version=$(rustc --version 2>/dev/null | awk '{print $2}')
    at_least "$version" 1 88 && [ -f "$(rustc --print sysroot)/share/doc/rust/COPYRIGHT-library.html" ]
}
check_rust() {
    rust_ready && return
    manager=$(command -v rustup || true)
    if [ -z "$manager" ]; then
        command -v brew >/dev/null 2>&1 || fail "Install Rust 1.88 or later with rust-docs (https://rustup.rs), then rerun this script."
        confirm "Install rustup with Homebrew for this build?" || fail "Install Rust 1.88 or later and rust-docs, then rerun this script."
        brew install rustup
        manager="$(brew --prefix rustup)/bin/rustup"
    fi
    confirm "Install the stable Rust toolchain and rust-docs with rustup?" ||
        fail "Run rustup toolchain install stable --profile minimal --component rust-docs, select that toolchain, and rerun this script."
    "$manager" toolchain install stable --profile minimal --component rust-docs
    compiler=$("$manager" which --toolchain stable rustc)
    PATH="$(dirname "$compiler"):$PATH"
    export PATH
    rust_ready || fail "Rust 1.88 or later, Cargo and rust-docs are required."
}

install_zwei() {
    dir=''
    interactive=yes
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --dir)
                [ "$#" -ge 2 ] || fail "Supply a directory after --dir."
                case "$2" in ''|-*) fail "Supply a directory after --dir." ;; esac
                dir=$2; shift 2 ;;
            --no-launch) shift ;;
            --non-interactive) interactive=no; shift ;;
            *) fail "Usage: install.sh [--dir directory] [--no-launch] [--non-interactive]" ;;
        esac
    done
    [ "$(uname -s)" = Darwin ] && at_least "$(sw_vers -productVersion)" 26 0 || fail "Zwei needs macOS 26 or later."
    tmp=$(mktemp -d)
    trap 'rm -rf "$tmp"' EXIT
    trap 'exit 1' HUP INT TERM
    latest="https://api.github.com/repos/$repo/releases/latest"
    curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --connect-timeout 10 --max-time 30 --max-filesize 2097152 -o "$tmp/release.json" "$latest" ||
        fail "Could not fetch a published Zwei release. Check https://github.com/$repo/releases."
    tag=$(plutil -extract tag_name raw -o - "$tmp/release.json") || fail "No release tag in GitHub's response."
    case "$tag" in ''|*[!a-zA-Z0-9.-]*) fail "Unexpected release tag." ;; esac
    printf '%s\n' "$tag" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.-]+)?$' || fail "Unexpected release tag."
    check_apple_tools
    check_rust
    case "$dir" in ''|/*) ;; *) dir="$PWD/$dir" ;; esac
    (
        export GIT_ALLOW_PROTOCOL=https GIT_TERMINAL_PROMPT=0 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
        git init --quiet --template= "$tmp/source"
        cd "$tmp/source"
        git -c http.followRedirects=false fetch --quiet --depth=1 --no-tags "https://github.com/$repo.git" "refs/tags/$tag"
        commit=$(git rev-parse --verify 'FETCH_HEAD^{commit}')
        git -c core.hooksPath=/dev/null checkout --quiet --detach "$commit"
    )
    cd "$tmp/source"
    version=$(sed -n 's/^version = "\([^"]*\)"$/\1/p' Cargo.toml | head -1)
    [ "v$version" = "$tag" ] || fail "Cargo.toml version differs from the GitHub release tag."
    printf 'Building Zwei %s from source.\n' "$version"
    set -- --install --no-launch
    if [ -n "$dir" ]; then set -- "$@" --dir "$dir"; fi
    ./scripts/bundle.sh "$@"
    printf 'Open Zwei from its installation directory.\n'
}
install_zwei "$@"
