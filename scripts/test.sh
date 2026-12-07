#!/bin/sh
set -eu
root=$(cd "$(dirname "$0")/.." && pwd)
cd "$root"
cargo test --workspace --locked --release --quiet
cargo build --locked --release --quiet -p zwei-core
luac=$(command -v luac5.4 || echo "$(brew --prefix lua@5.4 2>/dev/null)/bin/luac")
[ -x "$luac" ] || luac=luac
find lua -name '*.lua' -exec "$luac" -p {} +
target_dir=${CARGO_TARGET_DIR:-"$root/target"}
case "$target_dir" in /*) ;; *) target_dir="$root/$target_dir" ;; esac
ZWEI_LIB_DIR="$target_dir/release" swift build -c release --quiet --package-path app
echo ok
