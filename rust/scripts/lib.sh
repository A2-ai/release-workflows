#!/bin/sh
# Shared helpers for the Rust release scripts. Sourced, not run: `. "$scripts/lib.sh"`.
#
# Every script turns globbing off (`set -f`): lists such as BINS and TARGETS are split on whitespace on purpose, and
# must never be expanded as file patterns.

# Prints its arguments with every run of whitespace (spaces, tabs, CR, LF) turned into one space, trimmed.
words() {
    # shellcheck disable=SC2046 # splitting on whitespace is the point
    set -- $(printf '%s' "$*" | tr '\r\n\t' '   ')
    printf '%s' "$*"
}

# True if $1 is a usable binary or archive name: letters, digits, `.`, `_`, `-`, not starting with `.` or `-`.
valid_name() {
    case $1 in
    '' | .* | -* | *[!A-Za-z0-9._-]*) return 1 ;;
    *) return 0 ;;
    esac
}

# The archive extension for a target.
archive_ext() {
    case $1 in
    *-windows-*) echo zip ;;
    *) echo tar.gz ;;
    esac
}

# The executable file name of binary $1 on target $2.
exe_name() {
    case $2 in
    *-windows-*) echo "$1.exe" ;;
    *) echo "$1" ;;
    esac
}

# Prints "ARCHIVE BIN..." lines for target $1: each archive the release holds for that target, and the binaries in it.
# Reads LAYOUT (per-binary or per-target), BINS, ARCHIVE_NAME and VERSION.
archives_for() {
    _ext=$(archive_ext "$1")
    case $LAYOUT in
    per-binary)
        for _name in $BINS; do
            echo "$_name-v$VERSION-$1.$_ext $_name"
        done
        ;;
    per-target)
        echo "$ARCHIVE_NAME-v$VERSION-$1.$_ext $BINS"
        ;;
    *)
        echo "unknown layout '$LAYOUT'" >&2
        return 1
        ;;
    esac
}

# The absolute form of path $1, from the current directory.
absolute() {
    case $1 in
    /*) printf '%s\n' "$1" ;;
    *) printf '%s\n' "$PWD/$1" ;;
    esac
}

# The shell that runs one helper script from another. The tests set it, so that every helper runs under the shell
# being tested; in the workflow it is sh.
RELEASE_SH=${RELEASE_SH:-sh}
export RELEASE_SH

# Prints the physical path (symbolic links resolved) of the existing directory $1, or fails.
physical_dir() {
    (cd -P -- "$1" 2>/dev/null && pwd -P)
}

# Prints the physical path of the existing file $1, following symbolic links, or fails.
physical_file() {
    _f=$1
    _n=0
    while [ -h "$_f" ]; do
        _n=$((_n + 1))
        [ "$_n" -le 40 ] || return 1
        _t=$(readlink "$_f") || return 1
        case $_t in
        /*) _f=$_t ;;
        *) _f=$(dirname "$_f")/$_t ;;
        esac
    done
    [ -f "$_f" ] || return 1
    _d=$(physical_dir "$(dirname "$_f")") || return 1
    printf '%s/%s\n' "$_d" "$(basename "$_f")"
}

# True if the physical path $1 is the directory $2 or inside it.
inside() {
    case $1 in
    "$2" | "$2"/*) return 0 ;;
    *) return 1 ;;
    esac
}

# Sets SMOKE_ROOT to the physical path of $SMOKE_DIR, or to "" if there is no such directory. Fails, saying why on
# stderr, if it is something else, or resolves (through symbolic links) outside the repository: the current directory.
resolve_smoke_dir() {
    SMOKE_ROOT=''
    if [ ! -e "$SMOKE_DIR" ] && [ ! -h "$SMOKE_DIR" ]; then
        return 0
    fi
    _repo=$(pwd -P)
    if ! SMOKE_ROOT=$(physical_dir "$SMOKE_DIR"); then
        echo "FAIL  smoke-dir $SMOKE_DIR is not a directory" >&2
        return 1
    fi
    if ! inside "$SMOKE_ROOT" "$_repo"; then
        echo "FAIL  smoke-dir $SMOKE_DIR resolves to $SMOKE_ROOT, outside the repository $_repo" >&2
        return 1
    fi
}

# Prints the physical path of binary $1's smoke script, or nothing if it has none. Fails, saying why on stderr, if
# the script is not a file or resolves outside the smoke directory. Call resolve_smoke_dir first.
smoke_script() {
    [ -n "$SMOKE_ROOT" ] || return 0
    _s=$SMOKE_ROOT/$1.sh
    if [ ! -e "$_s" ] && [ ! -h "$_s" ]; then
        return 0
    fi
    if ! _p=$(physical_file "$_s"); then
        echo "FAIL  smoke: $SMOKE_DIR/$1.sh is not a file" >&2
        return 1
    fi
    if ! inside "$_p" "$SMOKE_ROOT"; then
        echo "FAIL  smoke: $SMOKE_DIR/$1.sh resolves to $_p, outside $SMOKE_DIR" >&2
        return 1
    fi
    printf '%s\n' "$_p"
}

# sha256sum where there is one, shasum -a 256 (macOS) otherwise. Same output and -c.
sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum "$@"
    else
        shasum -a 256 "$@"
    fi
}
