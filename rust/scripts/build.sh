#!/bin/sh
# Builds the release binaries for one target, with the toolchain already installed and selected:
#
#   build.sh TARGET
#
# Runs `cargo build --release --locked --target TARGET CARGO_ARGS --bin NAME...` for each name in BINS, into ./target
# whatever the repository's Cargo configuration says, so the later steps know where the binaries are.
set -eu
set -f
scripts=$(dirname "$0")
# shellcheck source=lib.sh
. "$scripts/lib.sh"

target=$1
bins=$(words "${BINS:?BINS lists the binaries}")
export CARGO_TARGET_DIR=target

set -- --release --locked --target "$target"
# shellcheck disable=SC2046 # cargo-args is a word list, checked by plan.sh
set -- "$@" $(words "${CARGO_ARGS:-}")
for name in $bins; do
    set -- "$@" --bin "$name"
done
rustc -vV
cargo -V
echo "cargo build $*"
cargo build "$@"
