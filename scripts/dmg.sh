#!/bin/sh
set -eu
usage() { echo "usage: $0 create|verify|verify-public Zwei.app image.dmg" >&2; exit 2; }
[ "$#" -eq 3 ] || usage
app=$2
image=$3
work=$(mktemp -d)
mount="$work/mount"
mounted=false
cleanup() {
  if "$mounted"; then
    hdiutil detach -quiet "$mount" || hdiutil detach -quiet -force "$mount" || return 1
  fi
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

layout() {
  # Static .DS_Store generated with ds_store 1.3.4. Window 560×280 pt, icons 112 pt.
  # Zwei.app at (146,126) and Applications at (414,126).
  base64 -D <<'DATA' | gzip -dc
H4sIAAAAAAAC/+3ZTU8TQRgH8GdLgeVNRgRfbk0ab0iKCcaDh1o5wIkmrVgELLvtUCYuM83u
0goEw0njVb2Z+A2Md69+CWJCvHr1qiY625liwfgBlP+PLP+ns88OO1OSkoWInMJOfZbIpd8H
G9XfnhNlRshI2RzQh6PPEwAAAPzz+ky4yef9df25P4YtATh3nPR8ab5g/sj/e5M+8jYPTTp2
PGUz3dPLeuq8zUOTjh1P2UzbdG0ymxmbeZuHJu1NOqnuzdt0bdqf7GRs5vEGAwAAAAAAAADA
uWX+tz/jt6OmHyhfv/rkNwMRxbnckZPqS/cPDLpDxnCVTd5TMvaE5GFpS7VLos59L6yyqWLI
W4K3i57kyyISvghEvLua9BS9eEv3rPb0r3fq2It3ooI9U/b8ZX29qZUKdNfaAyHrql1QO7Ie
uVV2dX9/di43nZm9nTuYzuzP3dL1TV0fuNdyC+UNuffs1WuzpO4TQho5s9b3Zq2i1gri3SYX
Ndk6GbGrd+53V398svrhkdGxC+OMXZy4xNjk5NTlFS8MPdnghd1Hvld73AiTeyzrGVcboagv
bW5GPK701CudutT0akI2KqKmZEns8fXA83mwJAsqjtV2lY1HtVAFQVFFIhZKVv4YWUlG9AYt
6gnshq91Xsd8e1FuqkrMn8TJzFU2kZxcaiZXRcs8jHSWpZKcUba7Gdl8sVusmWLIzeZnTMmS
p7FZukF3aIHKtEGC2vSC3tA7+kAf6YiO6TN9oa/0jb7TD6ffXJXqbvyV0/vuDJptbpVCGSjZ
IPPoeJTuUlN/BXr2GnkU61QkKVoMVM3+MjLd+lbn058dnelceqjvhuvuGX2VnuF0P7080w8A
AAAAAAAAAAAAAAAA8H/7BTDw5GcEQAAA
DATA
}

case "$1" in
  create)
    stage="$work/volume"
    mkdir "$stage"
    ditto "$app" "$stage/Zwei.app"
    ln -s /Applications "$stage/Applications"
    layout > "$stage/.DS_Store"
    hdiutil create -quiet -srcfolder "$stage" -fs HFS+ -volname Zwei -format UDZO "$image"
    ;;
  verify|verify-public)
    hdiutil verify -quiet "$image"
    mkdir "$mount"
    hdiutil attach -quiet -readonly -nobrowse -noautoopen -noautoopenro -noautoopenrw -mountpoint "$mount" "$image"
    mounted=true
    [ "$(readlink "$mount/Applications")" = /Applications ] || { echo "The DMG needs an Applications link." >&2; exit 1; }
    layout > "$work/layout"
    cmp "$work/layout" "$mount/.DS_Store"
    diff -qr "$app" "$mount/Zwei.app"
    [ -x "$mount/Zwei.app/Contents/MacOS/Zwei" ] && [ -x "$mount/Zwei.app/Contents/Helpers/zwei" ] ||
      { echo "The DMG app and CLI must be executable." >&2; exit 1; }
    codesign --verify --deep --strict -R '=identifier "net.computatorium.zwei"' "$mount/Zwei.app"
    if [ "$1" = verify-public ]; then
      xcrun stapler validate "$mount/Zwei.app"
    fi
    hdiutil detach -quiet "$mount"
    mounted=false
    ;;
  *) usage ;;
esac
