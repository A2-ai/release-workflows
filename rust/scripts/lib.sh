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
