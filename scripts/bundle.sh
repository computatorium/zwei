#!/bin/sh
set -eu
usage() { echo "Usage: $0 [--install [--dir DIRECTORY] [--no-launch]]" >&2; exit 2; }
install=false
dir=
if [ "$#" -gt 0 ]; then
  [ "$1" = --install ] || usage
  install=true
  shift
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --dir)
        [ "$#" -ge 2 ] || usage
        shift
        case "$1" in ''|-*) usage ;; esac
        [ -z "$dir" ] || usage
        dir=$1
        ;;
      --no-launch) ;;
      -*) usage ;;
      *) [ -z "$dir" ] && [ -n "$1" ] || usage; dir=$1 ;;
    esac
    shift
  done
  case "$dir" in /*|'') ;; *) dir="$PWD/$dir" ;; esac
fi
root=$(cd "$(dirname "$0")/.." && pwd)
out="$root/dist/Zwei.app"
bundle_id=net.computatorium.zwei
cd "$root"
. "$root/scripts/env.sh"
: "${SDKROOT:=$(xcrun --sdk macosx --show-sdk-path)}" "${CC:=/usr/bin/clang}" "${CXX:=/usr/bin/clang++}"
: "${CFLAGS=-isysroot $SDKROOT}" "${CPPFLAGS=-isysroot $SDKROOT}" "${CXXFLAGS=-isysroot $SDKROOT}"
export SDKROOT CC CXX CFLAGS CPPFLAGS CXXFLAGS
target_dir=${CARGO_TARGET_DIR:-"$root/target"}
case "$target_dir" in /*) ;; *) target_dir="$root/$target_dir" ;; esac
export ZWEI_LIB_DIR="$target_dir/release"
sep=$(printf '\037')
rustflag() { CARGO_ENCODED_RUSTFLAGS=${CARGO_ENCODED_RUSTFLAGS:+$CARGO_ENCODED_RUSTFLAGS$sep}$1; }
if [ "${CARGO_ENCODED_RUSTFLAGS+x}" != x ]; then
  set -f
  for flag in ${RUSTFLAGS:-}; do rustflag "$flag"; done
  set +f
fi
sysroot=$(rustc --print sysroot)
rustflag "--remap-path-prefix=$HOME=/home/build"
rustflag "--remap-path-prefix=${CARGO_HOME:-$HOME/.cargo}=/cargo"
rustflag "--remap-path-prefix=$sysroot=/rust"
rustflag "--remap-path-prefix=$root=/zwei"
rustflag "--remap-path-prefix=$target_dir=/zwei/target"
export CARGO_ENCODED_RUSTFLAGS
cargo build --locked --release
if [ "$ZWEI_LIB_DIR/libzwei_core.a" -nt "$root/app/.build/release/Zwei" ]; then
  rm -f "$root/app/.build/release/Zwei"
fi
(cd app && swift build -c release)
rm -rf "$out"
mkdir -p "$out/Contents/MacOS" "$out/Contents/Resources" "$out/Contents/Helpers"
cp app/.build/release/Zwei "$out/Contents/MacOS/Zwei"
cp "$ZWEI_LIB_DIR/zwei" "$out/Contents/Helpers/zwei"
strip -S "$out/Contents/MacOS/Zwei"
for binary in "$out/Contents/MacOS/Zwei" "$out/Contents/Helpers/zwei"; do
  for prefix in "$HOME" "$root" "$target_dir"; do
    case "$prefix" in /|'') continue ;; esac
    if LC_ALL=C /usr/bin/grep -aFq -- "$prefix/" "$binary"; then
      echo "Build paths remain in ${binary##*/}. Check compiler path remapping." >&2
      exit 1
    fi
  done
done
cp LICENSE "$out/Contents/Resources/LICENSE"
cp packaging/ThirdPartyNotices.txt "$out/Contents/Resources/ThirdPartyNotices.txt"
std_notices="$sysroot/share/doc/rust/COPYRIGHT-library.html"
[ -f "$std_notices" ] || { echo "Install the rust-docs component to bundle the Rust standard library notices." >&2; exit 1; }
cp "$std_notices" "$out/Contents/Resources/RustStandardLibraryNotices.html"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
iconset="$scratch/Zwei.iconset"
"$out/Contents/MacOS/Zwei" --iconset "$iconset"
iconutil -c icns "$iconset" -o "$out/Contents/Resources/Zwei.icns"
version=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)
cat > "$out/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Zwei</string>
  <key>CFBundleIdentifier</key><string>$bundle_id</string>
  <key>CFBundleName</key><string>Zwei</string>
  <key>CFBundleDisplayName</key><string>Zwei</string>
  <key>CFBundleIconFile</key><string>Zwei</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$version</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Zwei automates apps when you run commands and workflows that ask it to.</string>
  <key>NSCalendarsFullAccessUsageDescription</key><string>Zwei shows and adds events when you run calendar commands.</string>
  <key>NSRemindersFullAccessUsageDescription</key><string>Zwei shows and adds reminders when you run reminder commands.</string>
  <key>NSContactsUsageDescription</key><string>Zwei searches your contacts when you run contact commands.</string>
  <key>NSLocationUsageDescription</key><string>Zwei uses your location for commands that ask for it, such as weather.</string>
  <key>NSLocationWhenInUseUsageDescription</key><string>Zwei uses your location for commands that ask for it, such as weather.</string>
  <key>CFBundleURLTypes</key>
  <array><dict><key>CFBundleURLName</key><string>Zwei</string><key>CFBundleURLSchemes</key><array><string>zwei</string></array></dict></array>
</dict>
</plist>
PLIST
sign() {
  code=$1; shift
  if [ -n "${ZWEI_SIGN_IDENTITY:-}" ]; then
    codesign --force --sign "$ZWEI_SIGN_IDENTITY" --options runtime --timestamp --identifier "$bundle_id" "$@" "$code"
  else
    codesign --force --sign - --identifier "$bundle_id" "$code"
  fi
}
sign "$out/Contents/Helpers/zwei"
sign "$out" --entitlements "$root/packaging/Zwei.entitlements"
codesign --verify --deep --strict -R '=identifier "net.computatorium.zwei"' "$out"
if "$install"; then
  set --
  [ -z "$dir" ] || set -- --dir "$dir"
  "$out/Contents/Helpers/zwei" install --from-app "$out" --no-launch "$@"
else
  echo "$out"
fi
