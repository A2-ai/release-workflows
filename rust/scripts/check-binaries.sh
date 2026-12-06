#!/bin/sh
# Checks release binaries on the machine they were built for, before they are packaged.
#
#   check-binaries.sh TARGET DIR
#
# For each binary in $BINS in DIR:
# - `--version` prints what $VERSION_CHECK asks for (see check-version.sh).
# - It is built for the target's architecture, and links as its target promises:
#   - *-linux-gnu: every versioned glibc symbol is at most $GLIBC_MAX, and it needs only glibc's own libraries and the
#     GCC runtime (libgcc_s.so.1);
#   - *-linux-musl: fully static, with no interpreter and no shared libraries;
#   - *-apple-darwin: only libraries in /usr/lib and /System/Library, and a minimum macOS of exactly $MACOS_MIN;
#   - *-windows-msvc: only Windows system DLLs (the list below, plus any in $EXTRA_SYSTEM_DLLS), so no C runtime DLL
#     and nothing installed on the build machine alone. Uses `dumpbin` at $DUMPBIN.
# - Its smoke script, if the repository has one, passes (see run-smoke.sh).
#
# Fails closed: every inspection's output is captured and checked before it is parsed, so a missing or failing tool
# fails the check instead of producing an empty, passing answer. The linkage checks read what the binary declares; they
# do not prove it runs on the oldest system it declares. The verify job covers that for Linux, in the oldest userspace.
set -eu
set -f
scripts=$(dirname "$0")
# shellcheck source=lib.sh
. "$scripts/lib.sh"

target=$1
dir=$2
bins=$(words "${BINS:?BINS lists the binaries to check}")
failed=0
version_out=$(mktemp)

fail() {
    echo "FAIL  $*"
    failed=1
}

# Prints the larger of two dotted versions.
max_version() {
    printf '%s\n%s\n' "$1" "$2" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1
}

[ -n "$bins" ] || { echo "FAIL  BINS is blank"; exit 1; }
: "${VERSION:?}" "${VERSION_CHECK:?}"

# What `readelf -h`, `lipo` and `dumpbin -headers` call each architecture.
case $target in
x86_64-*) elf_machine='Advanced Micro Devices X86-64'; mach_arch=x86_64; pe_machine='(x64)' ;;
aarch64-*) elf_machine='AArch64'; mach_arch=arm64; pe_machine='(ARM64)' ;;
*) echo "FAIL  no architecture check for $target"; exit 1 ;;
esac

# Windows DLLs every supported Windows has. api-ms-win-core-* are API sets of the OS itself; api-ms-win-crt-* are the
# C runtime and are deliberately not here.
system_dlls=$(words "kernel32.dll ntdll.dll advapi32.dll bcrypt.dll bcryptprimitives.dll crypt32.dll ncrypt.dll
    secur32.dll ws2_32.dll userenv.dll shell32.dll ole32.dll oleaut32.dll user32.dll
    $(printf '%s' "${EXTRA_SYSTEM_DLLS:-}" | tr '[:upper:]' '[:lower:]')")

for name in $bins; do
    bin=$dir/$(exe_name "$name" "$target")
    echo "== $name ($target)"
    [ -f "$bin" ] && [ -x "$bin" ] || { fail "$bin is missing"; continue; }

    if [ "$VERSION_CHECK" != none ]; then
        if "$bin" --version >"$version_out"; then
            "$RELEASE_SH" "$scripts/check-version.sh" "$name" <"$version_out" || failed=1
        else
            fail "--version exited with an error"
        fi
    fi

    case $target in
    *-linux-gnu | *-linux-musl)
        header=$(readelf -hW "$bin") || { fail "readelf -h failed"; continue; }
        case $header in *"Machine:"*"$elf_machine"*) ;; *) fail "not an $elf_machine ELF binary" ;; esac
        segments=$(readelf -lW "$bin") || { fail "readelf -l failed"; continue; }
        case $segments in *"Program Headers:"*) ;; *) fail "readelf -l listed no program headers"; continue ;; esac
        dynamic=$(readelf -dW "$bin") || { fail "readelf -d failed"; continue; }
        ;;
    esac

    case $target in
    *-linux-gnu)
        [ -n "${GLIBC_MAX:-}" ] || { fail "GLIBC_MAX is not set"; continue; }
        symbols=$(objdump -T "$bin") || { fail "objdump -T failed"; continue; }
        needed=$(printf '%s\n' "$symbols" | grep -o 'GLIBC_[0-9][0-9.]*' | sed 's/GLIBC_//' | sort -u \
            | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)
        if [ -z "$needed" ]; then
            fail "found no versioned glibc symbols: this is not a glibc binary"
        else
            echo "glibc: needs $needed, allowed $GLIBC_MAX"
            if [ "$(max_version "$needed" "$GLIBC_MAX")" != "$GLIBC_MAX" ]; then
                fail "needs glibc $needed, more than $GLIBC_MAX"
            fi
        fi
        libs=$(printf '%s\n' "$dynamic" | sed -n 's/.*(NEEDED).*\[\(.*\)\]/\1/p')
        echo "shared libraries: $(words "$libs")"
        [ -n "$libs" ] || fail "needs no shared libraries: this is not a dynamic glibc binary"
        for lib in $libs; do
            case $lib in
            libc.so.6 | libm.so.6 | libpthread.so.0 | libdl.so.2 | librt.so.1 | libgcc_s.so.1 | ld-linux-*.so.*) ;;
            *) fail "needs $lib, which is not part of glibc or the GCC runtime" ;;
            esac
        done
        ;;
    *-linux-musl)
        case $segments in *INTERP*) fail "has a program interpreter: not static" ;; esac
        case $dynamic in *"(NEEDED)"*) fail "needs shared libraries: not static" ;; esac
        echo "linkage: static"
        ;;
    *-apple-darwin)
        archs=$(lipo -archs "$bin") || { fail "lipo failed"; continue; }
        [ "$archs" = "$mach_arch" ] || fail "architectures are '$archs', want $mach_arch"
        libs=$(otool -L "$bin") || { fail "otool -L failed"; continue; }
        echo "$libs"
        case $libs in *"/usr/lib/libSystem.B.dylib"*) ;; *) fail "otool -L did not list libSystem" ;; esac
        others=$(printf '%s\n' "$libs" | tail -n +2 | awk '{print $1}' \
            | grep -v -e '^/usr/lib/' -e '^/System/Library/' || true)
        [ -z "$others" ] || fail "links outside the system: $others"
        [ -n "${MACOS_MIN:-}" ] || { fail "MACOS_MIN is not set"; continue; }
        commands=$(otool -l "$bin") || { fail "otool -l failed"; continue; }
        # LC_BUILD_VERSION (minos) for a minimum of 10.14 and later; LC_VERSION_MIN_MACOSX (version) before that.
        minos=$(printf '%s\n' "$commands" | awk '
            /cmd LC_BUILD_VERSION/ {b=1; next}
            /cmd LC_VERSION_MIN_MACOSX/ {v=1; next}
            b && $1=="minos" {print $2; exit}
            v && $1=="version" {print $2; exit}')
        echo "minimum macOS: $minos"
        [ "$minos" = "$MACOS_MIN" ] || fail "minimum macOS is '$minos', want $MACOS_MIN"
        ;;
    *-windows-msvc)
        [ -n "${DUMPBIN:-}" ] || { fail "DUMPBIN is not set"; continue; }
        dumpbin=$(cygpath -u "$DUMPBIN")
        headers=$("$dumpbin" -nologo -headers "$bin") || { fail "dumpbin -headers failed"; continue; }
        case $headers in *"machine $pe_machine"*) ;; *) fail "not a $pe_machine executable" ;; esac
        deps=$("$dumpbin" -nologo -dependents "$bin") || { fail "dumpbin -dependents failed"; continue; }
        deps=$(printf '%s\n' "$deps" | tr -d '\r')
        case $deps in *"Image has the following dependencies"*) ;; *) fail "dumpbin listed no dependencies"; continue ;; esac
        dlls=$(printf '%s\n' "$deps" | awk 'tolower($1) ~ /\.dll$/ {print tolower($1)}' | sort -u)
        echo "DLLs: $(words "$dlls")"
        [ -n "$dlls" ] || fail "dumpbin listed no DLLs"
        for dll in $dlls; do
            case " $system_dlls " in
            *" $dll "*) ;;
            *) case $dll in api-ms-win-core-*) ;; *) fail "imports $dll, which is not a Windows system DLL" ;; esac ;;
            esac
        done
        ;;
    *)
        fail "no linkage check for $target"
        ;;
    esac

    TARGET=$target "$RELEASE_SH" "$scripts/run-smoke.sh" "$name" "$bin" || failed=1
done

exit $failed
