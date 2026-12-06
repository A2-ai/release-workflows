#!/bin/sh
# Validates the release inputs and turns the target list into one JSON build matrix per job family, plus the exact
# list of archives the release must hold. Run by the plan job, before anything is built:
#
#   plan.sh
#
# Reads the workflow inputs from the environment: VERSION (from `cargo metadata`), BINS, TARGETS, LAYOUT,
# ARCHIVE_NAME (blank: the first binary), VERSION_CHECK, RUST_TOOLCHAIN, MACOS_MIN, CARGO_ARGS, DNF_PACKAGES,
# APK_PACKAGES, BREW_PACKAGES, EXTRA_SYSTEM_DLLS, SMOKE_DIR, and GITHUB_REF_TYPE / GITHUB_REF_NAME for the tag check.
# Writes `key=value` lines to $GITHUB_OUTPUT, or to stdout when it is unset. Reports every problem it finds, then
# fails if there was any.
set -eu
set -f
scripts=$(dirname "$0")
# shellcheck source=lib.sh
. "$scripts/lib.sh"

problems=0
problem() {
    echo "::error::$*" >&2
    problems=$((problems + 1))
}

# A newline, for checks that a value is one line.
nl='
'

# One row per supported target: family, runner, build image, highest glibc allowed, verify image ("-" for none).
target_row() {
    case $1 in
    x86_64-unknown-linux-gnu) echo "linux_gnu ubuntu-latest almalinux:8 2.28 almalinux:8" ;;
    aarch64-unknown-linux-gnu) echo "linux_gnu ubuntu-24.04-arm almalinux:9 2.34 almalinux:9" ;;
    x86_64-unknown-linux-musl) echo "linux_musl ubuntu-latest alpine:3 - busybox:latest" ;;
    aarch64-unknown-linux-musl) echo "linux_musl ubuntu-24.04-arm alpine:3 - busybox:latest" ;;
    aarch64-apple-darwin) echo "macos macos-latest - - -" ;;
    x86_64-apple-darwin) echo "macos macos-15-intel - - -" ;;
    x86_64-pc-windows-msvc) echo "windows windows-latest - - -" ;;
    *) return 1 ;;
    esac
}
supported="x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu x86_64-unknown-linux-musl aarch64-unknown-linux-musl
aarch64-apple-darwin x86_64-apple-darwin x86_64-pc-windows-msvc"

# --- version and tag ---
VERSION=${VERSION-}
case $VERSION in *"$nl"*) problem "the version is more than one line" ;; esac
if ! printf '%s\n' "$VERSION" \
    | grep -Eqx '(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?'; then
    problem "the version '$VERSION' is not a semantic version"
fi
if [ "${GITHUB_REF_TYPE:-}" = tag ] && [ "v$VERSION" != "${GITHUB_REF_NAME:-}" ]; then
    problem "the tag is ${GITHUB_REF_NAME:-} but the version is $VERSION: the tag must be v$VERSION"
fi

# --- binaries ---
BINS=$(words "${BINS-}")
[ -n "$BINS" ] || problem "bins is blank: name at least one binary"
seen=" "
for name in $BINS; do
    valid_name "$name" || problem "'$name' in bins is not a valid binary name (letters, digits, . _ -)"
    case $seen in *" $name "*) problem "'$name' appears twice in bins" ;; esac
    seen="$seen$name "
done

# --- targets ---
TARGETS=$(words "${TARGETS-}")
[ -n "$TARGETS" ] || problem "targets is blank: name at least one target"
seen=" "
for target in $TARGETS; do
    target_row "$target" >/dev/null || problem "'$target' is not a supported target; choose from: $(words "$supported")"
    case $seen in *" $target "*) problem "'$target' appears twice in targets" ;; esac
    seen="$seen$target "
done

# --- layout ---
LAYOUT=${LAYOUT-}
case $LAYOUT in
per-binary | per-target) ;;
*) problem "layout is '$LAYOUT'; it must be per-binary or per-target" ;;
esac
ARCHIVE_NAME=$(words "${ARCHIVE_NAME-}")
if [ -n "$ARCHIVE_NAME" ] && [ "$LAYOUT" = per-binary ]; then
    problem "archive-name is set, but layout is per-binary, which names each archive after its binary"
elif [ -z "$ARCHIVE_NAME" ]; then
    ARCHIVE_NAME=${BINS%% *}
elif ! valid_name "$ARCHIVE_NAME"; then
    problem "archive-name '$ARCHIVE_NAME' is not a valid name (letters, digits, . _ -)"
fi

# --- the rest ---
case ${VERSION_CHECK-} in
name-version | name-version-commit | version | none) ;;
*) problem "version-check is '${VERSION_CHECK-}'; it must be name-version, name-version-commit, version or none" ;;
esac
case ${RUST_TOOLCHAIN-} in
'' | *[!0-9A-Za-z._-]*) problem "rust-toolchain '${RUST_TOOLCHAIN-}' is not a toolchain name" ;;
esac
if ! printf '%s\n' "${MACOS_MIN-}" | grep -Eqx '[0-9]+\.[0-9]+(\.[0-9]+)?' || [ -z "${MACOS_MIN-}" ]; then
    problem "macos-min '${MACOS_MIN-}' is not a version such as 11.0"
fi
check_chars() { # label value
    case $2 in *[!A-Za-z0-9\ ._,=:/+@-]*) problem "$1 holds characters other than letters, digits, space and . _ , = : / + @ -" ;; esac
}
check_chars cargo-args "$(words "${CARGO_ARGS-}")"
check_chars dnf-packages "$(words "${DNF_PACKAGES-}")"
check_chars apk-packages "$(words "${APK_PACKAGES-}")"
check_chars brew-packages "$(words "${BREW_PACKAGES-}")"
for dll in $(words "${EXTRA_SYSTEM_DLLS-}"); do
    case $dll in *.dll | *.DLL) valid_name "$dll" || problem "extra-system-dlls: '$dll' is not a DLL name" ;;
    *) problem "extra-system-dlls: '$dll' does not end in .dll" ;; esac
done
case ${SMOKE_DIR-} in
'' | /* | ../* | */../* | */.. | ..) problem "smoke-dir '${SMOKE_DIR-}' must be a path inside the repository, relative to its root" ;;
*[!A-Za-z0-9._/-]*) problem "smoke-dir '${SMOKE_DIR-}' holds characters other than letters, digits and . _ / -" ;;
esac

if [ "$problems" -gt 0 ]; then
    echo "$problems problem(s) with the release inputs" >&2
    exit 1
fi

# --- matrices and the expected archives ---
linux_gnu='' linux_musl='' macos='' windows='' verify='' assets=''
add() { # variable-name json-object
    eval "_cur=\$$1"
    # shellcheck disable=SC2154 # _cur is set by the eval above
    if [ -z "$_cur" ]; then eval "$1=\$2"; else eval "$1=\"\$_cur,\$2\""; fi
}
for target in $TARGETS; do
    # shellcheck disable=SC2046 # the row is five words
    set -- $(target_row "$target")
    family=$1 runner=$2 image=$3 glibc=$4 vimage=$5
    case $family in
    linux_gnu) add linux_gnu "{\"target\":\"$target\",\"runner\":\"$runner\",\"image\":\"$image\",\"glibc_max\":\"$glibc\"}" ;;
    linux_musl) add linux_musl "{\"target\":\"$target\",\"runner\":\"$runner\",\"image\":\"$image\"}" ;;
    macos) add macos "{\"target\":\"$target\",\"runner\":\"$runner\"}" ;;
    windows) add windows "{\"target\":\"$target\",\"runner\":\"$runner\"}" ;;
    esac
    [ "$vimage" = - ] || add verify "{\"target\":\"$target\",\"runner\":\"$runner\",\"image\":\"$vimage\"}"
    while read -r archive _; do
        assets="$assets $archive"
    done <<END
$(archives_for "$target")
END
done
# shellcheck disable=SC2086 # checked names
assets=$(printf '%s\n' $assets | sort | tr '\n' ' ')
assets=$(words "$assets")

out=${GITHUB_OUTPUT:-/dev/stdout}
{
    echo "version=$VERSION"
    echo "bins=$BINS"
    echo "targets=$TARGETS"
    echo "archive_name=$ARCHIVE_NAME"
    echo "linux_gnu=[$linux_gnu]"
    echo "linux_musl=[$linux_musl]"
    echo "macos=[$macos]"
    echo "windows=[$windows]"
    echo "verify=[$verify]"
    echo "assets=$assets"
} >>"$out"

echo "version $VERSION; binaries: $BINS; layout $LAYOUT" >&2
echo "the release will hold these archives, plus checksums.txt:" >&2
# shellcheck disable=SC2086 # checked names
printf '  %s\n' $assets >&2
