#!/bin/sh
# Builds, checks and packages one musl target inside an Alpine container, where musl is the system C library. The
# workflow runs it with `docker run alpine:3`, with the calling repository mounted at the working directory and these
# scripts mounted read-only:
#
#   build-in-alpine.sh TARGET
#
# GitHub's JavaScript actions (checkout, upload) failed to start inside an Alpine container job on the arm64 runner,
# so those stay on the runner and only this script runs in Alpine.
set -eu
set -f
scripts=$(dirname "$0")
# shellcheck source=lib.sh
. "$scripts/lib.sh"

target=$1
# shellcheck disable=SC2046 # a word list, checked by plan.sh
apk add --no-cache build-base git curl tar gzip binutils $(words "${APK_PACKAGES:-}") >/dev/null
echo "Alpine $(cat /etc/alpine-release); $(gcc --version | head -n 1)"
# The checkout belongs to the runner's user, not the container's root.
git config --global --add safe.directory "$PWD"
curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
    | sh -s -- -y --profile minimal --default-toolchain "${RUST_TOOLCHAIN:?}" --target "$target"
# shellcheck source=/dev/null # written by rustup
. "$HOME/.cargo/env"
export RUSTUP_TOOLCHAIN="$RUST_TOOLCHAIN"

"$RELEASE_SH" "$scripts/build.sh" "$target"
"$RELEASE_SH" "$scripts/check-binaries.sh" "$target" "target/$target/release"
"$RELEASE_SH" "$scripts/package.sh" "$target" "target/$target/release" dist
