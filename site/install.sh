#!/bin/sh
# Installs, updates, repairs or uninstalls Zwei. Safe to stop and rerun at any point.
set -eu

repo='computatorium/zwei'
case "${HOME:-}" in /?*) [ -d "$HOME" ] ;; *) false ;; esac || { echo "Set HOME to your home folder, then run this again." >&2; exit 1; }
[ "$(id -u)" -ne 0 ] || { echo "Run this without sudo. It asks for your password only if it needs it." >&2; exit 1; }
bundle_id='net.computatorium.zwei'
cache="$HOME/Library/Caches/Zwei/install"
previous="$cache/previous"
log="$HOME/Library/Logs/Zwei/install.log"
total=6
n=0
child=''
tailer=''
locked=no
interactive=yes
was_running=no
reopen=''


if [ -t 1 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != dumb ]; then
    e=$(printf '\033')
    B="$e[1m" D="$e[2m" R="$e[0m" RED="$e[31m" GRN="$e[32m" YLW="$e[33m" BLU="$e[34m" MAG="$e[35m" CYN="$e[36m" CL="$e[2K"
    tty=yes
else
    B='' D='' R='' RED='' GRN='' YLW='' BLU='' MAG='' CYN='' CL=''
    tty=no
fi

say() { printf '%s\n' "$*"; }
step() { n=$((n + 1)); printf '\n%s%s[%d/%d]%s %s%s%s\n' "$B" "$MAG" "$n" "$total" "$R" "$B" "$*" "$R"; }
ok() { printf '  %s✓%s %s\n' "$GRN" "$R" "$*"; }
note() { printf '  %s•%s %s\n' "$CYN" "$R" "$*"; }
warn() { printf '  %s!%s %s\n' "$YLW" "$R" "$*" >&2; }
hint() { printf '    %s%s%s\n' "$D" "$*" "$R" >&2; }
logged() { printf '\n[%s] $ %s\n' "$(date '+%H:%M:%S')" "$*" >> "$log"; }

fail() {
    printf '\n  %s%s✗ %s%s\n' "$RED" "$B" "$1" "$R" >&2
    shift
    for line in "$@"; do hint "$line"; done
    if [ -s "$log" ]; then hint "Full log: $log"; fi
    hint "Then run the same command again. It picks up where it left off."
    if [ "$tty" = no ] && [ "$interactive" = no ]; then
        osascript -e 'display notification "See ~/Library/Logs/Zwei/install.log, then try again." with title "Zwei could not update"' >/dev/null 2>&1 || true
    fi
    exit 1
}

# Stops a process and everything it started, so an interrupted build leaves nothing running.
kill_tree() {
    for kid in $(pgrep -P "$1" 2>/dev/null); do kill_tree "$kid"; done
    kill -TERM "$1" 2>/dev/null || true
}

cleanup() {
    status=$?
    set +e
    if [ -n "$child" ]; then
        kill_tree "$child"
        wait "$child" 2>/dev/null
    fi
    [ -z "$tailer" ] || kill "$tailer" 2>/dev/null
    # Backups belong to whichever run holds the lock; a failed run puts them back and reopens Zwei.
    if [ "$status" -ne 0 ] && [ "$locked" = yes ]; then
        restore_source
        restore_backups
        if [ "$was_running" = yes ] && [ -n "$reopen" ]; then open "$reopen" 2>/dev/null; fi
    fi
    [ "$locked" = no ] || rm -rf "$cache.lock"
    [ "$tty" = no ] || printf '\r%s' "$CL" 2>/dev/null
    exit "$status"
}

at_least() {
    awk -v version="$1" -v major="$2" -v minor="$3" 'BEGIN {
        split(version, v, ".")
        exit !(v[1]+0 > major || (v[1]+0 == major && v[2]+0 >= minor))
    }'
}

confirm() {
    [ "$interactive" = yes ] && ( : </dev/tty ) 2>/dev/null || return 1
    {
        printf '  %s?%s %s %s[y/N]%s ' "$BLU" "$R" "$1" "$D" "$R"
        IFS= read -r answer || return 1
        case "$answer" in y|Y|yes|YES) return 0 ;; *) return 1 ;; esac
    } </dev/tty >/dev/tty
}

valid_repo() {
    case "$1" in *[!A-Za-z0-9_./-]*|.*|*/.*|*/*/*) return 1 ;; ?*/?*) return 0 ;; esac
    return 1
}

valid_tag() {
    case "$1" in *[!A-Za-z0-9.-]*) return 1 ;; esac
    printf '%s\n' "$1" | grep -Eq '^v[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.-]+)?$'
}

brew_path() {
    for b in "$(command -v brew 2>/dev/null || true)" /opt/homebrew/bin/brew /usr/local/bin/brew; do
        if [ -n "$b" ] && [ -x "$b" ]; then say "$b"; return 0; fi
    done
    return 1
}

homebrew() {
    b=$(brew_path) || return 127
    HOMEBREW_NO_AUTO_UPDATE=1 "$b" "$@"
}

cask_installed() { [ -d /opt/homebrew/Caskroom/zwei ] || [ -d /usr/local/Caskroom/zwei ]; }

# run <label> command…: logs the output and shows a spinner, or streams it with --verbose.
run() {
    label=$1
    shift
    logged "$@"
    "$@" </dev/null >> "$log" 2>&1 &
    child=$!
    start=$(date +%s)
    if [ "$verbose" = yes ] || [ "$tty" = no ]; then
        note "$label"
        tail -n 0 -f "$log" 2>/dev/null &
        tailer=$!
        if wait "$child"; then rc=0; else rc=$?; fi
        { kill "$tailer" && wait "$tailer"; } 2>/dev/null || true
        child='' tailer=''
        return "$rc"
    fi
    i=0
    while kill -0 "$child" 2>/dev/null; do
        case $((i % 8)) in
            0) f='⠋' ;; 1) f='⠙' ;; 2) f='⠹' ;; 3) f='⠸' ;; 4) f='⠼' ;; 5) f='⠴' ;; 6) f='⠦' ;; *) f='⠧' ;;
        esac
        s=$(($(date +%s) - start))
        printf '\r%s  %s%s%s %s %s%d:%02d%s' "$CL" "$CYN" "$f" "$R" "$label" "$D" $((s / 60)) $((s % 60)) "$R"
        i=$((i + 1))
        sleep 0.1 2>/dev/null || sleep 1
    done
    if wait "$child"; then rc=0; else rc=$?; fi
    child=''
    s=$(($(date +%s) - start))
    printf '\r%s' "$CL"
    if [ "$rc" -eq 0 ]; then ok "$label ${D}($((s / 60)):$(printf '%02d' $((s % 60))))${R}"; fi
    return "$rc"
}

show_log_tail() {
    printf '\n  %sLast lines of the log:%s\n' "$D" "$R" >&2
    tail -n 25 "$log" | sed "s/^/    ${D}│${R} /" >&2
}

lock() {
    mkdir -p "$(dirname "$cache")"
    exec 9>> "$cache/install.lock"
    /usr/bin/lockf -s -t 0 9 || fail "Another Zwei install is running." "Wait for it to finish."
    # Keep the PID lock for older installers that share this cache.
    if ! mkdir "$cache.lock" 2>/dev/null; then
        other=$(cat "$cache.lock/pid" 2>/dev/null || true)
        # A live pid counts only while it is still a shell; pids are reused after a crash or restart.
        if [ -n "$other" ] && kill -0 "$other" 2>/dev/null &&
            case "$(ps -o comm= -p "$other" 2>/dev/null)" in *sh) true ;; *) false ;; esac; then
            fail "Another Zwei install is running (process $other)." "Wait for it to finish."
        fi
        if [ -z "$other" ] && [ -z "$(find "$cache.lock" -maxdepth 0 -mmin +1 2>/dev/null)" ]; then
            fail "Another Zwei install is starting." "Wait a moment."
        fi
        rm -rf "$cache.lock"
        mkdir "$cache.lock" 2>/dev/null || fail "Another Zwei install is starting." "Wait a moment."
    fi
    locked=yes
    echo $$ > "$cache.lock/pid"
}

check_mac() {
    [ "$(uname -s)" = Darwin ] || fail "Zwei runs on macOS only."
    os=$(sw_vers -productVersion)
    at_least "$os" 26 0 || fail "Zwei needs macOS 26 or later. This Mac has macOS $os." "Update macOS in System Settings → General → Software Update."
    ok "macOS $os on $(uname -m)"
    free=$(df -Pk "$HOME" | awk 'NR == 2 { print int($4 / 1048576) }')
    if [ "${free:-0}" -lt 4 ]; then
        fail "Only ${free:-0} GB free. The build needs about 4 GB." "Free some space, then run this again."
    fi
    ok "${free} GB free"
}

check_apple_tools() {
    if ! xcode-select -p >/dev/null 2>&1; then
        if confirm "Install Apple's Command Line Tools now?"; then xcode-select --install >/dev/null 2>&1 || true; fi
        fail "Apple's Command Line Tools are missing." "Run: xcode-select --install" "Finish Apple's installer window first."
    fi
    if xcrun clang --version 2>&1 | grep -qi license; then
        fail "Xcode's license hasn't been accepted." "Run: sudo xcodebuild -license accept"
    fi
    xcrun --find clang >/dev/null 2>&1 || fail "Apple's compiler tools don't work." "Run: xcode-select --install"
    sdk=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null) || sdk=''
    swiftc=$(xcrun --find swiftc 2>/dev/null) || swiftc=''
    swift_version=''
    if [ -n "$swiftc" ]; then
        swift_version=$("$swiftc" --version 2>&1 | sed -n 's/.*Swift version \([0-9][0-9.]*\).*/\1/p' | head -1)
    fi
    if ! at_least "$sdk" 26 0 || ! at_least "$swift_version" 6 2; then
        fail "Zwei needs the macOS 26 SDK and Swift 6.2 or later (found SDK ${sdk:-none}, Swift ${swift_version:-none})." \
            "Update Command Line Tools in System Settings → General → Software Update," \
            "or select Xcode 26 with: sudo xcode-select -s /Applications/Xcode.app"
    fi
    PATH="$(dirname "$swiftc"):$PATH"
    export PATH
    # Builds of releases before 0.1.1 rely on these; scripts/dev sets the same.
    [ -d "${SDKROOT:-}" ] || SDKROOT=$(xcrun --sdk macosx --show-sdk-path) || SDKROOT=''
    [ -d "$SDKROOT" ] || fail "Could not find the macOS SDK." "Run: xcode-select --install"
    : "${CC:=/usr/bin/clang}" "${CXX:=/usr/bin/clang++}"
    export SDKROOT CC CXX
    case "$SDKROOT" in
        *[[:space:]]*) ;;
        *) : "${CFLAGS=-isysroot $SDKROOT}" "${CPPFLAGS=-isysroot $SDKROOT}" "${CXXFLAGS=-isysroot $SDKROOT}"
           export CFLAGS CPPFLAGS CXXFLAGS ;;
    esac
    probe="$cache/probe"
    mkdir -p "$probe"
    printf '#include <string.h>\nint main(void) { return (int)strlen(""); }\n' > "$probe/t.c"
    if ! "$CC" -isysroot "$SDKROOT" -o "$probe/t" "$probe/t.c" > "$probe/out" 2>&1; then
        cat "$probe/out" >> "$log"
        if grep -q "file not found" "$probe/out" && [ "$(xcode-select -p)" = /Library/Developer/CommandLineTools ]; then
            fail "The C compiler can't find system headers." "Reinstall Command Line Tools:" \
                "  sudo rm -rf /Library/Developer/CommandLineTools && xcode-select --install"
        fi
        show_log_tail
        fail "The C compiler doesn't work."
    fi
    ok "macOS SDK $sdk, Swift $swift_version"
}

# Rust must build for the same CPU as Swift, or the app fails to link.
rust_ready() {
    command -v cargo >/dev/null 2>&1 && command -v rustc >/dev/null 2>&1 || return 1
    rust_version=$(rustc --version 2>/dev/null | awk '{print $2}')
    rust_host=$(rustc -vV 2>/dev/null | sed -n 's/^host: //p')
    at_least "$rust_version" 1 88 && [ -f "$(rustc --print sysroot)/share/doc/rust/COPYRIGHT-library.html" ] &&
        [ "$rust_host" = "$host" ]
}

check_rust() {
    for bin in "${CARGO_HOME:-$HOME/.cargo}/bin" /opt/homebrew/opt/rustup/bin /usr/local/opt/rustup/bin; do
        case ":$PATH:" in *":$bin:"*) ;; *) [ ! -d "$bin" ] || PATH="$bin:$PATH" ;; esac
    done
    export PATH
    case "$(uname -m)" in arm64) host=aarch64-apple-darwin ;; *) host=x86_64-apple-darwin ;; esac
    rust_host=''
    if rust_ready; then ok "Rust $rust_version"; return; fi
    case "$rust_host" in ''|"$host") ;; *) warn "Your Rust builds for $rust_host, but this Mac needs $host." ;; esac
    toolchain="stable-$host"
    manager=$(command -v rustup || true)
    if [ -z "$manager" ]; then
        brew_path >/dev/null ||
            fail "Zwei needs Rust 1.88 or later for $host." "Install it from https://rustup.rs and choose the default options."
        confirm "Install rustup with Homebrew?" ||
            fail "Zwei needs Rust 1.88 or later for $host." "Run: brew install rustup"
        run "Installing rustup" homebrew install rustup || { show_log_tail; fail "Homebrew could not install rustup."; }
        manager="$(homebrew --prefix rustup)/bin/rustup"
    fi
    confirm "Install the stable Rust toolchain for $host with rustup?" ||
        fail "Zwei needs Rust 1.88 or later for $host with rust-docs." "Run: rustup toolchain install $toolchain --profile minimal --component rust-docs"
    run "Installing Rust" "$manager" toolchain install "$toolchain" --profile minimal --component rust-docs ||
        { show_log_tail; fail "rustup could not install Rust."; }
    compiler=$("$manager" which --toolchain "$toolchain" rustc) || fail "rustup could not find the Rust it installed."
    PATH="$(dirname "$compiler"):$PATH"
    export PATH
    rust_ready || fail "Rust 1.88 or later for $host, Cargo and rust-docs are required." \
        "Run: rustup default $toolchain && rustup component add rust-docs"
    ok "Rust $rust_version"
}

latest_tag() {
    if curl -q --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --connect-timeout 15 --speed-limit 1024 --speed-time 60 --max-filesize 2097152 -o "$cache/release.json" \
        "https://api.github.com/repos/$repo/releases/latest" 2>> "$log"; then
        plutil -extract tag_name raw -o - "$cache/release.json" 2>/dev/null && return
    fi
    # GitHub's API allows 60 requests an hour; git itself isn't rate limited.
    GIT_TERMINAL_PROMPT=0 git ls-remote --tags --refs "https://github.com/$repo.git" 'v*' 2>> "$log" |
        sed -n 's|.*refs/tags/v\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)$|\1|p' |
        sort -t. -k1,1n -k2,2n -k3,3n | tail -1 | sed 's/^/v/'
}

# Keep one fetched release and reuse the build folders across releases.
fetch_source() (
    export GIT_ALLOW_PROTOCOL=https GIT_TERMINAL_PROMPT=0 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CEILING_DIRECTORIES="$cache"
    if [ ! -d "$src/.git" ]; then
        rm -rf "$src" && git init --quiet --template= "$src" || exit 1
    fi
    ref="refs/zwei-cache/$repo/$tag"
    commit=$(git -C "$src" rev-parse --verify "$ref^{commit}" 2>/dev/null) || commit=''
    cached=yes
    if [ -z "$commit" ]; then
        cached=no
        git -C "$src" -c http.followRedirects=false fetch --quiet --depth=1 --no-tags "https://github.com/$repo.git" "refs/tags/$tag" || exit 1
        commit=$(git -C "$src" rev-parse --verify 'FETCH_HEAD^{commit}') || exit 1
    fi
    git -C "$src" -c core.hooksPath=/dev/null checkout --quiet --force --detach "$commit" || exit 1
    git -C "$src" diff --quiet HEAD -- || exit 1
    git -C "$src" clean --quiet -ffdx -e /app/.build || exit 1
    [ "v$(sed -n 's/^version = "\([^"]*\)"$/\1/p' "$src/Cargo.toml" | head -1)" = "$tag" ] || exit 1
    [ "$cached" = no ] || exit 0
    git -C "$src" update-ref "$ref" "$commit" || exit 1
    git -C "$src" for-each-ref --format='%(refname)' refs/zwei-cache | while IFS= read -r old_ref; do
        [ "$old_ref" = "$ref" ] || git -C "$src" update-ref -d "$old_ref" || exit 1
    done || exit 1
    git -C "$src" -c gc.reflogExpire=now -c gc.reflogExpireUnreachable=now gc --prune=now --quiet || exit 1
)

restore_source() {
    old_source="$cache/source.previous"
    if [ -d "$old_source" ]; then
        rm -rf "$cache/source"
        mv "$old_source" "$cache/source"
    fi
}

get_source() {
    tag=$want_tag
    [ -n "$tag" ] || tag=$(latest_tag) || tag=''
    valid_tag "$tag" || fail "Could not find a Zwei release." "Check your connection and https://github.com/$repo/releases"
    src="$cache/source"
    if ! run "Preparing Zwei ${tag#v}" fetch_source; then
        if [ -d "$src/.git" ]; then
            warn "Could not prepare this release. Retrying with a fresh checkout."
            old_source="$cache/source.previous"
            mv "$src" "$old_source"
            if ! run "Downloading Zwei ${tag#v}" fetch_source; then
                restore_source
                show_log_tail
                fail "Could not prepare Zwei ${tag#v} from GitHub." "Check your connection and release tag."
            fi
            rm -rf "$old_source"
        else
            show_log_tail
            fail "Could not download Zwei ${tag#v} from GitHub." "Check your connection."
        fi
    fi
    version=${tag#v}
}

# Tags before 0.1.1 ship scripts/bundle.sh; later ones scripts/dev.
bundle() { run "$1" sh -c 'cd "$1" && if [ -f scripts/dev ]; then sh scripts/dev bundle; else ./scripts/bundle.sh; fi' sh "$src"; }

build() {
    export CARGO_TARGET_DIR="$cache/target"
    if bundle "Building Zwei $version (first builds take a few minutes)"; then return; fi
    warn "The build failed. Trying once more."
    if bundle "Building Zwei $version again"; then return; fi
    warn "The build failed again. Clearing the Swift build cache."
    rm -rf "$src/app/.build"
    if ! bundle "Rebuilding Zwei $version"; then
        show_log_tail
        fail "Zwei $version did not build." "If the log names a missing tool or header, reinstall Command Line Tools:" \
            "  sudo rm -rf /Library/Developer/CommandLineTools && xcode-select --install" \
            "Report other errors at https://github.com/$repo/issues with the log attached."
    fi
}

is_zwei() {
    [ -d "$1" ] && [ -x "$1/Contents/MacOS/Zwei" ] || return 1
    case "$(plutil -extract CFBundleIdentifier raw -o - "$1/Contents/Info.plist" 2>/dev/null)" in
        "$bundle_id") return 0 ;;
    esac
    return 1
}

quit_zwei() {
    me=$(id -u)
    pid=$(pgrep -xu "$me" Zwei | head -1)
    [ -n "$pid" ] || return 0
    exe=$(ps -ww -o comm= -p "$pid" 2>/dev/null) || exe=''
    case "$exe" in
        /*/Contents/MacOS/Zwei)
            running_app=${exe%/Contents/MacOS/Zwei}
            if is_zwei "$running_app"; then reopen=$running_app; fi ;;
    esac
    was_running=yes
    note "Quitting the running Zwei"
    if [ -n "$1" ]; then "$1" app stop </dev/null >> "$log" 2>&1 || true; fi
    i=0
    while pgrep -xu "$me" Zwei >/dev/null 2>&1 && [ "$i" -lt 25 ]; do sleep 0.2; i=$((i + 1)); done
    if pgrep -xu "$me" Zwei >/dev/null 2>&1; then
        fail "Zwei is still running." "Quit it from the menu bar, then run this again."
    fi
}

# trash <path> <name>: moves a path to the Trash under a unique name. Never deletes.
trash() {
    mkdir -p "$HOME/.Trash" 2>/dev/null || true
    name="$2 $(date '+%Y-%m-%d %H.%M.%S') $(printf '%s' "$1" | cksum | cut -c1-6)"
    case "$1" in *.app) name="$name.app" ;; esac
    if mv "$1" "$HOME/.Trash/$name" 2>/dev/null; then return 0; fi
    warn "Couldn't move $1 to the Trash. Remove it yourself when you're ready."
    return 1
}

# each_backup <function>: calls function <slot> <original path> for every backup.
each_backup() {
    for slot in "$previous"/*; do
        if [ -f "$slot/from" ] && [ -e "$slot/Zwei.app" ]; then "$1" "$slot" "$(cat "$slot/from")"; fi
    done
}

drop_slot() { rm -f "$1/from"; rmdir "$1" 2>/dev/null || true; }

restore_one() {
    if [ ! -e "$2" ] && mv "$1/Zwei.app" "$2"; then drop_slot "$1"; reopen=$2; warn "Put your previous Zwei back at $2"; fi
}

trash_one() {
    if trash "$1/Zwei.app" "Zwei (replaced)"; then drop_slot "$1"; ok "Moved the old $2 to the Trash"; fi
}

restore_backups() { each_backup restore_one; }
trash_backups() { each_backup trash_one; }

# Lists the zwei command links that point into any Zwei.app, including broken ones.
zwei_links() {
    for link in "$HOME/.local/bin/zwei" /usr/local/bin/zwei /opt/homebrew/bin/zwei; do
        [ -L "$link" ] || continue
        case "$(readlink "$link")" in */Zwei.app/Contents/Helpers/zwei) say "$link" ;; esac
    done
}

relink_cli() {
    helper="$1/Contents/Helpers/zwei"
    zwei_links | while IFS= read -r link; do
        [ "$(readlink "$link")" != "$helper" ] || continue
        if ln -sfn "$helper" "$link" 2>/dev/null; then
            ok "Updated $link"
        else
            warn "$link still points to an old Zwei. Update that link to $helper."
        fi
    done
}

# Lists every Zwei.app on this Mac outside the Trash, build folders and disk images.
zwei_copies() {
    {
        say /Applications/Zwei.app "$HOME/Applications/Zwei.app"
        mdfind "kMDItemCFBundleIdentifier == '$bundle_id'" 2>/dev/null
    } | sort -u | while IFS= read -r copy; do
        case "$copy" in "$HOME/Library/Caches/Zwei"/*|"$HOME/.Trash"/*|/Volumes/*|*/.build/*|*/dist/*) continue ;; esac
        if is_zwei "$copy"; then say "$copy"; fi
    done
}

select_destination() {
    target_dir=$want_dir
    if [ -z "$target_dir" ]; then
        for candidate in /Applications "$HOME/Applications"; do
            if is_zwei "$candidate/Zwei.app"; then target_dir=$candidate; break; fi
        done
    fi
    if [ -z "$target_dir" ]; then
        if [ -w /Applications ]; then target_dir=/Applications; else target_dir="$HOME/Applications"; fi
    fi
    mkdir -p "$target_dir" 2>/dev/null || fail "Could not create $target_dir." "Choose another folder with --dir."
    [ -w "$target_dir" ] || fail "Can't write to $target_dir." "Choose another folder with --dir, for example --dir ~/Applications"
    if [ -e "$target_dir/Zwei.app" ] && ! is_zwei "$target_dir/Zwei.app"; then
        fail "$target_dir/Zwei.app exists but isn't Zwei." "Move it away, then run this again."
    fi
    app="$target_dir/Zwei.app"
    if is_zwei "$app" && /usr/bin/codesign --verify --deep --strict -R "=identifier \"$bundle_id\"" "$app" 2>/dev/null &&
        /usr/bin/codesign -d --verbose=4 "$app" 2>&1 | grep -q '^TeamIdentifier=[A-Z0-9]'; then
        fail "This installation is signed." "Update it with a signed release for this Mac."
    fi
}

install_app() {
    built="$src/dist/Zwei.app"
    is_zwei "$built" || fail "The build did not produce Zwei.app."
    # `zwei install` stages copies beside the app; one cut off by a crash or power loss is left over.
    find "$target_dir" -maxdepth 1 -type d -name '.zwei-install.??*' -mmin +60 2>/dev/null | while IFS= read -r stale; do
        if [ ! -e "$stale/previous.app" ] && rm -rf "$stale"; then
            note "Removed a leftover $stale"
        fi
    done
    if cask_installed; then
        fail "Homebrew manages a Zwei installation." "Update it with brew upgrade --cask zwei."
    fi
    if is_zwei "$app"; then reopen=$app; fi
    quit_zwei "$built/Contents/Helpers/zwei"
    logged zwei install
    if ! "$built/Contents/Helpers/zwei" install --from-app "$built" --no-launch --dir "$target_dir" </dev/null >> "$log" 2>&1; then
        show_log_tail
        fail "Could not install Zwei in $target_dir."
    fi
    ok "Installed $app"
    relink_cli "$app"
    zwei_copies | while IFS= read -r other; do
        if [ "$other" != "$app" ]; then warn "Another copy of Zwei is at $other."; fi
    done
}

finish() {
    printf '\n  %s%s✨ Zwei %s is installed.%s\n\n' "$B" "$GRN" "$version" "$R"
    if [ "$launch" = yes ]; then
        if open "$app" 2>/dev/null; then
            note "Zwei is starting. Look for its icon in the menu bar."
        else
            warn "Could not open $app. Open it from Finder."
        fi
    fi
    say "  ${B}Next${R}"
    say "    ${CYN}⌘Space${R}   open Zwei ${D}(if Spotlight keeps ⌘Space, Zwei uses ⌥Space)${R}"
    say "    ${CYN}⌘,${R}       open Settings to change the hotkey, theme and more"
    say "    ${CYN}zwei${R}     the command line tool ${D}(zwei --help, zwei uninstall)${R}"
    case ":$PATH:" in
        *":$HOME/.local/bin:"*) ;;
        *) if [ -L "$HOME/.local/bin/zwei" ]; then hint "Add ~/.local/bin to your PATH to use the zwei command."; fi ;;
    esac
    say ""
    say "  ${D}Update with zwei update, or run this command again. It also repairs Zwei.${R}"
}

# Only removes paths that are clearly Zwei's: a folder named zwei that isn't home or above it.
purge_dir() {
    dir=$(printf '%s' "$1" | sed 's:/*$::')
    case "$dir" in */zwei) ;; *) warn "Kept $1. It doesn't look like a Zwei folder."; return 0 ;; esac
    case "$HOME/" in "$dir"/*) warn "Kept $1. It contains your home folder."; return 0 ;; esac
    if [ -d "$dir" ] && [ ! -L "$dir" ] && trash "$dir" "zwei settings"; then ok "Moved $dir to the Trash"; fi
}

uninstall_zwei() {
    if cask_installed; then
        confirm "Homebrew installed Zwei. Remove it with Homebrew now?" ||
            fail "Homebrew installed Zwei. Remove it with Homebrew first." "Run: brew uninstall --cask zwei"
        run "Removing Homebrew's Zwei" homebrew uninstall --cask zwei ||
            { show_log_tail; fail "Homebrew could not remove Zwei." "Run: brew uninstall --cask zwei"; }
    fi
    helper=$(zwei_copies | while IFS= read -r copy; do
        if "$copy/Contents/Helpers/zwei" --version >/dev/null 2>&1; then say "$copy/Contents/Helpers/zwei"; break; fi
    done)
    if [ -n "$helper" ] && pgrep -xu "$(id -u)" Zwei >/dev/null 2>&1; then "$helper" eval "_zwei_native.host('login.unregister', {})" </dev/null >> "$log" 2>&1 || true; fi
    quit_zwei "$helper"
    cleaned=no
    if [ -n "$helper" ]; then
        logged zwei uninstall
        if [ "$purge" = yes ]; then set -- --purge; else set --; fi
        if out=$("$helper" uninstall --yes "$@" </dev/null 2>> "$log"); then
            cleaned=yes
            printf '%s\n' "$out" | tee -a "$log" | sed -n 's/^removed //p' | while IFS= read -r gone; do ok "Removed $gone"; done
        else
            warn "zwei uninstall stopped early. Cleaning up directly."
        fi
    fi
    if [ "$cleaned" = no ] && [ "$purge" = yes ]; then
        purge_dir "${ZWEI_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/zwei}"
        purge_dir "${ZWEI_DATA_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/zwei}"
    fi
    zwei_copies | while IFS= read -r copy; do
        if trash "$copy" Zwei; then ok "Moved $copy to the Trash"; fi
    done
    zwei_links | while IFS= read -r link; do
        if rm -f "$link" 2>/dev/null; then ok "Removed $link"; else warn "Run: sudo rm $link"; fi
    done
    rm -rf "$cache/source" "$cache/target" "$cache/probe" "$cache/release.json"
    downloads="$HOME/Library/Caches/Zwei/downloads"
    if [ -d "$downloads" ] && [ ! -L "$downloads" ]; then
        (
            exec 8>> "$downloads/download.lock"
            /usr/bin/lockf -s -t 0 8 && rm -f "$downloads/release.tar.gz" "$downloads/release.partial"
        ) || warn "The download cache is busy."
    fi
    rmdir "$previous" 2>/dev/null || true
    if [ "$purge" = yes ] && [ -d "$(dirname "$log")" ] && trash "$(dirname "$log")" "Zwei logs"; then ok "Moved $(dirname "$log") to the Trash"; fi
    printf '\n  %s%s✓ Zwei is uninstalled.%s\n' "$B" "$GRN" "$R"
    if [ "$purge" = no ]; then hint "Your settings are kept. Add --purge to remove them too."; fi
}

main() {
    mode=install
    if [ "${1:-}" = uninstall ]; then mode=uninstall; shift; fi
    want_dir=''
    want_tag=''
    verbose=no
    launch=yes
    clean=no
    purge=no
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --dir)
                [ "$#" -ge 2 ] || fail "Supply a folder after --dir."
                case "$2" in ''|-*) fail "Supply a folder after --dir." ;; esac
                want_dir=$2; shift 2 ;;
            --repo)
                [ "$#" -ge 2 ] && valid_repo "$2" || fail "Supply owner/name after --repo."
                repo=$2; shift 2 ;;
            --tag)
                [ "$#" -ge 2 ] && valid_tag "$2" || fail "Supply a release tag such as v1.2.3 after --tag."
                want_tag=$2; shift 2 ;;
            --no-launch) launch=no; shift ;;
            --non-interactive) interactive=no; shift ;;
            --verbose) verbose=yes; shift ;;
            --clean) clean=yes; shift ;;
            --purge) purge=yes; shift ;;
            *) fail "Unknown option $1." "Install or update: sh install.sh [--dir folder] [--repo owner/name] [--tag vX.Y.Z] [--no-launch] [--non-interactive] [--verbose] [--clean]" \
                "Uninstall: sh install.sh uninstall [--purge]" ;;
        esac
    done
    if [ "$mode" = install ] && [ "$interactive" = no ]; then exec 1>&2; fi
    case "$want_dir" in ''|/*) ;; "~"/*) want_dir="$HOME/${want_dir#\~/}" ;; *) want_dir="$PWD/$want_dir" ;; esac
    mkdir -p "$(dirname "$log")"
    [ ! -L "$cache" ] || fail "Move the installer cache symlink at $cache before continuing."
    (umask 077; mkdir -p "$cache")
    chmod 700 "$cache"
    printf '\n==== Zwei %s %s ====\n' "$mode" "$(date)" >> "$log"
    trap cleanup EXIT
    trap 'exit 130' INT
    trap 'exit 143' HUP TERM
    printf '\n  %s%sZwei%s %s%ser%s\n' "$B" "$MAG" "$R" "$D" "$mode" "$R"
    lock
    restore_source
    restore_backups
    if [ "$mode" = uninstall ]; then say ""; uninstall_zwei; return; fi
    printf '  %sThis builds Zwei from source on your Mac. It is safe to stop and rerun.%s\n' "$D" "$R"
    if cask_installed; then
        fail "Homebrew manages a Zwei installation." "Update it with brew upgrade --cask zwei."
    fi
    trash_backups
    if [ "$clean" = yes ]; then rm -rf "$cache/target" "$cache/source"; fi

    step "Checking your Mac"
    check_mac
    select_destination
    step "Checking Apple's developer tools"
    check_apple_tools
    step "Checking Rust"
    check_rust
    step "Getting the latest release"
    get_source
    step "Building"
    build
    step "Installing"
    install_app
    if [ "$(du -sk "$cache/target" "$src/app/.build" 2>/dev/null | awk '{ size += $1 } END { print size + 0 }')" -gt 8388608 ]; then
        if rm -rf "$cache/target" "$src/app/.build"; then
            note "Cleared build caches that exceeded 8 GB"
        fi
    fi
    finish
}

main "$@"
