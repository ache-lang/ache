#!/usr/bin/env bash
# Native suite launcher. The suite itself is
# tests/native.ache: it assembles the native compiler
# by markers, proves the three-generation fixed point
# without a C toolchain after the first generation,
# runs every native group against the proven N3, runs
# the z3 proof, and runs the PASS manifest runtime
# guard over its recorded PASS/SKIP log before
# printing ALL NATIVE TESTS PASS. All that stays in
# shell is what must happen before any Ache code can
# be trusted: the platform and sanitize gates, the
# stage0 hash trust root, the PASS manifest static
# check, building the runner with the verified seed,
# and one timed invocation. Linux x86-64 only.
set -euo pipefail
# There is no sanitizer leg without the C seed; requiring
# one is a failure, never a silent skip.
if [ -n "${ACHE_REQUIRE_SANITIZE:-}" ]; then
    echo "FAIL ACHE_REQUIRE_SANITIZE set but no sanitizer leg exists"
    exit 1
fi

# A relative TMPDIR is relative to the caller's directory, not
# the repository root we cd to below; pin it absolute first, or
# mktemp would create the scratch inside the checkout (or fail).
case ${TMPDIR:-} in
    ''|/*) ;;
    *) TMPDIR=$PWD/$TMPDIR ;;
esac
cd -- "$(dirname -- "$0")/.."
root=$PWD
if [[ $(uname -s) != Linux || $(uname -m) != x86_64 ]]; then
    echo "SKIP native: Linux x86-64 required"
    exit 0
fi
tmp=$(mktemp -d)
# TMPDIR may be relative; pin $tmp absolute, or every
# later "$tmp/..." and the cleanup could resolve
# against a different directory.
tmp=$(cd -- "$tmp" && pwd)
trap 'rc=$?; rm -rf -- "$tmp" || true; exit "$rc"' EXIT
# Signal traps only normalize the status to 128+signal; the EXIT
# trap does the cleanup either way (same as tests/run.sh).
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
# stage0 is the checked-in bootstrap compiler. Its hash is the
# trust root: tests refuse a different binary, and stage0 must
# rebuild the compiler sources to a byte-identical generation
# (proven inside the runner). Nothing from the checkout runs
# before this hash check.
for key in stage0_file stage0_sha256; do
    [[ $(grep -Ec "^[[:space:]]*\"?$key\"?[[:space:]]*=" \
        bootstrap/manifest.toml || true) == 1 ]] \
        || { echo "FAIL manifest duplicate or missing $key"; exit 1; }
done
stage0_file=$(sed -n 's/^stage0_file = "\([^"]*\)"$/\1/p' bootstrap/manifest.toml)
stage0_hash=$(sed -n 's/^stage0_sha256 = "\([0-9a-f]*\)"$/\1/p' bootstrap/manifest.toml)
[[ $(sha256sum "$stage0_file" | awk '{print $1}') == "$stage0_hash" ]]
cp "$stage0_file" "$tmp/seed"
chmod 755 "$tmp/seed"
# The PASS manifest guard needs no builtin newer than the
# seed, so it is built and its static half run before
# anything else: a deleted PASS group fails here, not an
# hour in. The pin file carries the manifest hash to the
# runtime half, which the runner runs over its recorded
# PASS/SKIP log before printing ALL NATIVE TESTS PASS.
"$tmp/seed" build "$root/tests/pass-manifest.ache" \
    -o "$tmp/pass-manifest" \
    || { echo "FAIL tests/pass-manifest.ache build"; exit 1; }
"$tmp/pass-manifest" static "$root" \
    "$tmp/pass-manifest.pin" || exit 1
# The runner is built with the verified seed, not with a
# compiler built from the sources under test: proc_run is
# in the seed subset, so nothing unproven compiles the
# suite that proves the fixed point.
"$tmp/seed" build "$root/tests/native.ache" \
    -o "$tmp/native-runner" \
    || { echo "FAIL tests/native.ache build"; exit 1; }
mkdir "$tmp/native-proc"
# One timed invocation for the whole suite: the old
# shell budget was 600s for the runner plus 300s for
# the z3 proof it now runs itself.
timeout 900 "$tmp/native-runner" "$root" "$tmp/seed" \
    "$tmp/native-proc" "$tmp/pass-manifest" \
    "$tmp/pass-manifest.pin"
