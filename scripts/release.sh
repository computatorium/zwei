#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
. "$root/scripts/env.sh"
version=$(sed -n 's/^version = "\(.*\)"/\1/p' Cargo.toml | head -1)
dist="$root/dist"
mkdir -p "$dist"
public=false
app=
while [ $# -gt 0 ]; do
  case "$1" in
    --public) public=true; shift ;;
    --app) [ $# -ge 2 ] || exit 2; app=$2; shift 2 ;;
    *) echo "usage: $0 [--public] [--app /path/to/Zwei.app]" >&2; exit 2 ;;
  esac
done
fail() { echo "$*" >&2; exit 1; }
work=$(mktemp -d "$dist/.release.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
notarize() {
  xcrun notarytool submit "$1" --keychain-profile "$ZWEI_NOTARY_PROFILE" --wait --output-format plist > "$work/notarization.plist"
  [ "$(plutil -extract status raw -o - "$work/notarization.plist")" = Accepted ] || fail "Apple did not accept the notarization submission for $(basename "$1")."
  xcrun stapler staple "$2"
}
if "$public"; then
  [ -n "${ZWEI_SIGN_IDENTITY:-}" ] || fail "Set ZWEI_SIGN_IDENTITY to a Developer ID Application identity."
  [ -n "${ZWEI_NOTARY_PROFILE:-}" ] || fail "Set ZWEI_NOTARY_PROFILE to a notarytool keychain profile."
fi
if [ -z "$app" ]; then
  ./scripts/bundle.sh >/dev/null
  app="$dist/Zwei.app"
  if "$public"; then
    ditto -c -k --keepParent "$app" "$work/notarize.zip"
    notarize "$work/notarize.zip" "$app"
  fi
fi
[ "$(basename "$app")" = Zwei.app ] || fail "Choose a Zwei.app bundle."
plist="$app/Contents/Info.plist"
id=net.computatorium.zwei
[ "$(plutil -extract CFBundleIdentifier raw -o - "$plist")" = "$id" ] || fail "Unexpected bundle identifier."
[ "$(plutil -extract CFBundleShortVersionString raw -o - "$plist")" = "$version" ] || fail "Version differs from Cargo.toml."
[ "$(plutil -extract LSMinimumSystemVersion raw -o - "$plist")" = 26.0 ] || fail "Unexpected minimum macOS version."
helper="$app/Contents/Helpers/zwei"
for code in "$app" "$helper"; do
  codesign --verify --strict --deep -R '=identifier "net.computatorium.zwei"' "$code"
  if "$public"; then
    codesign --verify --strict -R '=anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$code"
    codesign -dvv "$code" 2>&1 | grep -q 'flags=.*runtime' || fail "Hardened runtime is required."
  fi
done
if "$public"; then
  codesign -d --entitlements - "$app" > "$work/entitlements.plist"
  for key in com.apple.security.automation.apple-events com.apple.security.personal-information.addressbook com.apple.security.personal-information.calendars com.apple.security.personal-information.location; do
    [ "$(/usr/libexec/PlistBuddy -c "Print :$key" "$work/entitlements.plist")" = true ] || fail "Missing resource entitlement $key."
  done
  xcrun stapler validate "$app"
  syspolicy_check distribution "$app"
fi
arch=$(lipo -archs "$app/Contents/MacOS/Zwei")
[ "$(lipo -archs "$helper")" = "$arch" ] || fail "The app and CLI architectures differ."
case "$arch" in arm64) cask_arch=arm64 ;; x86_64) cask_arch=intel ;; *) fail "Expected one macOS build architecture, got $arch." ;; esac
base="Zwei-$version-macos-$arch"
name="$base.tar.gz"
dmg="$base.dmg"
# macOS tar preserves the stapled ticket and bundle metadata.
tar -czf "$work/$name" --uid 0 --gid 0 --uname root --gname wheel -C "$(dirname "$app")" Zwei.app
sh ./scripts/dmg.sh create "$app" "$work/$dmg"
verify_dmg=verify
if "$public"; then
  mkdir "$work/unpacked"
  tar -xzf "$work/$name" -C "$work/unpacked"
  codesign --verify --strict --deep "$work/unpacked/Zwei.app"
  xcrun stapler validate "$work/unpacked/Zwei.app"
  syspolicy_check distribution "$work/unpacked/Zwei.app"
  codesign --force --sign "$ZWEI_SIGN_IDENTITY" --timestamp --identifier "$id" "$work/$dmg"
  notarize "$work/$dmg" "$work/$dmg"
  codesign --verify --strict -R '=anchor apple generic and identifier "net.computatorium.zwei" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$work/$dmg"
  xcrun stapler validate "$work/$dmg"
  verify_dmg=verify-public
fi
sh ./scripts/dmg.sh "$verify_dmg" "$app" "$work/$dmg"
sha=$(shasum -a 256 "$work/$name" | cut -d' ' -f1)
echo "$sha  $name" > "$work/$name.sha256"
(cd "$work" && shasum -a 256 "$dmg" > "$dmg.sha256")
cat > "$work/latest.json" <<JSON
{
  "version": "$version",
  "notes": "",
  "assets": {
    "$arch": { "url": "download/$name", "sha256": "$sha" }
  }
}
JSON
sed -e "s/@VERSION@/$version/g" -e "s/@SHA256@/$sha/g" -e "s#@REPO@#$ZWEI_REPO#g" \
  -e "s/@ARCH@/$arch/g" -e "s/@CASK_ARCH@/$cask_arch/g" packaging/homebrew/zwei.rb > "$work/zwei.rb"
mv "$work/$name" "$work/$name.sha256" "$work/$dmg" "$work/$dmg.sha256" "$work/zwei.rb" "$dist/"
mv "$work/latest.json" "$dist/latest.json"
printf '%s\n' "$dist/$name" "$dist/$dmg"
