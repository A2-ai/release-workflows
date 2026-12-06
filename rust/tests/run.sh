#!/bin/sh
# Tests for the Rust release scripts that need no Rust build: input validation and planning, the --version check,
# the smoke hook, and packaging. Run from anywhere: `sh rust/tests/run.sh`. Needs sh, tar, gzip, cmp, grep, sort.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
scripts=$here/../scripts
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
passed=0
failed=0

ok() { passed=$((passed + 1)); echo "ok    $1"; }
bad() { failed=$((failed + 1)); echo "FAIL  $1"; }

# expect_pass NAME CMD...: CMD must exit 0. expect_fail NAME PATTERN CMD...: CMD must fail, printing PATTERN.
expect_pass() {
    name=$1; shift
    if out=$("$@" 2>&1); then ok "$name"; else bad "$name: exited non-zero"; printf '%s\n' "$out" | sed 's/^/      /'; fi
}
expect_fail() {
    name=$1; pattern=$2; shift 2
    if out=$("$@" 2>&1); then
        bad "$name: passed, want a failure"; printf '%s\n' "$out" | sed 's/^/      /'
    elif printf '%s\n' "$out" | grep -qF -- "$pattern"; then
        ok "$name"
    else
        bad "$name: failed without '$pattern'"; printf '%s\n' "$out" | sed 's/^/      /'
    fi
}

# --- plan.sh ---
plan() {
    env -u GITHUB_OUTPUT VERSION=1.2.3 BINS="a b" TARGETS="x86_64-unknown-linux-gnu x86_64-pc-windows-msvc" \
        LAYOUT=per-binary ARCHIVE_NAME= VERSION_CHECK=name-version RUST_TOOLCHAIN=1.99.1 MACOS_MIN=11.0 \
        CARGO_ARGS= DNF_PACKAGES= APK_PACKAGES= BREW_PACKAGES= EXTRA_SYSTEM_DLLS= SMOKE_DIR=.github/release/smoke \
        GITHUB_REF_TYPE=branch GITHUB_REF_NAME=main "$@" sh "$scripts/plan.sh"
}
expect_pass "plan: defaults" plan
out=$(plan 2>/dev/null)
case $out in
*"assets=a-v1.2.3-x86_64-pc-windows-msvc.zip a-v1.2.3-x86_64-unknown-linux-gnu.tar.gz b-v1.2.3-x86_64-pc-windows-msvc.zip b-v1.2.3-x86_64-unknown-linux-gnu.tar.gz"*)
    ok "plan: per-binary assets" ;;
*) bad "plan: per-binary assets: $out" ;;
esac
case $out in
*'linux_gnu=[{"target":"x86_64-unknown-linux-gnu","runner":"ubuntu-latest","image":"almalinux:8","glibc_max":"2.28"}]'*'linux_musl=[]'*'macos=[]'*'windows=[{"target":"x86_64-pc-windows-msvc","runner":"windows-latest"}]'*'verify=[{"target":"x86_64-unknown-linux-gnu","runner":"ubuntu-latest","image":"almalinux:8"}]'*)
    ok "plan: matrices hold only the selected targets" ;;
*) bad "plan: matrices: $out" ;;
esac
out=$(plan LAYOUT=per-target TARGETS="aarch64-apple-darwin x86_64-apple-darwin" 2>/dev/null)
case $out in
*"archive_name=a"*"macos=["*"macos-latest"*"macos-15-intel"*"assets=a-v1.2.3-aarch64-apple-darwin.tar.gz a-v1.2.3-x86_64-apple-darwin.tar.gz"*)
    ok "plan: per-target assets, named after the first binary" ;;
*) bad "plan: per-target assets: $out" ;;
esac
out=$(plan LAYOUT=per-target ARCHIVE_NAME=bundle TARGETS=x86_64-unknown-linux-musl 2>/dev/null)
case $out in *"assets=bundle-v1.2.3-x86_64-unknown-linux-musl.tar.gz"*) ok "plan: archive-name" ;; *) bad "plan: archive-name: $out" ;; esac
out=$(plan BINS="  a
	b  " TARGETS="x86_64-unknown-linux-gnu
" 2>/dev/null)
case $out in *"bins=a b"*"targets=x86_64-unknown-linux-gnu"*) ok "plan: whitespace and newlines in lists" ;; *) bad "plan: whitespace: $out" ;; esac
printf 'plan: CRLF in lists\n' >/dev/null
out=$(plan BINS="$(printf 'a\r\nb\r\n')" 2>/dev/null)
case $out in *"bins=a b"*) ok "plan: CRLF in lists" ;; *) bad "plan: CRLF: $out" ;; esac

expect_fail "plan: blank bins" "bins is blank" plan BINS="   "
expect_fail "plan: duplicate bin" "'a' appears twice in bins" plan BINS="a b a"
expect_fail "plan: invalid bin" "'a*' in bins is not a valid binary name" plan BINS="a*"
expect_fail "plan: bin with a slash" "is not a valid binary name" plan BINS="../a"
expect_fail "plan: blank targets" "targets is blank" plan TARGETS=""
expect_fail "plan: unknown target" "'riscv64gc-unknown-linux-gnu' is not a supported target" plan TARGETS="riscv64gc-unknown-linux-gnu"
expect_fail "plan: duplicate target" "appears twice in targets" plan TARGETS="aarch64-apple-darwin aarch64-apple-darwin"
expect_fail "plan: bad layout" "layout is 'bundle'" plan LAYOUT=bundle
expect_fail "plan: archive-name with per-binary" "archive-name is set, but layout is per-binary" plan ARCHIVE_NAME=x
expect_fail "plan: bad version-check" "version-check is 'exact'" plan VERSION_CHECK=exact
expect_fail "plan: not semver" "is not a semantic version" plan VERSION=1.2
expect_fail "plan: version with a glob" "is not a semantic version" plan VERSION="1.2.*"
expect_fail "plan: tag mismatch" "the tag is v1.2.4 but the version is 1.2.3" plan GITHUB_REF_TYPE=tag GITHUB_REF_NAME=v1.2.4
expect_pass "plan: tag match" plan GITHUB_REF_TYPE=tag GITHUB_REF_NAME=v1.2.3
expect_pass "plan: pre-release version" plan VERSION=1.2.3-rc.1+build-7
expect_fail "plan: quote in cargo-args" "cargo-args holds characters" plan CARGO_ARGS="--features 'a b'"
expect_fail "plan: glob in cargo-args" "cargo-args holds characters" plan CARGO_ARGS="-p *"
expect_pass "plan: cargo-args" plan CARGO_ARGS="-p dvs-cli --features cli,extra"
expect_fail "plan: semicolon in dnf-packages" "dnf-packages holds characters" plan DNF_PACKAGES="perl; rm -rf /"
expect_fail "plan: bad dll" "does not end in .dll" plan EXTRA_SYSTEM_DLLS="foo.exe"
expect_fail "plan: absolute smoke-dir" "must be a path inside the repository" plan SMOKE_DIR=/etc
expect_fail "plan: smoke-dir outside" "must be a path inside the repository" plan SMOKE_DIR=a/../../b
expect_fail "plan: bad toolchain" "is not a toolchain name" plan RUST_TOOLCHAIN="1.99; x"
expect_fail "plan: bad macos-min" "is not a version such as 11.0" plan MACOS_MIN=eleven
expect_fail "plan: reports every problem" "3 problem(s)" plan BINS="" TARGETS="" LAYOUT=x

# --- check-version.sh ---
sha=0123456789abcdef0123456789abcdef01234567
cv() { # mode output
    printf '%s' "$2" | VERSION=1.2.3 VERSION_CHECK=$1 GITHUB_SHA=$sha sh "$scripts/check-version.sh" tool
}
expect_pass "version: name-version" cv name-version "tool 1.2.3"
expect_pass "version: trailing CRLF" cv name-version "$(printf 'tool 1.2.3\r\n')"
expect_fail "version: wrong version" "want 'tool 1.2.3'" cv name-version "tool 1.2.4"
expect_fail "version: wrong name" "want 'tool 1.2.3'" cv name-version "other 1.2.3"
expect_fail "version: two lines" "more than one line" cv name-version "$(printf 'tool 1.2.3\nmore')"
expect_fail "version: empty" "nothing" cv name-version ""
expect_fail "version: extra text" "want 'tool 1.2.3'" cv name-version "tool 1.2.3 (0123456)"
expect_fail "version: glob is not a pattern" "want 'tool 1.2.3'" cv name-version "tool 1.2.*"
expect_pass "version: commit, 7 digits" cv name-version-commit "tool 1.2.3 (0123456)"
expect_pass "version: commit, 40 digits" cv name-version-commit "tool 1.2.3 ($sha)"
expect_fail "version: other commit" "is not the one being built" cv name-version-commit "tool 1.2.3 (abcdef0)"
expect_fail "version: short commit" "not 7 to 40" cv name-version-commit "tool 1.2.3 (012345)"
expect_fail "version: upper-case commit" "not lowercase hex" cv name-version-commit "tool 1.2.3 (0123456A)"
expect_fail "version: commit missing" "want 'tool 1.2.3 (COMMIT)'" cv name-version-commit "tool 1.2.3"
expect_fail "version: commit with spaces" "want 'tool 1.2.3 (COMMIT)'" cv name-version-commit "tool 1.2.3  (0123456)"
expect_pass "version: any word" cv version "tool-cli 1.2.3"
expect_fail "version: any word, wrong version" "want 'WORD 1.2.3'" cv version "tool-cli 1.2.30"
expect_fail "version: any word, three words" "want 'WORD 1.2.3'" cv version "tool cli 1.2.3"
expect_pass "version: none" cv none "anything at all"

# --- run-smoke.sh ---
mkdir -p "$tmp/smoke/fixtures" "$tmp/bin"
printf '#!/bin/sh\necho "tool 1.2.3"\n' >"$tmp/bin/tool"
chmod +x "$tmp/bin/tool"
cat >"$tmp/smoke/tool.sh" <<'SMOKE'
set -eu
[ "$("$1" --version)" = "$NAME $VERSION" ]
[ -z "$(ls -A)" ]
[ -d "$FIXTURES" ]
[ "$TARGET" = x86_64-unknown-linux-gnu ]
case $1 in /*) ;; *) exit 9 ;; esac
SMOKE
printf 'exit 3\n' >"$tmp/smoke/broken.sh"
smoke() { # name binary [env...]
    n=$1 b=$2; shift 2
    (cd "$tmp" && env SMOKE_DIR=smoke VERSION=1.2.3 TARGET=x86_64-unknown-linux-gnu "$@" sh "$scripts/run-smoke.sh" "$n" "$b")
}
expect_pass "smoke: passes, with the documented environment" smoke tool bin/tool
expect_fail "smoke: a failing script fails" "broken.sh exited 3" smoke broken bin/tool
expect_fail "smoke: a missing script fails by default" "no smoke/absent.sh, and require-smoke is true" smoke absent bin/tool
expect_pass "smoke: a missing script is skipped when not required" smoke absent bin/tool REQUIRE_SMOKE=false

# --- package.sh ---
mkdir -p "$tmp/rel"
printf 'one' >"$tmp/rel/a"
printf 'two' >"$tmp/rel/b"
chmod +x "$tmp/rel/a" "$tmp/rel/b"
pkg() { (cd "$tmp" && env BINS="a b" VERSION=1.2.3 "$@" sh "$scripts/package.sh" x86_64-unknown-linux-gnu rel "dist-$LAYOUT_NAME"); }
LAYOUT_NAME=pb expect_pass "package: per-binary" pkg LAYOUT=per-binary
got=$(cd "$tmp/dist-pb" && ls | tr '\n' ' ')
[ "$got" = "a-v1.2.3-x86_64-unknown-linux-gnu.tar.gz b-v1.2.3-x86_64-unknown-linux-gnu.tar.gz " ] \
    && ok "package: per-binary names" || bad "package: per-binary names: $got"
[ "$(tar -tzf "$tmp/dist-pb/b-v1.2.3-x86_64-unknown-linux-gnu.tar.gz")" = b ] \
    && ok "package: per-binary holds one binary" || bad "package: per-binary contents"
LAYOUT_NAME=pt expect_pass "package: per-target" pkg LAYOUT=per-target ARCHIVE_NAME=bundle
got=$(tar -tzf "$tmp/dist-pt/bundle-v1.2.3-x86_64-unknown-linux-gnu.tar.gz" | sort | tr '\n' ' ')
[ "$got" = "a b " ] && ok "package: per-target holds every binary" || bad "package: per-target contents: $got"
LAYOUT_NAME=missing expect_fail "package: a missing binary fails" "" pkg LAYOUT=per-binary BINS="a c"

echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
