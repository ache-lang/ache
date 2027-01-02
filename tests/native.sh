#!/usr/bin/env bash
# Native subset bootstrap: checker + encoder + lower + CLI, assembled
# by markers, must rebuild itself byte for byte without a C toolchain
# after the first generation. The assembled binary is the ache CLI:
# ache build <file.ache> [-o <output>], --help and --version.
# Linux x86-64 only.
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
# Unexport the suite's own variables: an exported
# PASS_MANIFEST_LOG inherited from the caller would keep
# its export attribute through the assignment below and
# hand every child the PASS log path to forge lines in.
# Drop compiler knobs a caller could leak in; groups that
# need one set it explicitly for that child.
export -n tmp root w PASS_MANIFEST_LOG \
    _PASS_MANIFEST_STDOUT_ID _pm_pid _pm_line \
    stage0_file stage0_hash
unset ACHE_MAX_SOURCE_BYTES ACHE_MAX_DUMP_BYTES \
    ACHE_HASH_SEED ACHE_NO_SIMD ACHE_SEED
tmp=$(mktemp -d)
# TMPDIR may be relative; pin $tmp absolute before cd "$w" below,
# or every later "$tmp/..." and the cleanup resolve inside $w.
tmp=$(cd -- "$tmp" && pwd)
trap 'rc=$?; rm -rf -- "$tmp" || true; exit "$rc"' EXIT
# Signal traps only normalize the status to 128+signal; the EXIT
# trap does the cleanup either way (same as tests/run.sh).
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM
# PASS manifest guard: a deleted PASS group or corpus
# entry fails here instead of silently shrinking the
# suite; the runtime half at the end requires every
# required PASS line to have actually been printed. The
# guard itself is tests/pass-manifest.ache, built with
# the seed below; all that stays in shell is this echo
# recorder, which logs every PASS/SKIP line this shell
# prints to the suite's stdout for the runtime half.
# Only the first line of the first argument can be
# recorded: a multi-line blob echoed at once (captured
# subprocess output, say) must not forge the PASS lines
# embedded after its first line. A line printed into a
# pipe, a command substitution, or a redirected group or
# function call never reaches the suite's stdout, so it
# is not recorded either: the recorder compares stdout's
# identity (via /proc, where present) with the identity
# captured here. Where /proc is unavailable (stock
# macOS) the identity is empty and recording falls back
# to the guard's static redirection/pipe ban alone. The
# pid is captured before the command substitution:
# inside it, fd 1 is the capture pipe, not the suite's
# stdout, and /proc/self would name the readlink process.
_pm_pid=${BASHPID:-$$}
_PASS_MANIFEST_STDOUT_ID=$(readlink /proc/$_pm_pid/fd/1 2>/dev/null || true)
echo() {
    builtin echo "$@"
    if [ -n "${PASS_MANIFEST_LOG:-}" ]; then
        _pm_line=${1:-}
        _pm_line=${_pm_line%%$'\n'*}
        case "$_pm_line" in
            PASS*|SKIP*|ALL\ *\ PASS)
                if [ -n "$_PASS_MANIFEST_STDOUT_ID" ]; then
                    _pm_pid=${BASHPID:-$$}
                    if [ "$(readlink /proc/$_pm_pid/fd/1 2>/dev/null || true)" \
                         != "$_PASS_MANIFEST_STDOUT_ID" ]; then
                        return 0
                    fi
                fi
                printf '%s\n' "$_pm_line" >> "$PASS_MANIFEST_LOG" ;;
        esac
    fi
}
PASS_MANIFEST_LOG="$tmp/pass-manifest.log"
: > "$PASS_MANIFEST_LOG"
# stage0 is the checked-in bootstrap compiler. Its hash is the
# trust root: tests refuse a different binary, and stage0 must
# rebuild the compiler sources to a byte-identical generation.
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
# The manifest guard needs no builtin newer than the
# seed, so it is built and run before anything else: a
# deleted PASS group fails here, not an hour in. The pin
# file carries the manifest hash to the runtime checks.
"$tmp/seed" build "$root/tests/pass-manifest.ache" \
    -o "$tmp/pass-manifest" \
    || { echo "FAIL tests/pass-manifest.ache build"; exit 1; }
"$tmp/pass-manifest" static "$root" \
    "$tmp/pass-manifest.pin" || exit 1
w=$tmp/work
mkdir "$w"
# The entry marker must occur exactly once, with main right
# after it: assembly strips lower.ache from there and appends
# the CLI driver instead.
[[ $(grep -cx '// ---- native compiler entry' \
      compiler/native/lower.ache) == 1 ]]
[[ $(grep -A1 -x '// ---- native compiler entry' \
      compiler/native/lower.ache | tail -n 1) == 'fn main() {' ]]
{
    awk '/^fn main\(\)/{exit} {print}' compiler/check.ache
    awk '/^let mut bytes/{on=1} /^\/\/ ---- the demo program/{on=0} on' compiler/elf.ache
    awk '/^\/\/ ---- ELF writer/{on=1} /^fn main\(\)/{on=0} on' compiler/elf.ache
    awk '/^\/\/ ---- native compiler entry$/{exit} {print}' \
        compiler/native/lower.ache
    cat compiler/module.ache compiler/driver.ache
} >"$w/native.ache"
[[ $(grep -c '^fn main()' "$w/native.ache") == 1 ]]
cp compiler/lex.ache compiler/parse.ache compiler/check.ache \
   compiler/emit.ache compiler/elf.ache compiler/native/lower.ache \
   compiler/native/cli.ache compiler/module.ache compiler/driver.ache \
   examples/*.ache "$w/"
# The vision fixture is staged under a distinct name for lex/parse
# differential coverage only; it is not runnable and must never
# collide with the real examples/hello.ache staged above.
cp examples/vision/hello.ache "$w/vision-hello.ache"
"$tmp/seed" build "$w/native.ache" -o "$tmp/N0"
cd "$w"
"$tmp/N0" build native.ache -o N1
chmod 700 N1
timeout 30 env -i PATH=/none ./N1 build native.ache -o N2
timeout 30 env -i PATH=/none ./N2 build native.ache -o N3
cmp N1 N2
cmp N2 N3
echo "PASS native fixed point: three identical generations"
# Native suite in Ache: tests/native.ache is authoritative
# for the groups whose shell originals were deleted once
# fully shadowed: seed native backend behind a cc shim,
# seed output tmp-symlink contract, compiler size and
# cold self-compile, the CLI contract, check against the
# seed, plain builds, default output naming, the CLI
# output-contract groups, the output path guard,
# selective-runtime sizes and closure probes, the
# search/string and string/path/env groups, and the
# arity, string-kind, sleep_ms void, map, struct,
# enum/match, merged-kind, string, pad/replace/fields,
# path, time/abs/min/max, array mutator, sort, env/write,
# directory/byte, stdin-arity and bool/void rejection
# groups, plus fib, float rejection, defer, join
# empty, int literal range, string match dedupe,
# copy/alias, array slice and split/join, the early
# file/try/kind/link/stat/write/lex-parse/bitwise/
# deferred/register, env/cwd, evaluation-order,
# builtin-arity, crypto, env-marker, scoped-arena,
# arena-reuse and SIMD probe groups, the lambda/
# generics/traits/patterns/interp/defer/async/channel/
# future/float-runtime subset rejections and the
# copy-aggregate group, and the
# no-toolchain cc-shim/strace group (the shim is an
# Ache program on PATH, strace runs through proc_run),
# and the early umask output-mode, rlimit, stack
# overflow, trap-only, maps/structs/globals example
# and map probe groups, and the struct,
# match/enums/types example, enum/match,
# float/reserved-name, string builtin, parse_int
# trap, string search/shaping, index_of_from trap
# and repeat trap groups, and the pad/replace/fields,
# pad trap, path builtin, time/abs/min/max, array
# mutator, for-in shrink, sort, env_get/env_has,
# write_file/append_file and list_dir probe groups,
# and the mid constant-folding trap order through
# option result groups.
# and the late long-number/split/arena-RSS,
# read_file, source-budget, path-escaping,
# differential-fuzz, resource, arena-stdin,
# finish, for-range, proc_run, umask_set,
# symlink/fifo, field-chain and compiler-sources
# groups.
# and the to_bytes/from_bytes, stdin, bool/void
# position, gcd/lcm, mkdir_all/copy_file, last-eleven
# rejection, builtin coverage, final-twelve, last-six,
# last argument register, frameless, identifier
# shortcut, branch condition and constant folding
# value groups, and the subset rejections, source
# module, stack parameter, global initializer,
# legal shape, dead-function, runtime trap,
# join/length and many-symbols/long-literal
# quadratic groups.
# It also re-proves the fixed
# point, whose shell form above stays as scaffolding
# (the manifest hash gates trusting the seed and the
# fixed point gates trusting N3 to build this runner).
# A failure here fails the suite. proc_run
# postdates the stage0 seed, so the runner is built with
# the just-proven N3 binary. The timeout covers its
# extra compiler builds and the late groups moved
# in from this file, whose shell forms ran outside
# the runner timeout.
mkdir -p "$tmp/native-proc"
"$w/N3" build "$root/tests/native.ache" -o "$tmp/native-runner" \
    || { echo "FAIL tests/native.ache build"; exit 1; }
timeout 600 "$tmp/native-runner" "$root" "$tmp/seed" "$tmp/native-proc" \
    > "$tmp/native-runner.out" \
    || { cat "$tmp/native-runner.out"; echo "FAIL tests/native.ache shadow checks"; exit 1; }
cat "$tmp/native-runner.out"
grep -Fxq 'PASS tests/native.ache shadow checks' "$tmp/native-runner.out" \
    || { echo "FAIL tests/native.ache (no PASS line)"; exit 1; }
"$tmp/pass-manifest" runtime "$root" tests/native.ache \
    "$tmp/native-runner.out" "$tmp/pass-manifest.pin" \
    || exit 1
# Optional translation validation: Z3 obligations over decoded
# integer codegen templates (branches, constant folding, shifts,
# checked division/modulo), each with a negative control. The
# driver is tests/z3_proof.ache, built with N3 like the shadow
# runner above; it invokes tests/z3_oracle.py through proc_run
# as a thin libz3 oracle. Skips without python3 or libz3;
# ACHE_Z3=1 makes a skip a failure.
"$w/N3" build "$root/tests/z3_proof.ache" -o "$tmp/z3-proof" \
    || { echo "FAIL tests/z3_proof.ache build"; exit 1; }
timeout 300 "$tmp/z3-proof" "$w/N3" \
    "$root/tests/z3_oracle.py" "$tmp/z3-scratch" \
    >"$tmp/z3.out" 2>&1 \
    || { cat "$tmp/z3.out"; echo "FAIL z3 proof"; exit 1; }
cat "$tmp/z3.out"
"$tmp/pass-manifest" runtime "$root" tests/z3_proof.ache \
    "$tmp/z3.out" "$tmp/pass-manifest.pin" || exit 1
if grep -q '^PASS z3 proof' "$tmp/z3.out"; then
    echo "PASS z3 proof"
elif grep -q '^SKIP z3 proof' "$tmp/z3.out"; then
    echo "SKIP z3 proof (python3 or libz3 not found)"
else
    echo "FAIL z3 proof: no PASS or SKIP verdict"; exit 1
fi
# The seed and CLI output mode under a pinned umask and
# the rlimit_get/rlimit_set group live in
# tests/native.ache, run above (the runner pins its
# own mask with umask_set and the child build inherits
# it). The CLI output-contract groups live there too.
"$tmp/pass-manifest" runtime "$root" tests/native.sh \
    "$PASS_MANIFEST_LOG" "$tmp/pass-manifest.pin" \
    || exit 1
echo "ALL NATIVE TESTS PASS"
